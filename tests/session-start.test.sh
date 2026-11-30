#!/bin/sh
set -eu
exec python3 -I -B - "$0" <<'PY'
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory


def test(tmp):
    package = tmp / "plugin package's cache"
    package.mkdir()
    repo = Path(sys.argv[1]).resolve().parent.parent
    for directory in ("bin", "config", "hooks", "rules"):
        shutil.copytree(repo / directory, package / directory)

    home = tmp / "isolated home"
    claude = home / "claude profile"
    codex = home / "codex profile"
    config = home / "config/multi-model-kit/config.json"
    workspace = tmp / "workspace"
    for directory in (claude, codex, config.parent, workspace):
        directory.mkdir(parents=True)

    # The hook can find Python and sh, with no installed model-route on PATH.
    tools = tmp / "tools"
    tools.mkdir()
    (tools / "python3").symlink_to(sys.executable)
    (tools / "sh").symlink_to("/bin/sh")
    env = {
        "HOME": str(home),
        "CLAUDE_CONFIG_DIR": str(claude),
        "CODEX_HOME": str(codex),
        "XDG_CONFIG_HOME": str(config.parent.parent),
        "PATH": str(tools),
        "CLAUDE_PLUGIN_ROOT": str(package),
    }
    hooks = json.loads((package / "hooks/hooks.json").read_text())["hooks"]
    command, = [hook["command"] for group in hooks["SessionStart"] for hook in group["hooks"]]

    def start(host, source="startup"):
        hook_env = {**env, "PLUGIN_ROOT": str(package)} if host == "codex" else env
        result = subprocess.run(
            ["/bin/sh", "-c", command], cwd=tmp, env=hook_env, check=True,
            input=json.dumps({"source": source, "cwd": str(workspace),
                              "hook_event_name": "SessionStart"}),
            capture_output=True, text=True,
        )
        assert not result.stderr, result.stderr
        return json.loads(result.stdout) if result.stdout else {}

    def check(host, label, expected, source="startup"):
        actual = start(host, source)
        assert actual == expected, (host, label, actual)
        print(f"ok - {host}: {label}")

    def context(text):
        return {"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": text}}

    assert shutil.which("model-route", path=env["PATH"]) is None
    route = package / "bin/model-route"
    quoted = shlex.quote(str(route))
    rules = (package / "rules/multi-model.md").read_text(encoding="utf-8")
    injected = context(f"{rules}\n调用 model-route 时优先使用此插件内的命令：{quoted}\n")
    resume = context("先读 `.handoff.md` 的压缩前检查点再继续。")
    mark = "<!-- BEGIN multi-model-kit -->\nOld rules\n<!-- END multi-model-kit -->\n"
    board = workspace / ".handoff.md"

    for host, instructions in (("claude", claude / "CLAUDE.md"), ("codex", codex / "AGENTS.md")):
        check(host, "default autoload injects one rules body and a quoted route", injected)
        resolved = subprocess.check_output(
            ["/bin/sh", "-c", f"{quoted} --settings"], cwd=workspace, env=env, text=True
        )
        assert json.loads(resolved)["autoload"] is True
        print(f"ok - {host}: injected route runs directly without a PATH install")
        check(host, "no board means no reminder", {}, "compact")
        board.touch()
        config.write_text('{"autoload": true}')
        check(host, "compaction injects only the checkpoint reminder", resume, "compact")
        instructions.write_text("<!-- BEGIN multi-model-kit -->\n")
        check(host, "a lone marker does not suppress rules", injected)
        instructions.write_text(mark)
        check(host, "global marker pair suppresses startup injection", {})
        check(host, "global marker pair still permits the compaction reminder", resume, "compact")
        config.write_text('{"autoload": false}')
        instructions.unlink()
        check(host, "autoload false suppresses startup injection", {})
        check(host, "autoload false suppresses the compaction reminder", {}, "compact")
        config.write_text("{")
        diagnostic = start(host)
        assert set(diagnostic) == {"systemMessage"} and len(diagnostic["systemMessage"].splitlines()) == 1
        assert "config.json" in diagnostic["systemMessage"], diagnostic
        print(f"ok - {host}: invalid config yields one diagnostic and exits successfully")
        config.unlink()
        board.unlink()

    override = codex / "AGENTS.override.md"
    (codex / "AGENTS.md").write_text(mark)
    override.write_text("Other instructions\n")
    check("codex", "a nonempty override shadows the global marker pair", injected)
    override.write_text("")
    check("codex", "an empty override falls back to AGENTS.md", {})
    (codex / "AGENTS.md").unlink()
    override.write_text(mark)
    check("codex", "a marker pair in the active override suppresses injection", {})
    check("claude", "Codex global instructions never suppress Claude rules", injected)


with TemporaryDirectory() as tmp:
    test(Path(tmp).resolve())
PY
