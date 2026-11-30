#!/bin/sh
set -eu

repo=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
link_root=${MMK_LINK_ROOT:-$repo}
existing_root=${MMK_EXISTING_ROOT:-}
legacy_root=${MMK_LEGACY_ROOT:-}
if [ ! -e "$repo/.git" ] && [ -f "$repo/package.json" ]; then
    MMK_PACKAGED=1
    export MMK_PACKAGED
fi
rule_file=$repo/rules/multi-model.md
begin='<!-- BEGIN multi-model-kit -->'
end='<!-- END multi-model-kit -->'

run_wizard() {
    MMK_STDIN_TTY=0
    if [ -t 0 ]; then MMK_STDIN_TTY=1; fi
    export MMK_STDIN_TTY
    python3 -I -B - "$repo" "$@" <<'PYTHON'
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import time

ERROR, DECISION, CONFLICT = 1, 2, 3
NAME = "multi-model-kit"
PLUGIN = f"{NAME}@{NAME}"
SKILLS = ("dispatch", "prompt-library", "task-handoff")
COMMANDS = ("model-route", "quota-status")
CODEX_SESSION_ENV = ("CODEX_PLUGIN_ROOT", "CODEX_THREAD_ID", "CODEX_SESSION_ID")
PROVIDERS = ("claude", "codex", "gemini")
HOSTS = (*PROVIDERS, "antigravity", "paseo", "t3", "terminal", "all")
LABELS = dict(zip(PROVIDERS, ("Claude", "Codex", "Gemini")))
ROOT = Path(sys.argv[1])
HOME = Path.home()
CLAUDE = Path(os.environ.get("CLAUDE_CONFIG_DIR") or HOME / ".claude")
CODEX = Path(os.environ.get("CODEX_HOME") or HOME / ".codex")
GEMINI = HOME / ".gemini"
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME") or HOME / ".config") / NAME / "config.json"
RECEIPT = CONFIG.with_name("install-receipt.json")
STORE = HOME / ".local/share" / NAME
CURRENT = STORE / "current"
AGY = GEMINI / "antigravity-cli/settings.json"
PASEO_CONFIG = Path(os.environ.get("PASEO_HOME") or HOME / ".paseo").expanduser() / "config.json"
PROFILE_TEMPLATES = ROOT / "config/paseo-agent-profiles.json"
PASEO_RELOAD_MINIMUM = (0, 5, 0)  # Paseo CHANGELOG.md, PR #3365
PASEO_PROFILE_PROMPT_MINIMUM = (0, 18, 0)  # Paseo CHANGELOG.md, PR #10996
QUOTA_ID = "multi-model-kit-usage"
FORK_ID = "multi-model-kit-fork"
ZERO_SUB_URL = "https://github.com/kapybara-org/zerosub"
ZEROSUB_STATES = ("absent", "fork-off", "fork-on")
PATHS = {
    "claude": (CLAUDE / "CLAUDE.md", CLAUDE / "skills"),
    "codex": (CODEX / "AGENTS.md", HOME / ".agents/skills"),
    "gemini": (GEMINI / "GEMINI.md", GEMINI / "skills"),
}
DEFAULTS = json.loads((ROOT / "config/defaults.json").read_text())
MANIFEST = ROOT / "package.json"
PACKAGE = json.loads(MANIFEST.read_text()) if MANIFEST.is_file() else {}
VERSION = PACKAGE.get("version", "checkout")
PACKAGED = os.environ.get("MMK_PACKAGED") == "1"


class InstallError(Exception):
    def __init__(self, message, code=ERROR):
        super().__init__(message)
        self.code = code


class ArgumentParser(argparse.ArgumentParser):
    def error(self, message):
        raise InstallError(message)


def read_object(path):
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}
    if not isinstance(data, dict):
        raise InstallError(f"{path}: expected a JSON object")
    return data


def dump(value):
    print(json.dumps(value, ensure_ascii=False, indent=2), flush=True)


def fingerprint(path):
    """Record content and link identity without exposing file contents."""
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    except OSError:
        return ["inaccessible"]
    kind = stat.S_IFMT(info.st_mode)
    result = [kind, stat.S_IMODE(info.st_mode), info.st_dev, info.st_ino]
    if stat.S_ISLNK(kind):
        result.append(os.readlink(path))
        try:
            info = path.stat()
        except OSError:
            return result
        result.extend((info.st_dev, info.st_ino, stat.S_IMODE(info.st_mode)))
    if stat.S_ISREG(info.st_mode):
        try:
            result.append(hashlib.sha256(path.read_bytes()).hexdigest())
        except OSError:
            result.append("unreadable")
    return result


def snapshot(paths):
    return {str(path): fingerprint(path) for path in sorted(set(paths))}


def atomic_json(path, value):
    # Write through a user-managed config symlink without replacing it.
    path = path.resolve()
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            json.dump(value, stream, ensure_ascii=False, indent=2)
            stream.write("\n")
        if path.is_file():
            shutil.copymode(path, temporary)
        os.replace(temporary, path)
    finally:
        Path(temporary).unlink(missing_ok=True)


def current_host():
    env = os.environ
    agy_session = env.get("AGY_SESSION_ID") or env.get("ANTIGRAVITY_SESSION_ID")
    provider = None
    if any(env.get(key) for key in ("CLAUDE_PLUGIN_ROOT", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT")):
        provider = "claude"
    elif any(env.get(key) for key in CODEX_SESSION_ENV):
        provider = "codex"
    elif agy_session or env.get("GEMINI_CLI") or env.get("GEMINI_SESSION_ID"):
        provider = "gemini"
    commands = connection_info()
    detected = [name for name, (rules, _) in PATHS.items()
                if rules.parent.is_dir() or commands[name]]
    if shutil.which("agy") or agy_session:
        detected.append("antigravity")
    paseo = env.get("PASEO_AGENT_ID") or env.get("PASEO_WORKSPACE_ID")
    t3 = any(env.get(key) for key in ("T3CODE_THREAD_ID", "T3_THREAD_ID", "T3CODE_AGENT_ID", "T3_AGENT_ID"))
    if paseo or shutil.which("paseo"):
        detected.append("paseo")
    if t3 or shutil.which("t3"):
        detected.append("t3")
    if provider and provider not in detected:
        detected.append(provider)
    if not provider:
        candidates = [name for name, (rules, _) in PATHS.items() if rules.parent.is_dir()]
        if not candidates:
            candidates = [name for name in PROVIDERS if name in detected]
        provider = candidates[0] if len(candidates) == 1 else None
    session_host = "antigravity" if provider == "gemini" and agy_session else provider
    host = "paseo" if paseo else "t3" if t3 else session_host
    return host, provider, detected


def target_hosts(args):
    current, provider, detected = current_host()
    host = args.host or current
    if host == "all":
        targets = [name for name in PROVIDERS
                   if PATHS[name][0].parent.is_dir() or (not args.global_install and name in detected)]
    elif host in ("t3", "paseo"):
        targets = [args.provider or provider] if args.provider or provider else []
        if not targets:
            return host, [], detected, "Choose the provider running in this host with --provider."
    elif host in PROVIDERS:
        targets = [host]
    elif host == "antigravity":
        targets = ["gemini"]
    elif host == "terminal":
        targets = []
    else:
        return host, [], detected, "Choose a host with --host."
    return host, targets, detected, None


def run(argv, *, capture=False, input_text=None, timeout=25):
    return subprocess.run(argv, check=False, text=True, timeout=timeout,
                          input=input_text, stdin=subprocess.DEVNULL if input_text is None else None,
                          stdout=subprocess.PIPE if capture else sys.stderr,
                          stderr=subprocess.PIPE if capture else None)


def checked(argv, **kwargs):
    proc = run(argv, **kwargs)
    if proc.returncode:
        raise InstallError(proc.stderr.strip() if proc.stderr else f"{argv[0]} command failed.",
                           CONFLICT if proc.returncode == CONFLICT else ERROR)
    return proc.stdout


def global_command(root, *flags, source=None, existing=None, legacy=None):
    env = {**os.environ, "MMK_INTERNAL_GLOBAL": "1", "MMK_LINK_ROOT": str(source or root),
           "MMK_EXISTING_ROOT": str(existing) if existing else "",
           "MMK_LEGACY_ROOT": str(legacy) if legacy else ""}
    return subprocess.run(["sh", str(root / "install.sh"), "--internal-global", *flags],
                          env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True)


def global_flags(host):
    return ["--target", LABELS[host]] if host else ["--commands-only"]


def native_directory(host):
    return CLAUDE / "plugins" if host == "claude" else CODEX


def same_native_directory(host, owned):
    directory = native_directory(host)
    if owned.get("pluginDirectory"):
        recorded = Path(owned["pluginDirectory"])
    else:
        recorded = Path(owned["directory"])
        if host == "claude":
            recorded /= "plugins"
    try:
        return directory.samefile(recorded)
    except FileNotFoundError:
        return directory.resolve() == recorded.resolve()


def is_legacy_checkout(root):
    manifest = root / ".claude-plugin/plugin.json"
    if ((root / ".git").exists() and (root / "rules/multi-model.md").is_file()
            and not manifest.is_symlink()):
        try:
            return read_object(manifest).get("name") == NAME
        except (InstallError, OSError, ValueError):
            pass
    return False


def legacy_checkout():
    # Both commands must point to the corresponding binaries in a kit checkout
    # before we adopt it. Remember that origin after the links move to current
    # so other hosts can still migrate their own legacy skill links later.
    roots = []
    for name in COMMANDS:
        link = HOME / ".local/bin" / name
        if not link.is_symlink() or not link.is_file():
            break
        target = link.resolve()
        if target.name != name or target.parent.name != "bin":
            break
        roots.append(target.parent.parent)
    if len(roots) == len(COMMANDS) and roots[0] == roots[1] and is_legacy_checkout(roots[0]):
        return roots[0]

    recorded = read_object(RECEIPT).get("legacyCheckout")
    if isinstance(recorded, str):
        root = Path(recorded)
        if root.is_absolute() and is_legacy_checkout(root):
            return root
    return None


def command_retargets(legacy_root, files):
    if not (PACKAGED and files and legacy_root and ROOT != legacy_root):
        return []
    result = []
    for name in COMMANDS:
        link = HOME / ".local/bin" / name
        old = legacy_root / "bin" / name
        if link.is_symlink() and link.is_file() and link.resolve() == old:
            result.append({"path": str(link), "from": str(old), "to": str(CURRENT / "bin" / name)})
    return result


def retarget_commands(links, receipt, legacy_root):
    # Recheck the approved sources before changing either link.
    for item in links:
        link = Path(item["path"])
        if not link.is_symlink() or link.resolve() != Path(item["from"]):
            raise InstallError(f"Command link changed during installation: {link}", CONFLICT)
    receipt["legacyCheckout"] = str(legacy_root)
    atomic_json(RECEIPT, receipt)
    with tempfile.TemporaryDirectory(prefix=".mmk-links-", dir=HOME / ".local/bin") as temporary:
        for item in links:
            link = Path(item["path"])
            prepared = Path(temporary) / link.name
            prepared.symlink_to(item["to"])
            os.replace(prepared, link)


def has_global_install(host, roots):
    instruction, skills = PATHS[host]
    if instruction.is_file() and b"<!-- BEGIN multi-model-kit -->" in instruction.read_bytes().splitlines():
        return True
    return any((skills / name).is_symlink() and (skills / name).resolve() == root / "skills" / name
               for root in roots if root for name in SKILLS)


def global_removals(host, owned_root, legacy_root):
    flags = ["--remove-target", LABELS[host]] if host else ["--remove-commands"]
    return global_command(ROOT, *flags, "--preflight", "--list-removals",
                          existing=owned_root, legacy=legacy_root)


def native_files(host):
    if host == "claude":
        directory = CLAUDE / "plugins"
        return [directory / "installed_plugins.json", directory / "known_marketplaces.json",
                CLAUDE / "settings.json"]
    return [CODEX / "config.toml", CODEX / "plugins/cache" / NAME / NAME]


def identity(value):
    if value:
        return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()
    return None


def native_state(host):
    installed, markets, *_ = native_files(host)
    if host == "claude":
        registrations = read_object(installed).get("plugins", {}).get(PLUGIN, [])
        entry = read_object(markets).get(NAME)
        roots = [Path(item["installPath"]) for item in registrations if item.get("installPath")]
        enabled_plugins = read_object(CLAUDE / "settings.json").get("enabledPlugins") or {}
        enabled = enabled_plugins.get(PLUGIN, True)
        return identity(registrations), identity(entry), roots if enabled else []

    content = installed.read_text(encoding="utf-8") if installed.is_file() else ""

    def section(table, name):
        escaped = re.escape(name)
        expression = (rf"""(?m)^[ \t]*\[{table}\.(?:["']{escaped}["']|{escaped})\][ \t]*$"""
                      r"(?:\n(?![ \t]*\[)[^\n]*)*")
        match = re.search(expression, content)
        return match.group().strip() if match else None

    registration = section("plugins", PLUGIN)
    market = section("marketplaces", NAME)
    roots = sorted(markets.glob("*/"), reverse=True)
    enabled = not registration or not re.search(r"(?m)^\s*enabled\s*=\s*false\b", registration)
    return identity(registration or [str(root) for root in roots]), identity(market), roots if enabled else []


def connection_info():
    return {"claude": bool(shutil.which("claude")),
            "codex": bool(shutil.which("codex")),
            "gemini": bool(shutil.which("agy") or shutil.which("gemini"))}


def model_route(config, *args):
    output = checked([str(ROOT / "bin/model-route"), *args, "--config-stdin"],
                     capture=True, input_text=json.dumps(config))
    return json.loads(output)


def role_preview(config):
    routes = model_route(config, "--preview")
    return {role: {key: route[key] for key in ("primary", "alternatives")}
            for role, route in routes.items()}


def agent_profiles(config, routes):
    enabled = config.get("enabled", DEFAULTS["enabled"])
    roles = {
        "implement-design": "implement", "backend-debug-research": "backend",
        "writing": "write", "long-form-writing": "write-long", "quick-tasks": "search",
        "locate-mechanical": "mechanical", "translation": "translate",
    }
    candidates = {key: routes[role]["primary"] for key, role in roles.items()}
    leads = {}
    for provider in enabled:
        # Lead profiles use provider tiers, independent of the routed lead's role overrides.
        lead_config = {**config,
                       "roles": {**config.get("roles", {}), "lead": {
                           "provider": provider, "effort": "high", "fallback": []}},
                       "roleModels": {**config.get("roleModels", {}), "lead": {}}}
        leads[provider] = model_route(lead_config, "lead", "--tier", "large")["primary"]
        candidates[f"lead-{provider}"] = leads[provider]

    reviews = []
    for slot, author in (("review-codex", "claude"), ("review-claude", "codex")):
        # The actual author model is unavailable at install time. Use the lead
        # model to resolve the second read if the author and reviewer share a provider.
        author_model = (leads.get(author) or next(iter(leads.values())))["model"]
        review = model_route(config, "review", "--author", author, "--author-model", author_model)
        if review["primary"]:
            reviews.append((slot, author, review["primary"], review["reviewMode"]))
    distinct_reviewers = {(route["provider"], route["model"]) for _, _, route, _ in reviews}
    collapsed = len(reviews) > 1 and (len(leads) == 1 or len(distinct_reviewers) == 1)
    template_reviewers = len(reviews) == 2 and all(slot == f"review-{route['provider']}"
                                                  for slot, _, route, _ in reviews)
    authors = dict.fromkeys(author for _, author, _, _ in reviews)
    if len(leads) == 1:
        authors.update(dict.fromkeys(leads))
    if collapsed:
        reviews = [next((review for review in reviews if review[3] in ("same-provider", "same-model")),
                        reviews[0])]
    review_notes = {}
    for slot, author, route, mode in reviews:
        candidates[slot] = route
        provider = route["provider"]
        if not template_reviewers:
            who = ", ".join(LABELS[name] for name in authors) if collapsed else LABELS[author]
            notes = f"Role: review. Use to review diffs authored by {who}; read-only, report blocking issues with how they happen."
            if collapsed or mode in ("same-provider", "same-model"):
                notes += " For a same-provider second read, use a different model when available; otherwise this is a same-model second read."
            review_notes[slot] = notes + " If this conflicts with `model-route review --author <provider>`, follow model-route."

    profiles = []
    for template in json.loads(PROFILE_TEMPLATES.read_text(encoding="utf-8")):
        key = template["id"][len("mmk-"):]
        route = candidates.get(key)
        if not route or route["provider"] not in enabled:
            continue
        provider = route["provider"]
        mode = {"claude": "auto", "codex": "auto-review",
                "gemini": config.get("paseoAgyMode", DEFAULTS["paseoAgyMode"])}[provider]
        profile = {**template, "provider": "antigravity" if provider == "gemini" else provider,
                   "model": route["model"], "modeId": mode, "thinkingOptionId": route["effort"]}
        if key in review_notes:
            profile.update(name=f"Review ({LABELS[provider]})", notes=review_notes[key])
        profiles.append(profile)
    return profiles


def is_mmk_profile(profile):
    return profile["id"].startswith("mmk-")


def read_paseo_profiles():
    try:
        config = read_object(PASEO_CONFIG)
        daemon = config.get("daemon", {})
        profiles = daemon.get("agentProfiles", []) if isinstance(daemon, dict) else None
        if isinstance(profiles, list) and all(isinstance(item, dict) and isinstance(item.get("id"), str)
                                              for item in profiles):
            return config, profiles
    except (InstallError, ValueError, OSError):
        pass
    # Never surface parser errors or values from the Paseo config.
    raise InstallError(f"Cannot read Paseo agent profiles from {PASEO_CONFIG}.", CONFLICT)


def paseo_profile_conflict(profiles=()):
    if not shutil.which("paseo"):
        return "Paseo CLI is required to change agent profiles."
    needs_prompt = any("systemPrompt" in profile for profile in profiles)
    unknown = "Cannot determine Paseo version." if needs_prompt else None
    try:
        result = run(["paseo", "--version"], capture=True, timeout=5)
        if result.returncode != 0:
            return unknown
        version = re.fullmatch(r"(?:paseo\s+)?v?(\d+)\.(\d+)\.(\d+)(?:([-+])[^\s]+)?", result.stdout.strip())
        if not version:
            return unknown
        release = tuple(int(part) for part in version.groups()[:3])
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return unknown
    minimum = PASEO_PROFILE_PROMPT_MINIMUM if needs_prompt else PASEO_RELOAD_MINIMUM
    if release < minimum or (release == minimum and version[4] == "-"):
        supported = ".".join(map(str, minimum))
        return f"Paseo {supported} or later is required to change these agent profiles."
    return None


def update_paseo_profiles(profiles, approved_config):
    config, existing = read_paseo_profiles()
    if fingerprint(PASEO_CONFIG) != approved_config:
        raise InstallError("Paseo config changed after planning. Request a fresh plan.", CONFLICT)
    desired = [profile for profile in existing if not is_mmk_profile(profile)] + profiles
    backup = None
    if approved_config is not None:
        candidate = PASEO_CONFIG.with_name(f"config.json.mmk-backup-{time.time_ns()}")
        try:
            original = PASEO_CONFIG.read_bytes()
            with os.fdopen(os.open(candidate, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as stream:
                backup = candidate
                stream.write(original)
                os.fchmod(stream.fileno(), 0o600)
        except OSError:
            if backup is not None:
                backup.unlink(missing_ok=True)
            raise InstallError(f"Cannot back up Paseo config to {candidate}.") from None
    if fingerprint(PASEO_CONFIG) != approved_config:
        raise InstallError("Paseo config changed before writing. Request a fresh plan.", CONFLICT)
    config.setdefault("daemon", {})["agentProfiles"] = desired
    recovery = f"Backup: {backup}." if backup else "No original config was available to back up."
    try:
        atomic_json(PASEO_CONFIG, config)
    except (OSError, ValueError):
        raise InstallError(f"Cannot write Paseo agent profiles to {PASEO_CONFIG}. {recovery}") from None
    try:
        subprocess.run(["paseo", "reload"], stdin=subprocess.DEVNULL,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60, check=True)
    except (OSError, subprocess.SubprocessError):
        raise InstallError(f"paseo reload failed; profiles are written. Start Paseo and run `paseo reload`. {recovery}") from None
    try:
        persisted, reloaded = read_paseo_profiles()
        retained = "agentProfiles" in persisted.get("daemon", {}) and reloaded == desired
    except InstallError:
        retained = False
    if not retained:
        raise InstallError(f"Paseo did not retain the updated agent profiles after reload. {recovery}")
    backups = []
    for path in PASEO_CONFIG.parent.glob("config.json.mmk-backup-*"):
        stamp = re.fullmatch(r"config\.json\.mmk-backup-([0-9]+)", path.name)
        if stamp and not path.is_symlink() and path.is_file():
            backups.append((int(stamp[1]), path))
    for _, path in sorted(backups, reverse=True)[3:]:
        path.unlink(missing_ok=True)
    if backup is not None:
        print(backup, file=sys.stderr)


def configured(args, config):
    proposal = dict(config)
    if args.providers is not None:
        proposal["enabled"] = list(dict.fromkeys(args.providers.split(",")))
    if args.role:
        proposal["roles"] = {role: settings.copy() for role, settings in config.get("roles", {}).items()}
        for override in args.role:
            role, separator, provider = override.partition("=")
            if not separator or provider not in proposal.get("enabled", DEFAULTS["enabled"]):
                raise InstallError(f"Invalid role assignment {override!r}. Use role=enabled-provider.")
            proposal["roles"].setdefault(role, {})["provider"] = provider
    if args.workflow == "ce":
        proposal.update(workflow=DEFAULTS["workflow"], terminalDispatch="ce")
    elif args.workflow == "direct":
        proposal.update(workflow={}, terminalDispatch="none")
    elif args.workflow == "custom":
        if not args.workflow_skill:
            raise InstallError("Custom workflow requires at least one --workflow-skill stage=skill.")
        workflow = dict(proposal.get("workflow", DEFAULTS["workflow"]))
        for override in args.workflow_skill:
            stage, separator, skill = override.partition("=")
            if not separator or stage not in DEFAULTS["workflow"]:
                raise InstallError(f"Invalid workflow slot: {override!r}")
            workflow[stage] = skill
        proposal.update(workflow=workflow)
    if args.enable_takeover:
        proposal["takeover"] = "on"
    if args.zerosub is not None:
        proposal["zerosub"] = args.zerosub
    if args.paseo_agy_mode is not None:
        proposal["paseoAgyMode"] = args.paseo_agy_mode
    routes = role_preview(proposal)
    enabled = proposal.get("enabled", DEFAULTS["enabled"])
    suggestions = {}
    for role, info in routes.items():
        desired = proposal.get("roles", {}).get(role, {}).get("provider", DEFAULTS["roles"][role]["provider"])
        if desired not in enabled and info["primary"]:
            suggestions[role] = info["primary"]
    if args.use_fallbacks:
        proposal["roles"] = {role: settings.copy() for role, settings in proposal.get("roles", {}).items()}
        for role, route in suggestions.items():
            proposal["roles"].setdefault(role, {})["provider"] = route["provider"]
        routes = role_preview(proposal)
    return proposal, routes, suggestions


def legacy_status(host, existing=None, legacy=None):
    result = global_command(ROOT, "--check", *global_flags(host), existing=existing, legacy=legacy)
    if result.returncode:
        raise InstallError(result.stderr.strip())
    return {line.rsplit(": ", 1)[0]: line.rsplit(": ", 1)[1] for line in result.stdout.splitlines()}


def visible_skills(host):
    paths = [PATHS[host][1]]
    if host in ("claude", "codex"):
        _, _, roots = native_state(host)
        paths.extend(root / "skills" for root in roots)
        plug_root = os.environ.get(f"{host.upper()}_PLUGIN_ROOT")
        if plug_root:
            paths.append(Path(plug_root) / "skills")
    return {name: any((directory / name / "SKILL.md").is_file() for directory in paths)
            for name in SKILLS}


def payload_files():
    # Use the same allowlist for installation and for npm. Deliberately avoid
    # traversing files outside it, even when running from a checkout.
    for entry in sorted(set(PACKAGE.get("files", ())) | {"package.json", "LICENSE"}):
        path = ROOT / entry
        candidates = path.rglob("*") if path.is_dir() else [path]
        for file in sorted(candidates):
            if file.is_file() and not file.is_symlink():
                yield file.relative_to(ROOT)


def payload_digest(directory, files):
    hashes = {str(file): hashlib.sha256((directory / file).read_bytes()).hexdigest() for file in files}
    return hashlib.sha256(json.dumps(hashes, sort_keys=True).encode()).hexdigest()


def native_catalog(host):
    path = Path(".claude-plugin/marketplace.json" if host == "claude" else ".agents/plugins/marketplace.json")
    manifest = read_object(ROOT / path)
    plugin = next(item for item in manifest["plugins"] if item["name"] == NAME)
    if host == "claude":
        plugin["source"] = "./current"
    else:
        plugin["source"]["path"] = "./current"
    manifest["plugins"] = [plugin]
    return STORE / path, manifest


def catalog_conflict(path, manifest):
    return path.is_symlink() or (path.exists() and (not path.is_file() or read_object(path) != manifest))


def uses_store(args, native):
    return (PACKAGED or native or args.quota_plugin or args.fork_plugin or args.agy_snapshot) and bool(PACKAGE)


def matches_payload(target, files, expected):
    if target.is_symlink() or not target.is_dir():
        return False
    actual = set()
    for file in target.rglob("*"):
        if file.is_symlink():
            return False
        if file.is_dir():
            continue
        if not file.is_file():
            return False
        actual.add(file.relative_to(target))
    return actual == set(files) and payload_digest(target, files) == expected


def stage(files, expected):
    STORE.mkdir(parents=True, exist_ok=True)
    target = STORE / VERSION
    if target.exists() or target.is_symlink():
        if not matches_payload(target, files, expected):
            raise InstallError(f"Package contents differ at {target}. Install a different version.", CONFLICT)
    else:
        try:
            with tempfile.TemporaryDirectory(prefix=".install-", dir=STORE) as temporary:
                prepared = Path(temporary) / VERSION
                for file in files:
                    destination = prepared / file
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(ROOT / file, destination)
                prepared.rename(target)
        except OSError:
            if not matches_payload(target, files, expected):
                raise
    if CURRENT.is_symlink() and os.readlink(CURRENT) == VERSION:
        return target
    with tempfile.TemporaryDirectory(prefix=".link-", dir=STORE) as temporary:
        link = Path(temporary) / "current"
        link.symlink_to(VERSION, target_is_directory=True)
        os.replace(link, CURRENT)
    return target


def inspect_agy(receipt):
    settings = read_object(AGY)
    status_line = settings.get("statusLine", {})
    if not isinstance(status_line, dict) or not isinstance(status_line.get("command", ""), str):
        raise InstallError(f"{AGY}: statusLine.command must be a string.")
    capture = shlex.join(["node", str(CURRENT / "plugins/paseo-usage/bridge/capture-quota.cjs")])
    own = receipt.get("agy", {})
    if status_line.get("command") == capture or own.get("installed") == status_line:
        return settings, status_line
    installed = {**status_line, "type": "command", "command": capture}
    if status_line.get("command"):
        # Feed the same stdin to both commands while preserving the custom
        # status line stdout and exit status.
        original = status_line["command"]
        script = f'input=$(cat); printf "%s" "$input" | {capture} >/dev/null 2>&1; printf "%s" "$input" | sh -c {shlex.quote(original)}'
        installed["command"] = shlex.join(["sh", "-c", script])
    return settings, installed


def make_plan(args):
    host, targets, detected, decision = target_hosts(args)
    receipt = read_object(RECEIPT)
    config = read_object(CONFIG)
    proposal, routes, suggestions = configured(args, config)
    paths = [CONFIG, RECEIPT, *(HOME / ".local/bin" / name for name in COMMANDS)]
    existing_root = installed_root()
    use_existing = PACKAGED or bool(PACKAGE and not args.global_install)
    owned_root = existing_root if use_existing else None
    legacy_root = legacy_checkout() if use_existing else None
    commands = global_command(ROOT, "--preflight", "--commands-only", existing=owned_root, legacy=legacy_root)
    conflicts = []
    if commands.returncode == CONFLICT:
        conflicts.append(commands.stderr.strip())
    elif commands.returncode:
        raise InstallError(commands.stderr.strip())

    actions = []
    native = []
    global_targets = []
    migrations = []
    for target in targets:
        instruction, skills = PATHS[target]
        paths.extend([instruction.parent, instruction, skills, *(skills / name for name in SKILLS)])
        if args.global_install or target == "gemini":
            proc = global_command(ROOT, "--preflight", *global_flags(target),
                                  existing=owned_root, legacy=legacy_root)
            if proc.returncode == CONFLICT:
                if proc.stderr.strip() not in conflicts:
                    conflicts.append(proc.stderr.strip())
            elif proc.returncode:
                raise InstallError(proc.stderr.strip())
            actions.append({"action": "installSkillsAndRules", "host": target, "skills": str(skills)})
            global_targets.append(target)
            continue
        paths.extend(native_files(target))
        installed, market, roots = native_state(target)
        paths.extend(root / "skills" / name / "SKILL.md" for root in roots for name in SKILLS)
        owned = receipt.get("native", {}).get(target, {})
        if owned and not same_native_directory(target, owned):
            conflicts.append(f"{target} is registered under a different config directory.")
        elif installed and installed != owned.get("plugin"):
            actions.append({"action": "keepExistingPlugin", "host": target})
        elif market and market != owned.get("marketplace"):
            conflicts.append(f"{target} already has a different marketplace named {NAME}.")
        elif not shutil.which(target):
            conflicts.append(f"{target} CLI is required for native installation.")
        elif not PACKAGE:
            conflicts.append(f"{target} native installation requires package.json.")
        else:
            path, catalog = native_catalog(target)
            paths.append(path)
            if catalog_conflict(path, catalog):
                conflicts.append(f"{path} already contains a different marketplace catalog.")
            native.append(target)
            actions.append({"action": "installNativePlugin", "host": target, "plugin": PLUGIN})
        if (target in native or roots) and has_global_install(target, (ROOT, owned_root, legacy_root)):
            removal = global_removals(target, owned_root, legacy_root)
            if removal.returncode:
                conflicts.append(removal.stderr.strip())
            elif removal.stdout:
                migrations.append(target)
                actions.append({"action": "migrateFromGlobal", "host": target,
                                "remove": removal.stdout.splitlines()})

    if args.quota_plugin and not shutil.which("paseo"):
        conflicts.append("Paseo CLI is required to install the optional quota plugin.")
    if args.fork_plugin and not shutil.which("paseo"):
        conflicts.append("Paseo CLI is required to install the optional fork plugin.")
    if args.agy_snapshot:
        paths.append(AGY)
        inspect_agy(receipt)
    if args.quota_plugin or args.fork_plugin or args.agy_snapshot or args.agent_profiles or args.paseo_agy_mode:
        if host not in ("paseo", "all"):
            conflicts.append("Paseo options require --host paseo or --host all.")
    profiles, paseo_before = None, None
    if args.agent_profiles and host in ("paseo", "all"):
        paseo_before = fingerprint(PASEO_CONFIG)
        try:
            read_paseo_profiles()
        except InstallError as error:
            conflicts.append(str(error))
        profiles = agent_profiles(proposal, routes)
        conflict = paseo_profile_conflict(profiles)
        if conflict:
            conflicts.append(conflict)

    files = list(payload_files()) if uses_store(args, native) else []
    package_hash = payload_digest(ROOT, files) if files else None
    if files:
        paths.extend([STORE, STORE / VERSION, CURRENT])
        actions.insert(0, {"action": "stagePackage", "path": str(STORE / VERSION)})
        target = STORE / VERSION
        if target.exists() or target.is_symlink():
            try:
                identical = matches_payload(target, files, package_hash)
            except OSError:
                identical = False
            if not identical:
                conflicts.append(f"Package contents differ at {target}. Install a different version.")
        if CURRENT.exists() and not CURRENT.is_symlink():
            conflicts.append(f"{CURRENT} already exists and is not a package link.")
        if CURRENT.is_symlink() and (CURRENT.resolve().parent != STORE.resolve() or not CURRENT.is_dir()):
            conflicts.append(f"{CURRENT} is not a link to an installed package version.")

    actions.append({"action": "linkSharedCommands", "path": str(HOME / ".local/bin")})
    retargets = command_retargets(legacy_root, files)
    if retargets:
        actions.append({"action": "retargetCommands", "links": retargets})
        if not os.access(HOME / ".local/bin", os.W_OK | os.X_OK):
            conflicts.append(f"Cannot replace command links: {HOME / '.local/bin'} is not writable.")
    if config != proposal:
        changes = {key: value for key, value in proposal.items() if value != config.get(key)}
        actions.append({"action": "updateConfig", "path": str(CONFIG), "changes": changes})
    if args.quota_plugin:
        actions.append({"action": "installPaseoQuotaPlugin"})
    if args.fork_plugin:
        actions.append({"action": "installPaseoForkPlugin", "plugin": FORK_ID})
    if args.agy_snapshot:
        actions.append({"action": "captureAgyQuota", "path": str(AGY),
                        "preserveExistingStatusLine": True})
    if profiles is not None:
        actions.append({"action": "installAgentProfiles", "path": str(PASEO_CONFIG),
                        "profiles": [profile["name"] for profile in profiles],
                        "backup": paseo_before is not None, "reload": "paseo reload"})

    previous_version = CURRENT.resolve().name if CURRENT.is_symlink() and CURRENT.is_dir() else None
    native_upgrade = any(receipt.get("native", {}).get(target, {}).get("version", VERSION) != VERSION
                         for target in native)
    upgrade = (args.upgrade or native_upgrade or bool(migrations)
               or bool(files and previous_version and previous_version != VERSION))
    if upgrade:
        actions.insert(0, {"action": "reviewActivePaseoSessions"})
    settings = model_route(proposal, "--settings")
    takeover = settings["takeover"]
    result = {
        "host": host,
        "targets": targets,
        "detectedHosts": detected,
        "actions": actions,
        "conflicts": conflicts,
        "sessions": args.sessions,
        "needsDecision": decision or (f"Approve migration from the old global install for {', '.join(migrations)}."
                                      if migrations else None),
        "subscriptions": {
            "enabled": proposal.get("enabled", DEFAULTS["enabled"]),
            "disabled": [name for name in PROVIDERS if name not in proposal.get("enabled", DEFAULTS["enabled"])],
            "verified": False,
            "cliAvailable": connection_info(),
        },
        "fallbackSuggestions": suggestions,
        "rolePreview": routes,
        "settings": settings,
        "takeover": {
            "setting": takeover,
            "missingHosts": [provider for provider in PROVIDERS
                             if provider not in targets and not all(visible_skills(provider).values())]
                            if takeover == "on" else [],
        },
    }
    if args.fork_plugin and args.zerosub is None:
        result["zeroSubRecommendation"] = (
            "Enable automatic forks in ZeroSub, then pass --zerosub fork-on to record the setting."
        )
    digest_input = {"plan": result, "destinations": snapshot(paths), "package": package_hash,
                    "source": snapshot([ROOT / "install.sh", ROOT / "bin/model-route",
                                        ROOT / "config/defaults.json", ROOT / "rules/multi-model.md"])}
    # Source inode numbers differ when the same archive is unpacked again.
    digest_input["source"] = {Path(path).name: value[-1] if value else None
                              for path, value in digest_input["source"].items()}
    if profiles is not None:
        digest_input["destinations"][str(PASEO_CONFIG)] = paseo_before
        digest_input["agentProfiles"] = profiles
    result["digest"] = hashlib.sha256(json.dumps(digest_input, sort_keys=True).encode()).hexdigest()
    return (result, proposal, receipt, native, global_targets, files, package_hash, upgrade,
            owned_root, legacy_root, migrations, decision, retargets, profiles, paseo_before)


def tty():
    if (os.environ.get("MMK_STDIN_TTY") != "1"
            or os.environ.get("CLAUDECODE") or os.environ.get("PASEO_AGENT_ID")
            or any(os.environ.get(key) for key in CODEX_SESSION_ENV)):
        return None
    try:
        return open("/dev/tty", "r+", buffering=1)
    except OSError:
        # Some Python builds reject a read/write stream on a character device.
        try:
            return open("/dev/tty", "r", buffering=1)
        except OSError:
            return None


def ask(terminal, prompt, default=None):
    hint = f" [{default}]" if default is not None else ""
    print(f"{prompt}{hint}: ", end="", file=sys.stderr, flush=True)
    answer = terminal.readline()
    if not answer:
        raise InstallError("Input ended before approval.", DECISION)
    return answer.strip() or default or ""


def choose(terminal, prompt, options, default=None):
    while True:
        answer = ask(terminal, f"{prompt} ({'/'.join(options)})", default)
        if answer in options:
            return answer
        print("Choose one of the listed options.", file=sys.stderr)


def confirm(terminal, prompt):
    return choose(terminal, prompt, ("y", "n"), "n") == "y"


def wizard(args, terminal):
    current, provider, detected = current_host()
    print(f"1/5 Host. Detected: {', '.join(detected) or 'none'}.", file=sys.stderr)
    if not args.host:
        args.host = choose(terminal, "Install into", HOSTS, current)
    if args.host in ("paseo", "t3") and not args.provider:
        args.provider = choose(terminal, "Provider running this session", PROVIDERS, provider)
    print("2/5 Subscriptions and connections.", file=sys.stderr)
    print("CLI availability: " + ", ".join(f"{name}={'found' if found else 'missing'}"
                                        for name, found in connection_info().items()), file=sys.stderr)
    config = read_object(CONFIG)
    if args.providers is None:
        args.providers = ask(terminal, "Enter subscribed providers (claude,codex,gemini), or Enter to keep current settings") or None
    if args.host in ("paseo", "all"):
        args.agent_profiles = args.agent_profiles or confirm(terminal, "Install Multi-Model Kit agent profiles in Paseo?")
        has_zerosub = zerosub_detected()
        if has_zerosub and not args.fork_plugin:
            args.fork_plugin = choose(terminal, "Install the bundled Paseo fork plugin?", ("y", "n"), "y") == "y"
    if args.host == "paseo":
        print(f"ZeroSub is optional for Claude accounts and Claude↔GPT forks. See ZeroSub’s installation guide: {ZERO_SUB_URL}",
              file=sys.stderr)
        if args.zerosub is None and has_zerosub:
            answer = choose(terminal,
                            "ZeroSub 的 ‘When every account is out, fork the chat to the other provider’ 是否打开？",
                            ("关", "开", "不确定"), "不确定")
            args.zerosub = {"关": "fork-off", "开": "fork-on"}.get(answer)
        args.quota_plugin = args.quota_plugin or confirm(terminal, "Install the bundled Paseo quota plugin?")
        args.agy_snapshot = args.agy_snapshot or confirm(terminal, "Change agy settings to capture status-line quota?")
        if config.get("takeover", "off") == "off":
            print("In Paseo, enabling automatic takeover grants standing consent. T3 still requires consent for each unit.",
                  file=sys.stderr)
            args.enable_takeover = args.enable_takeover or confirm(terminal, "Enable automatic cross-provider takeover?")
    print("3/5 Role assignments.", file=sys.stderr)
    _, _, suggestions = configured(args, config)
    if suggestions:
        print("Suggested replacements for disabled providers:", file=sys.stderr)
        for role, replacement in suggestions.items():
            print(f"  {role}: {replacement['provider']} {replacement['model']}", file=sys.stderr)
    assignment = choose(terminal, "Assignment", ("keep", "fallbacks", "roles"), "keep")
    if assignment == "fallbacks":
        args.use_fallbacks = True
    elif assignment == "roles":
        args.role.extend(ask(terminal, "Enter role=provider assignments separated by spaces").split())
    print("4/5 Workflow.", file=sys.stderr)
    if not args.workflow:
        args.workflow = choose(terminal, "Workflow", ("keep", "ce", "custom", "direct"), "keep")
    if args.workflow == "custom" and not args.workflow_skill:
        for stage in DEFAULTS["workflow"]:
            choice = ask(terminal, f"{stage} skill (Enter keeps it; '-' clears it)")
            if choice:
                args.workflow_skill.append(f"{stage}={'' if choice == '-' else choice}")
        if not args.workflow_skill:
            args.workflow = "keep"
    print("5/5 Preview and apply.", file=sys.stderr)


def paseo_session_rows():
    if not shutil.which("paseo"):
        return []
    result = run(["paseo", "ls", "--global", "--background", "--json"], capture=True)
    if result.returncode:
        raise InstallError("Could not list sessions in the Paseo daemon. Confirm its state before proceeding.", DECISION)
    data = json.loads(result.stdout)
    rows = data.get("agents", data.get("items", data.get("data"))) if isinstance(data, dict) else data
    if not isinstance(rows, list):
        raise InstallError("Paseo returned an unrecognized session list.", DECISION)
    active = []
    for row in rows:
        labels = row.get("labels") or row.get("tags") or {}
        state = row.get("status") or row.get("state")
        if isinstance(state, dict):
            state = state.get("type") or state.get("status")
        if row.get("archivedAt") or state in ("idle", "archived", "stopped", "completed", "failed", "error"):
            continue
        if any(isinstance(label, str) and label.startswith("mmk.") for label in labels):
            agent = row.get("id") or row.get("agentId")
            if isinstance(agent, str) and agent and not agent.startswith("-"):
                active.append(agent)
    return list(dict.fromkeys(active))


def handle_sessions(choice, terminal):
    active = paseo_session_rows()
    if not active:
        return
    print("Active multi-model-kit Paseo sessions:", file=sys.stderr)
    for agent in active:
        print(f"  {agent}", file=sys.stderr)
    if choice:
        stop = choice == "stop"
    elif terminal:
        stop = confirm(terminal, "Stop those sessions?")
    else:
        raise InstallError("Decide whether to stop those sessions (--sessions stop or keep).", DECISION)
    if stop:
        if os.environ.get("PASEO_AGENT_ID") in active:
            raise InstallError("Stop the current installer session from another terminal.", DECISION)
        for agent in active:
            checked(["paseo", "stop", agent])


def print_global(result):
    if result.stdout:
        print(result.stdout, end="")
    if result.stderr:
        print(result.stderr, end="", file=sys.stderr)
    if result.returncode:
        raise InstallError("Could not finish the global installation.",
                           CONFLICT if result.returncode == CONFLICT else ERROR)


def install_native(host, receipt, upgrade):
    registrations = receipt.setdefault("native", {})
    owned = registrations.setdefault(host, {"pluginDirectory": str(native_directory(host).resolve())})
    installed, market, _ = native_state(host)
    if (installed and installed != owned.get("plugin")) or (market and market != owned.get("marketplace")):
        raise InstallError(f"{host} plugin registration changed during installation.", CONFLICT)
    path, catalog = native_catalog(host)
    if catalog_conflict(path, catalog):
        raise InstallError(f"{path} changed during installation.", CONFLICT)
    if not path.exists():
        atomic_json(path, catalog)
    if not market:
        # The CLI resolves marketplace paths. Register the physical parent so
        # the catalog's relative source still follows current after an upgrade.
        checked([host, "plugin", "marketplace", "add", str(STORE)])
        market = native_state(host)[1]
        if not market:
            raise InstallError(f"{host} did not report the local marketplace after installation.")
        owned["marketplace"] = market
        atomic_json(RECEIPT, receipt)
    if not installed or upgrade:
        if installed and host == "claude":
            checked([host, "plugin", "update", PLUGIN])
        else:
            checked([host, "plugin", "install" if host == "claude" else "add", PLUGIN])
        installed = native_state(host)[0]
        if not installed:
            raise InstallError(f"{host} did not report the plugin after installation.")
        owned.update(plugin=installed, version=VERSION)
        atomic_json(RECEIPT, receipt)


def paseo_plugins(*, timeout=25):
    data = json.loads(checked(["paseo", "plugin", "ls", "--json"], capture=True, timeout=timeout))
    if isinstance(data, dict):
        data = data.get("plugins", data.get("data"))
    entries = data.get("plugins") if isinstance(data, dict) else data
    if not isinstance(entries, list):
        raise InstallError("Paseo returned an unrecognized plugin list.")
    return [entry for entry in entries if isinstance(entry, dict)]


def zerosub_detected():
    if not shutil.which("paseo"):
        return False
    try:
        return any(entry.get("id") == "zerosub" for entry in paseo_plugins(timeout=5))
    except (InstallError, OSError, ValueError, subprocess.SubprocessError):
        return False


def installed_paseo_plugin(plugin_id, *, timeout=25):
    return next((entry for entry in paseo_plugins(timeout=timeout) if entry.get("id") == plugin_id), None)


def install_optional(args, receipt, upgrade):
    for enabled, name, plugin_id, directory in (
        (args.quota_plugin, "quota", QUOTA_ID, "paseo-usage"),
        (args.fork_plugin, "fork", FORK_ID, "paseo-fork"),
    ):
        if not enabled:
            continue
        key = f"{name}Plugin"
        plugin = installed_paseo_plugin(plugin_id)
        if not plugin:
            checked(["paseo", "plugin", "install", str(CURRENT / "plugins" / directory),
                     "--id", plugin_id], timeout=60)
            plugin = installed_paseo_plugin(plugin_id)
            if not plugin or not plugin.get("path"):
                raise InstallError(f"Paseo did not report the {name} plugin path after installation.")
            receipt[key] = plugin["path"]
            atomic_json(RECEIPT, receipt)
        elif upgrade and plugin.get("path") == receipt.get(key):
            checked(["paseo", "plugin", "reload", plugin_id], timeout=60)
    if args.agy_snapshot:
        settings, installed = inspect_agy(receipt)
        if settings.get("statusLine") != installed:
            receipt["agy"] = {"original": settings.get("statusLine"), "installed": installed}
            atomic_json(RECEIPT, receipt)
            settings["statusLine"] = installed
            atomic_json(AGY, settings)


def apply_plan(args, terminal, details):
    (plan, proposal, receipt, native, global_targets, files, package_hash, upgrade,
     owned_root, legacy_root, migrations, decision, retargets, profiles, paseo_before) = details
    if args.apply and args.digest != plan["digest"]:
        raise InstallError("Install plan has changed. Request a fresh --plan --json.", CONFLICT)
    if plan["conflicts"]:
        raise InstallError("\n".join(plan["conflicts"]), CONFLICT)
    if decision:
        raise InstallError(decision, DECISION)
    config_before = fingerprint(CONFIG)
    if upgrade:
        handle_sessions(args.sessions, terminal)
    root = stage(files, package_hash) if files else ROOT
    source = CURRENT if files else root
    for host in native:
        install_native(host, receipt, upgrade)
    for host in global_targets:
        print_global(global_command(root, *global_flags(host), source=source,
                                    existing=owned_root, legacy=legacy_root))
    if not global_targets:
        print_global(global_command(root, "--commands-only", source=source,
                                    existing=owned_root, legacy=legacy_root))
    for host in migrations:
        print_global(global_command(root, "--remove-target", LABELS[host],
                                    existing=owned_root, legacy=legacy_root))
    if retargets:
        retarget_commands(retargets, receipt, legacy_root)
    install_optional(args, receipt, upgrade)
    if proposal != read_object(CONFIG):
        if config_before != fingerprint(CONFIG):
            raise InstallError("Routing config changed during installation. Request a fresh plan.", CONFLICT)
        atomic_json(CONFIG, proposal)
    if profiles is not None:
        update_paseo_profiles(profiles, paseo_before)


def installed_root():
    if CURRENT.is_symlink() and CURRENT.is_dir() and CURRENT.resolve().parent == STORE.resolve():
        return CURRENT.resolve()
    return ROOT


def make_uninstall_plan(args):
    receipt = read_object(RECEIPT)
    owned_root = installed_root()
    legacy_root = legacy_checkout()
    if args.host and args.host != "all":
        host, targets, _, decision = target_hosts(args)
    else:
        host, targets, decision = "all", list(PROVIDERS), None

    paths = [RECEIPT]
    actions = []
    conflicts = []
    global_targets = []
    paseo_before = None
    remove_profiles = False
    for target in targets:
        if has_global_install(target, (ROOT, owned_root, legacy_root)):
            result = global_removals(target, owned_root, legacy_root)
            if result.returncode:
                conflicts.append(result.stderr.strip())
            elif result.stdout:
                removed = result.stdout.splitlines()
                paths.extend(Path(path) for path in removed)
                actions.append({"action": "removeGlobalLinksAndRuleBlock", "host": target, "paths": removed})
                global_targets.append(target)
        owned = receipt.get("native", {}).get(target)
        if owned and same_native_directory(target, owned):
            paths.extend(native_files(target))
            plugin, market, _ = native_state(target)
            removing_plugin = bool(plugin and plugin == owned.get("plugin"))
            if removing_plugin:
                actions.append({"action": "removeNativePlugin", "host": target, "plugin": PLUGIN})
            if (not plugin or removing_plugin) and market and market == owned.get("marketplace"):
                actions.append({"action": "removeLocalMarketplace", "host": target, "marketplace": NAME})

    if args.host in (None, "all", "paseo"):
        paseo_before = fingerprint(PASEO_CONFIG)
        try:
            _, existing = read_paseo_profiles()
        except InstallError as error:
            conflicts.append(str(error))
        else:
            owned_profiles = [profile for profile in existing if is_mmk_profile(profile)]
            if owned_profiles:
                conflict = paseo_profile_conflict()
                if conflict:
                    conflicts.append(conflict)
                remove_profiles = True
                actions.append({"action": "removeAgentProfiles", "path": str(PASEO_CONFIG),
                                "count": len(owned_profiles), "backup": True, "reload": "paseo reload"})
        if receipt.get("quotaPlugin"):
            actions.append({"action": "removeOwnedPaseoQuotaPlugin", "plugin": QUOTA_ID})
        if receipt.get("forkPlugin"):
            actions.append({"action": "removeOwnedPaseoForkPlugin", "plugin": FORK_ID})
        if receipt.get("agy"):
            paths.append(AGY)
            if read_object(AGY).get("statusLine") == receipt["agy"]["installed"]:
                actions.append({"action": "restoreAgyStatusLine", "path": str(AGY)})
    if args.host in (None, "all", "terminal"):
        result = global_removals(None, owned_root, legacy_root)
        if result.returncode:
            conflicts.append(result.stderr.strip())
        elif result.stdout:
            removed = result.stdout.splitlines()
            paths.extend(Path(path) for path in removed)
            actions.append({"action": "removeSharedCommandLinks", "paths": removed})

    plan = {"operation": "uninstall", "host": host, "actions": actions,
            "conflicts": conflicts, "sessions": args.sessions, "needsDecision": decision}
    destinations = snapshot(paths)
    if remove_profiles:
        destinations[str(PASEO_CONFIG)] = paseo_before
    plan["digest"] = identity({"plan": plan, "destinations": destinations})
    return plan, receipt, targets, global_targets, owned_root, legacy_root, remove_profiles, paseo_before


def uninstall(args, terminal):
    (plan, receipt, targets, global_targets, owned_root, legacy_root,
     remove_profiles, paseo_before) = make_uninstall_plan(args)
    if args.plan:
        dump(plan)
        return 0
    if args.apply and args.digest != plan["digest"]:
        raise InstallError("Uninstall plan changed. Request a fresh --uninstall --plan --json.", CONFLICT)
    if not args.apply:
        dump(plan)
    if plan["conflicts"]:
        raise InstallError("\n".join(plan["conflicts"]), CONFLICT)
    if plan["needsDecision"]:
        raise InstallError(plan["needsDecision"], DECISION)
    if not args.apply:
        if terminal is None:
            handle_sessions(None, None)
            raise InstallError("An approved uninstall plan is required.", DECISION)
        if not confirm(terminal, "Uninstall the items listed above?"):
            return DECISION
    handle_sessions(args.sessions, terminal)
    if make_uninstall_plan(args)[0]["digest"] != plan["digest"]:
        raise InstallError("Uninstall targets changed during confirmation.", CONFLICT)

    registrations = receipt.get("native", {})
    for host in targets:
        owned = registrations.get(host)
        if owned and same_native_directory(host, owned):
            plugin, marketplace, _ = native_state(host)
            # A user may have replaced either registration after adoption.
            if plugin and plugin == owned.get("plugin"):
                checked([host, "plugin", "uninstall" if host == "claude" else "remove", PLUGIN])
                owned.pop("plugin")
                atomic_json(RECEIPT, receipt)
                plugin = None
            if not plugin and marketplace and marketplace == owned.get("marketplace"):
                checked([host, "plugin", "marketplace", "remove", NAME])
            registrations.pop(host)
            atomic_json(RECEIPT, receipt)
        if host in global_targets:
            print_global(global_command(ROOT, "--remove-target", LABELS[host],
                                        existing=owned_root, legacy=legacy_root))
    if args.host in (None, "all", "paseo"):
        for key, plugin_id in (("quotaPlugin", QUOTA_ID), ("forkPlugin", FORK_ID)):
            if not receipt.get(key):
                continue
            plugin = installed_paseo_plugin(plugin_id)
            if plugin and plugin.get("path") == receipt[key]:
                checked(["paseo", "plugin", "remove", plugin_id])
            receipt.pop(key)
            atomic_json(RECEIPT, receipt)
        if receipt.get("agy"):
            settings = read_object(AGY)
            agy = receipt.pop("agy")
            if settings.get("statusLine") == agy["installed"]:
                if agy["original"] is None:
                    settings.pop("statusLine")
                else:
                    settings["statusLine"] = agy["original"]
                atomic_json(AGY, settings)
            atomic_json(RECEIPT, receipt)
    if args.host in (None, "all", "terminal"):
        print_global(global_command(ROOT, "--remove-commands", existing=owned_root, legacy=legacy_root))
    if args.host in (None, "all") and receipt.pop("legacyCheckout", None) and any(receipt.values()):
        atomic_json(RECEIPT, receipt)
    if RECEIPT.is_file() and not any(receipt.values()):
        RECEIPT.unlink()
    if remove_profiles:
        update_paseo_profiles([], paseo_before)
    return 0


def check_installation(args):
    host, targets, detected, decision = target_hosts(args)
    if (args.agent_profiles or args.fork_plugin or args.paseo_agy_mode) and host not in ("paseo", "all"):
        raise InstallError("Paseo options require --host paseo or --host all.", CONFLICT)
    reachable = None
    if shutil.which("paseo"):
        try:
            status = run(["paseo", "status", "--json"], capture=True, timeout=5)
            reachable = False
            if status.returncode == 0:
                data = json.loads(status.stdout)
                if isinstance(data, dict):
                    data = data.get("data", data)
                    connection = data.get("connectedDaemon")
                    reachable = (connection == "reachable" if connection is not None
                                 else data.get("status") == "running")
        except (OSError, ValueError, subprocess.TimeoutExpired):
            reachable = False
    result = {
        "host": host,
        "targets": targets,
        "detectedHosts": detected,
        "needsDecision": decision,
        "daemon": {"reachable": reachable},
        "skills": {target: visible_skills(target) for target in targets},
        "commands": legacy_status(None, existing=installed_root(), legacy=legacy_checkout()),
    }
    if host in ("paseo", "all") or (not args.host and ("paseo" in detected or PASEO_CONFIG.is_file())):
        _, profiles = read_paseo_profiles()
        managed = [profile for profile in profiles if is_mmk_profile(profile)]
        status = "missing"
        if managed:
            config = read_object(CONFIG)
            expected = agent_profiles(config, role_preview(config))
            status = "installed" if managed == expected else "outdated"
        result["paseoAgentProfiles"] = status
        result["paseoForkPlugin"] = "missing"
        if shutil.which("paseo"):
            try:
                plugin = installed_paseo_plugin(FORK_ID, timeout=5)
                if plugin:
                    result["paseoForkPlugin"] = "installed" if plugin.get("enabled", True) else "disabled"
            except (InstallError, OSError, ValueError, subprocess.SubprocessError):
                result["paseoForkPlugin"] = "unknown"
    if args.json:
        dump(result)
    else:
        print(f"Host: {host or 'unknown'}")
        for target, skills in result["skills"].items():
            for name, visible in skills.items():
                print(f"{target} skill {name}: {'installed' if visible else 'missing'}")
        for name, status in result["commands"].items():
            print(f"{name}: {status}")
        if "paseoAgentProfiles" in result:
            print(f"paseo agent profiles: {result['paseoAgentProfiles']}")
        if "paseoForkPlugin" in result:
            print(f"paseo fork plugin: {result['paseoForkPlugin']}")
    return DECISION if decision else 0


def arguments():
    parser = ArgumentParser(prog=NAME, allow_abbrev=False)
    mode = parser.add_mutually_exclusive_group()
    for flag in ("plan", "apply", "check"):
        mode.add_argument(f"--{flag}", action="store_true")
    parser.add_argument("--uninstall", action="store_true",
                        help="Preview, approve, or interactively remove owned installation items")
    parser.add_argument("--host", choices=HOSTS)
    parser.add_argument("--provider", choices=PROVIDERS, help="Inner provider for Paseo or T3")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--yes", action="store_true")
    parser.add_argument("--digest")
    parser.add_argument("--global", dest="global_install", action="store_true",
                        help="Link skills and rules directly instead of using native plugin managers")
    parser.add_argument("--providers", help="Comma-separated list of subscribed and approved providers")
    parser.add_argument("--role", action="append", default=[], metavar="ROLE=PROVIDER")
    parser.add_argument("--use-fallbacks", action="store_true")
    parser.add_argument("--workflow", choices=("keep", "ce", "custom", "direct"))
    parser.add_argument("--workflow-skill", action="append", default=[], metavar="STAGE=SKILL")
    parser.add_argument("--enable-takeover", action="store_true")
    parser.add_argument("--zerosub", choices=ZEROSUB_STATES, help="Record the verified ZeroSub fork setting")
    parser.add_argument("--quota-plugin", action="store_true")
    parser.add_argument("--fork-plugin", action="store_true",
                        help="Install the bundled ZeroSub fork companion in Paseo")
    parser.add_argument("--agy-snapshot", action="store_true")
    parser.add_argument("--paseo-agy-mode", choices=("auto", "full-access"),
                        help="Set the mode used for Antigravity sessions launched in Paseo")
    parser.add_argument("--agent-profiles", action="store_true",
                        help="Install model-route agent profiles into Paseo")
    parser.add_argument("--upgrade", action="store_true")
    parser.add_argument("--sessions", choices=("keep", "stop"))
    args = parser.parse_args(sys.argv[2:])
    if args.apply and (not args.yes or not args.digest):
        raise InstallError("--apply requires --digest from the approved plan and --yes.", DECISION)
    if args.digest and not args.apply:
        parser.error("--digest is only valid with --apply")
    if args.yes and not args.apply:
        raise InstallError("Use --plan --json and --apply --digest for unattended changes.", DECISION)
    if args.uninstall and (args.check or args.global_install or args.providers or args.role
                           or args.use_fallbacks or args.workflow or args.enable_takeover or args.zerosub
                           or args.agy_snapshot or args.quota_plugin or args.fork_plugin
                           or args.agent_profiles or args.paseo_agy_mode or args.upgrade):
        parser.error("--uninstall accepts host, plan, approval, and session options")
    if args.workflow_skill and args.workflow != "custom":
        parser.error("--workflow-skill requires --workflow custom")
    if args.provider and args.host and args.host not in ("paseo", "t3"):
        parser.error("--provider applies only to Paseo or T3")
    return args


def main():
    args = arguments()
    if PACKAGE and (not isinstance(VERSION, str) or
                    not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.+-]+)?", VERSION)):
        raise InstallError("package.json requires a version suitable for an npm release.")
    if args.check:
        return check_installation(args)
    if args.plan and not args.uninstall:
        dump(make_plan(args)[0])
        return 0
    terminal = tty() if not (args.plan or args.yes or args.apply) else None
    try:
        if args.uninstall:
            return uninstall(args, terminal)
        if not args.apply and not args.yes and terminal:
            wizard(args, terminal)
            details = make_plan(args)
            dump({key: value for key, value in details[0].items()
                  if key not in ("rolePreview", "fallbackSuggestions")})
            if details[0]["conflicts"]:
                raise InstallError("\n".join(details[0]["conflicts"]), CONFLICT)
            if not confirm(terminal, "Apply this plan?"):
                return DECISION
            approved = details[0]["digest"]
            details = make_plan(args)
            if details[0]["digest"] != approved:
                raise InstallError("Install plan changed during the preview.", CONFLICT)
        else:
            details = make_plan(args)
            if not args.yes:
                dump(details[0])
                raise InstallError("A terminal or an approved plan is required.", DECISION)
        apply_plan(args, terminal, details)
        return 0
    finally:
        if terminal:
            terminal.close()


try:
    sys.exit(main())
except InstallError as error:
    print(error, file=sys.stderr)
    sys.exit(error.code)
except (ValueError, OSError, subprocess.SubprocessError) as error:
    print(f"multi-model-kit: {error}", file=sys.stderr)
    sys.exit(ERROR)
PYTHON
}

if [ "${MMK_PACKAGED-}" != 1 ] && [ "$#" -eq 4 ] && [ "$*" = '--host all --global --yes' ]; then
    MMK_INTERNAL_GLOBAL=1
    set -- --internal-global
fi
case ${1-} in
    --internal-global)
        [ "${MMK_INTERNAL_GLOBAL-}" = 1 ] || exit 2
        shift
        ;;
    --migrate-to-plugin|--check)
        case "$*" in
            --check)
                if [ "${MMK_PACKAGED-}" = 1 ] ||
                    [ -f "${PASEO_HOME:-$HOME/.paseo}/config.json" ] ||
                    [ -e "$HOME/.local/share/multi-model-kit/current" ] ||
                    [ -L "$HOME/.local/share/multi-model-kit/current" ]; then
                    run_wizard "$@"; exit $?
                fi
                ;;
            --migrate-to-plugin\ claude|--migrate-to-plugin\ codex|--migrate-to-plugin\ claude\ --check|--migrate-to-plugin\ codex\ --check|--check\ --migrate-to-plugin\ claude|--check\ --migrate-to-plugin\ codex)
                [ "${MMK_PACKAGED-}" != 1 ] || { run_wizard "$@"; exit $?; }
                ;;
            *) run_wizard "$@"; exit $? ;;
        esac
        ;;

    *) run_wizard "$@"; exit $? ;;
esac

usage() {
    printf 'Usage: %s [--check] [--migrate-to-plugin <claude|codex>]\n' "$0" >&2
    exit 1
}

check=false
migrate=
selected=
preflight=false
list_removals=false
commands_remove=false
while [ "$#" -gt 0 ]; do
    case $1 in
        --check) check=true ;;
        --preflight) preflight=true ;;
        --list-removals) list_removals=true ;;
        --target) selected=$2; shift ;;
        --commands-only) selected=none ;;
        --remove-commands) commands_remove=true ;;
        --remove-target) migrate=$2; shift ;;
        --migrate-to-plugin)
            [ -z "$migrate" ] || usage
            case ${2-} in
                claude) migrate=Claude; shift ;;
                codex) migrate=Codex; shift ;;
                *) usage ;;
            esac
            ;;
        *) usage ;;
    esac
    shift
done
if "$check" && [ -n "$migrate" ]; then
    printf '%s\n' '--check reports global installation status, not a migration preview.' >&2
    migrate=
fi

read_settings() {
    settings=$("$repo/bin/model-route" --settings)
    # model-route emits autoload as the first property of its settings object.
    case $settings in
        '{"autoload": true,'*) rules_enabled=true ;;
        '{"autoload": false,'*) rules_enabled=false ;;
        *) printf 'Cannot read autoload from model-route --settings\n' >&2; exit 1 ;;
    esac
}

skill_status() {
    if [ -L "$2" ] && destination=$(CDPATH= cd -P "$2" 2>/dev/null && pwd) &&
        { [ "$destination" = "$1" ] ||
          { [ -n "$existing_root" ] && [ "$destination" = "$existing_root/skills/${1##*/}" ]; } ||
          { [ -n "$legacy_root" ] && [ "$destination" = "$legacy_root/skills/${1##*/}" ]; }; }; then
        printf 'installed\n'
    elif [ -e "$2" ] || [ -L "$2" ]; then
        printf 'conflict\n'
    else
        printf 'missing\n'
    fi
}

# Keep file bytes intact and put the next marker on its own line.
write_lines() {
    cat "$1" || return
    if [ -s "$1" ] && [ "$(tail -c 1 "$1" | wc -l)" -eq 0 ]; then
        printf '\n'
    fi
}

# True when the file has no markers, or exactly one pair in order.
markers_ok() {
    LC_ALL=C awk -v begin="$begin" -v end="$end" '
        $0 == begin { b++; if (!bl) bl = NR }
        $0 == end { e++; if (!el) el = NR }
        $0 == begin "\r" || $0 == end "\r" { crlf = 1 }
        END { exit !(!crlf && ((b == 0 && e == 0) || (b == 1 && e == 1 && bl < el))) }
    ' "$1"
}

render_rules() {
    if [ -f "$1" ]; then
        bounds=$(LC_ALL=C awk -v begin="$begin" -v end="$end" '
            $0 == begin && !start { start = NR }
            $0 == end && start { print start, NR; exit }
        ' "$1") || return
        if [ -n "$bounds" ]; then
            first=${bounds% *}
            last=${bounds#* }
            if "$rules_enabled"; then
                head -n "$first" "$1" || return
                write_lines "$rule_file" || return
                tail -n "+$last" "$1"
            else
                if [ "$first" -gt 1 ]; then
                    head -n "$((first - 1))" "$1" || return
                fi
                tail -n "+$((last + 1))" "$1"
            fi
            return
        fi
        if ! "$rules_enabled"; then
            cat "$1"
            return
        fi
        write_lines "$1" || return
    fi
    "$rules_enabled" || return 0
    printf '%s\n' "$begin" || return
    write_lines "$rule_file" || return
    printf '%s\n' "$end"
}

blocked_directory() {
    [ ! -d "$1" ] && { [ -e "$1" ] || [ -L "$1" ]; }
}

# True when the path, or its nearest existing ancestor, is a directory files can be created in.
can_create_in() {
    dir=$1
    while [ ! -e "$dir" ] && [ ! -L "$dir" ]; do
        dir=${dir%/*}
    done
    [ -d "$dir" ] && [ -w "$dir" ] && [ -x "$dir" ]
}

inspect_target() {
    for skill in "$repo"/skills/*; do
        [ -d "$skill" ] || continue
        name=${skill##*/}
        target=$skill_dir/$name
        if ! "$enabled"; then
            status=skipped
        elif blocked_directory "${skill_dir%/*}" || blocked_directory "$skill_dir"; then
            status=conflict
        else
            source=$(CDPATH= cd -P "$skill" && pwd)
            status=$(skill_status "$source" "$target")
            if [ "$status" = missing ] && ! can_create_in "$skill_dir"; then
                status=conflict
            fi
        fi
        if "$check"; then
            printf '%sskill %s: %s\n' "$label" "$name" "$status"
        elif [ "$status" = conflict ]; then
            printf 'Cannot install skill %s: %s or its parent is already in use\n' "$name" "$target" >&2
            exit 3
        fi
    done
    inspect_rules
}

inspect_rules() {
    rule_dir=${instruction_file%/*}
    if ! "$enabled"; then
        status=skipped
    elif [ -L "$instruction_file" ] && [ ! -e "$instruction_file" ]; then
        status=conflict
        reason='is a dangling link'
    elif [ -d "$rule_dir" ] && [ ! -x "$rule_dir" ]; then
        status=conflict
        reason='is in a directory that is not searchable'
    elif [ -f "$instruction_file" ]; then
        if ! markers_ok "$instruction_file"; then
            status=conflict
            reason='has unpaired or repeated markers'
        elif ! "$rules_enabled" && ! grep -Fxq -- "$begin" "$instruction_file"; then
            status=disabled
        elif [ ! -w "$instruction_file" ]; then
            status=conflict
            reason='is not writable'
        elif ! "$rules_enabled"; then
            status=outdated
        elif "$check" && ! grep -Fxq -- "$begin" "$instruction_file"; then
            status=missing
        elif "$check" && ! render_rules "$instruction_file" | cmp -s "$instruction_file" -; then
            status=outdated
        else
            status=installed
        fi
    elif [ -e "$instruction_file" ]; then
        status=conflict
        reason='is not a regular file'
    elif ! "$rules_enabled"; then
        status=disabled
    else
        status=missing
    fi
    case $status in
        installed|missing|outdated)
            if ! can_create_in "$rule_dir"; then
                status=conflict
                reason='is in a directory that is not writable'
            fi
            ;;
    esac
    if "$check"; then
        printf '%srules %s: %s\n' "$label" "${instruction_file##*/}" "$status"
    elif [ "$status" = conflict ]; then
        action=install
        "$rules_enabled" || action=remove
        printf 'Cannot %s rules: %s %s\n' "$action" "$instruction_file" "$reason" >&2
        exit 3
    fi
}

owns_skill() {
    [ "$(skill_status "$(CDPATH= cd -P "$1" && pwd)" "$2")" = installed ]
}

inspect_migration() {
    "$enabled" || return 0
    read_settings
    rules_enabled=false
    inspect_rules
    migration_rule=
    [ "$status" != outdated ] || migration_rule=$instruction_file

    for dir in "${skill_dir%/*}" "$skill_dir"; do
        if blocked_directory "$dir" || { [ -d "$dir" ] && [ ! -x "$dir" ]; }; then
            printf 'Cannot inspect %s skills: %s is not a searchable directory\n' "$host" "$dir" >&2
            exit 1
        fi
    done
    if [ -d "$skill_dir" ] && [ ! -r "$skill_dir" ]; then
        printf 'Cannot inspect %s skills: %s is not readable\n' "$host" "$skill_dir" >&2
        exit 1
    fi

    migration_skills=
    if "$list_removals" && [ -n "$migration_rule" ]; then
        printf '%s\n' "$migration_rule"
    fi
    for skill in "$repo"/skills/*; do
        [ -d "$skill" ] || continue
        owns_skill "$skill" "$skill_dir/${skill##*/}" || continue
        migration_skills=$skill_dir
        if "$list_removals"; then
            printf '%s\n' "$skill_dir/${skill##*/}"
        else
            break
        fi
    done
    for_each_target inspect_shared_target
    if [ -n "$migration_skills" ] && ! can_create_in "$skill_dir"; then
        printf 'Cannot remove %s skills: %s is not writable\n' "$host" "$skill_dir" >&2
        exit 1
    fi
}

inspect_shared_target() {
    "$enabled" && [ "$host" != "$migrate" ] || return 0
    # Compare device and inode to follow symlinks and detect hard links.
    if [ -n "$migration_rule" ] && [ "$migration_rule" -ef "$instruction_file" ]; then
        printf 'Cannot migrate %s: rules %s share a file with %s rules %s\n' \
            "$migrate" "$migration_rule" "$host" "$instruction_file" >&2
        exit 1
    fi
    if [ -n "$migration_skills" ] && [ "$migration_skills" -ef "$skill_dir" ]; then
        printf 'Cannot migrate %s: skills %s share a directory with %s skills %s\n' \
            "$migrate" "$migration_skills" "$host" "$skill_dir" >&2
        exit 1
    fi
}

update_rules() (
    "$enabled" || return 0
    if ! "$rules_enabled"; then
        [ -f "$instruction_file" ] && grep -Fxq -- "$begin" "$instruction_file" || return 0
    fi
    candidate=$(mktemp "${instruction_file%/*}/.${instruction_file##*/}.XXXXXX")
    trap 'rm -f "$candidate"' 0
    if [ -f "$instruction_file" ]; then
        cp -p "$instruction_file" "$candidate"
    fi
    render_rules "$instruction_file" > "$candidate"

    if cmp -s "$instruction_file" "$candidate"; then
        :
    elif [ -L "$instruction_file" ]; then
        # Write through the link so the user's real file is updated.
        cat "$candidate" > "$instruction_file"
    else
        mv -f "$candidate" "$instruction_file"
    fi
)

install_target() {
    "$enabled" || return 0
    mkdir -p "$skill_dir"
    if "$rules_enabled"; then mkdir -p "${instruction_file%/*}"; fi
    update_rules
    for skill in "$repo"/skills/*; do
        [ -d "$skill" ] || continue
        target=$skill_dir/${skill##*/}
        [ -L "$target" ] || ln -s "$link_root/skills/${skill##*/}" "$skill_dir"
    done
}

migrate_target() {
    "$enabled" || return 0
    update_rules
    for skill in "$repo"/skills/*; do
        [ -d "$skill" ] || continue
        target=$skill_dir/${skill##*/}
        if owns_skill "$skill" "$target"; then
            rm "$target"
        fi
    done
}

with_target() (
    [ -z "$2" ] || [ "$2" = "$3" ] || return 0
    host=$3
    label=$4
    instruction_file=$5
    skill_dir=$6
    enabled=true
    if [ -z "$selected" ] && [ ! -d "${instruction_file%/*}" ]; then
        enabled=false
    fi
    "$1"
)

for_each_target() {
    claude_home=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
    codex_home=${CODEX_HOME:-$HOME/.codex}
    with_target "$1" "${2-}" Claude '' "$claude_home/CLAUDE.md" "$claude_home/skills"
    with_target "$1" "${2-}" Codex 'Codex ' "$codex_home/AGENTS.md" "$HOME/.agents/skills"
    with_target "$1" "${2-}" Gemini 'Gemini ' "$HOME/.gemini/GEMINI.md" "$HOME/.gemini/skills"
}

command_status() {
    if [ -L "$command_link" ]; then
        if [ ! -e "$command_link" ]; then
            printf 'conflict\n'
            return
        fi
        destination=$(readlink "$command_link") || return
        case $destination in
            /*) ;;
            *) destination=$command_dir/$destination ;;
        esac
        if parent=$(CDPATH= cd -P "${destination%/*}/" 2>/dev/null && pwd) &&
            { [ "$parent/${destination##*/}" = "$command_source" ] ||
              { [ -n "$existing_root" ] && [ "$parent/${destination##*/}" = "$existing_root/bin/$name" ]; } ||
              { [ -n "$legacy_root" ] && [ "$parent/${destination##*/}" = "$legacy_root/bin/$name" ]; }; }; then
            printf 'installed\n'
        else
            printf 'conflict\n'
        fi
    elif [ -e "$command_link" ] || ! can_create_in "$command_dir"; then
        printf 'conflict\n'
    else
        printf 'missing\n'
    fi
}

for_each_command() (
    command_dir=$HOME/.local/bin
    for name in quota-status model-route; do
        command_link=$command_dir/$name
        command_source=$repo/bin/$name
        status=$(command_status)
        if "$check"; then
            printf 'command %s: %s\n' "$name" "$status"
        elif [ "$1" = inspect ] && [ "$status" = conflict ]; then
            if [ -L "$command_link" ] && [ ! -e "$command_link" ]; then
                printf 'Cannot install command %s: %s is a dangling link. Remove that link and request a fresh plan.\n' "$name" "$command_link" >&2
            else
                printf 'Cannot install command %s: %s or its parent is unavailable\n' "$name" "$command_link" >&2
            fi
            exit 3
        elif [ "$1" = remove ] && [ "$status" = installed ]; then
            if "$list_removals"; then printf '%s\n' "$command_link"; fi
            if ! "$preflight"; then rm "$command_link"; fi
        elif [ "$1" = install ] && [ "$status" = missing ]; then
            mkdir -p "$command_dir"
            ln -s "$link_root/bin/$name" "$command_dir"
        fi
    done
)

# Check every destination before writing to any of them.
if "$commands_remove"; then
    for_each_command remove
    exit 0
fi
if [ -n "$migrate" ]; then
    for_each_target inspect_migration "$migrate"
    if "$preflight"; then exit 0; fi
    rules_enabled=false
    for_each_target migrate_target "$migrate"
    exit 0
fi
read_settings
for_each_target inspect_target "$selected"
for_each_command inspect
if "$check" || "$preflight"; then exit 0; fi

for_each_target install_target "$selected"
for_each_command install
if [ ! -d "$HOME/.claude" ] && [ ! -d "$HOME/.codex" ] && [ ! -d "$HOME/.gemini" ]; then
    printf 'No Claude, Codex, or Gemini config directory found. Installed shared commands only.\n'
fi
case :${PATH-}: in
    *":$HOME/.local/bin:"*) ;;
    *) printf 'Add ~/.local/bin to your PATH to run quota-status and model-route.\n' >&2 ;;
esac
cat <<'EOF'

The development workflow defaults to compound-engineering. See the README for
installation commands for each host.
In ~/.config/multi-model-kit/config.json, set workflow entries to your own skill
names or use an empty string to skip a stage. Set workflow to {} to disable all
stages. If compound-engineering is unavailable in your terminal, set
terminalDispatch to "none".
EOF
