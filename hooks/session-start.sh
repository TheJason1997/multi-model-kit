#!/bin/sh
# Keep the host's JSON input on fd 3 while Python reads the script on stdin.
command -v python3 > /dev/null 2>&1 || {
    printf '%s\n' '{"systemMessage":"multi-model-kit: python3 not found"}'
    exit 0
}
exec python3 -I -B - "$0" 3<&0 <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys


def global_instructions(root):
    home = Path.home()
    # Codex supplies PLUGIN_ROOT and also exports CLAUDE_PLUGIN_ROOT for compatibility.
    # Compare it with this package so a value inherited from another shell is ignored.
    plugin_root = os.environ.get("PLUGIN_ROOT")
    if plugin_root and Path(plugin_root).resolve() == root:
        config = Path(os.environ.get("CODEX_HOME") or home / ".codex")
        names = ("AGENTS.override.md", "AGENTS.md")
    else:
        config = Path(os.environ.get("CLAUDE_CONFIG_DIR") or home / ".claude")
        names = ("CLAUDE.md",)

    for name in names:
        try:
            text = (config / name).read_text(encoding="utf-8")
        except FileNotFoundError:
            continue
        if text.strip():
            return text
    return ""


def context(event, root):
    route = root / "bin/model-route"
    settings = subprocess.run(
        [str(route), "--settings"], capture_output=True, text=True, check=True
    )
    if not json.loads(settings.stdout)["autoload"]:
        return None

    if event.get("source") == "compact":
        if (Path(event.get("cwd") or Path.cwd()) / ".handoff.md").is_file():
            return "先读 `.handoff.md` 的压缩前检查点再继续。"
        return None

    begin = "<!-- BEGIN multi-model-kit -->"
    end = "<!-- END multi-model-kit -->"
    lines = global_instructions(root).splitlines()
    if begin in lines and end in lines[lines.index(begin) + 1:]:
        return None

    rules = (root / "rules/multi-model.md").read_text(encoding="utf-8")
    quoted_route = "'" + str(route).replace("'", "'\"'\"'") + "'"
    return f"{rules}\n调用 model-route 时优先使用此插件内的命令：{quoted_route}\n"


try:
    with os.fdopen(3, encoding="utf-8") as stream:
        event = json.load(stream)
    extra_context = context(event, Path(sys.argv[1]).resolve().parent.parent)
except subprocess.CalledProcessError as error:
    detail = " ".join(error.stderr.splitlines()).strip() or "model-route --settings failed"
    print(json.dumps({"systemMessage": f"multi-model-kit: {detail}"}))
except (OSError, ValueError, KeyError, AttributeError) as error:
    detail = " ".join(str(error).splitlines())
    print(json.dumps({"systemMessage": f"multi-model-kit: {detail}"}))
else:
    if extra_context:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "SessionStart",
            "additionalContext": extra_context,
        }}))
PY
