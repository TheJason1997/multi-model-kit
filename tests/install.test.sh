#!/bin/sh
set -eu

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

pass() {
    printf 'ok - %s\n' "$1"
}

original_path=$PATH
repo=$(CDPATH= cd -P "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tmp=$(CDPATH= cd -P "$tmp" && pwd)
fake_repo=$tmp/fake\ repo
HOME=$tmp/fake\ home
export HOME
unset XDG_CONFIG_HOME CLAUDE_CONFIG_DIR CODEX_HOME PASEO_HOME
config=$HOME/.claude
begin='<!-- BEGIN multi-model-kit -->'
end='<!-- END multi-model-kit -->'
rule='Example global rule.'

mkdir -p "$fake_repo/rules" "$fake_repo/bin" "$fake_repo/config" "$config"
for skill in prompt-library dispatch task-handoff; do
    mkdir -p "$fake_repo/skills/$skill"
done
printf '%s\n' "$rule" > "$fake_repo/rules/multi-model.md"
printf '#!/bin/sh\nexit 0\n' > "$fake_repo/bin/quota-status"
chmod +x "$fake_repo/bin/quota-status"
cp -p "$repo/bin/model-route" "$fake_repo/bin/model-route"
cp "$repo/config/defaults.json" "$fake_repo/config/defaults.json"
cp "$repo/config/paseo-agent-profiles.json" "$fake_repo/config/paseo-agent-profiles.json"
cp "$repo/install.sh" "$fake_repo/install.sh" || fail 'could not copy the installer into the fixture'

install() {
    [ "$#" -ne 0 ] || set -- --host all --global --yes
    (cd "$tmp" && sh "$fake_repo/install.sh" "$@")
}

approved_uninstall() (
    script=$1
    shift
    sh "$script" --uninstall "$@" --plan --json > "$tmp/uninstall.plan"
    approved=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["digest"])' < "$tmp/uninstall.plan")
    sh "$script" --uninstall "$@" --apply --digest "$approved" --yes
)

reports() {
    grep -Fx "$1" "$tmp/check.out" >/dev/null || fail "missing check output: $1"
    pass "check reports $1"
}

same_file() {
    cmp -s "$1" "$2" || fail "$3"
    pass "$3"
}

printf '# Fresh home\n'
tar -cf "$tmp/before.tar" -C "$HOME" .
install --check > "$tmp/check.out"
for skill in prompt-library dispatch task-handoff; do
    reports "skill $skill: missing"
done
reports 'rules CLAUDE.md: missing'
tar -cf "$tmp/after.tar" -C "$HOME" .
same_file "$tmp/before.tar" "$tmp/after.tar" 'fresh home is unchanged by --check'

printf '# First install and rerun\n'
install
for skill in prompt-library dispatch task-handoff; do
    target=$config/skills/$skill
    [ -L "$target" ] && [ "$(readlink "$target")" = "$fake_repo/skills/$skill" ] ||
        fail "wrong link for $skill"
    pass "$skill links to its source directory"
done
printf '%s\n%s\n%s\n' "$begin" "$rule" "$end" > "$tmp/expected"
same_file "$tmp/expected" "$config/CLAUDE.md" 'first install writes the rules between the markers'
install
same_file "$tmp/expected" "$config/CLAUDE.md" 'rerun keeps the same bytes and one marker pair'

printf '# Existing user content\n'
printf '# Personal rules  \r\n\nKeep this line.  ' > "$tmp/original"
cp "$tmp/original" "$config/CLAUDE.md"
{
    cat "$tmp/original"
    printf '\n%s\n%s\n%s\n' "$begin" "$rule" "$end"
} > "$tmp/expected"
install
same_file "$tmp/expected" "$config/CLAUDE.md" 'append keeps existing user bytes, even without a final newline'

{
    printf '# Personal rules  \r\n\n%s\nOld rule line one.\nOld rule line two.\n%s\n' "$begin" "$end"
    printf '\nKeep this line.  \r\nNo final newline.'
} > "$config/CLAUDE.md"
{
    printf '# Personal rules  \r\n\n%s\n%s\n%s\n' "$begin" "$rule" "$end"
    printf '\nKeep this line.  \r\nNo final newline.'
} > "$tmp/expected"
install
same_file "$tmp/expected" "$config/CLAUDE.md" 'replacement preserves surrounding bytes exactly'

printf '# Check an installed home\n'
tar -cf "$tmp/before.tar" -C "$HOME" .
install --check > "$tmp/check.out"
for skill in prompt-library dispatch task-handoff; do
    reports "skill $skill: installed"
done
reports 'rules CLAUDE.md: installed'
tar -cf "$tmp/after.tar" -C "$HOME" .
same_file "$tmp/before.tar" "$tmp/after.tar" 'installed home is unchanged by --check'

printf '# Conflict\n'
HOME=$tmp/conflict\ home
config=$HOME/.claude
mkdir -p "$config/skills/prompt-library"
printf 'User skill\n' > "$config/skills/prompt-library/SKILL.md"
cp "$config/skills/prompt-library/SKILL.md" "$tmp/user-skill"
if install > "$tmp/conflict.out" 2>&1; then
    fail 'install succeeded despite an existing user skill directory'
fi
grep -F 'prompt-library' "$tmp/conflict.out" >/dev/null || fail 'conflict error did not name the skill'
pass 'install rejects a conflicting directory and names the skill'
[ -d "$config/skills/prompt-library" ] && [ ! -L "$config/skills/prompt-library" ] ||
    fail 'conflicting directory was replaced'
same_file "$tmp/user-skill" "$config/skills/prompt-library/SKILL.md" 'conflicting directory retains its contents'
install --check > "$tmp/check.out"
reports 'skill prompt-library: conflict'

printf '# Skill link pointing elsewhere\n'
HOME=$tmp/elsewhere\ home
config=$HOME/.claude
mkdir -p "$config/skills" "$tmp/other skill"
ln -s "$tmp/other skill" "$config/skills/dispatch"
if install > "$tmp/conflict.out" 2>&1; then
    fail 'install succeeded despite a skill link pointing elsewhere'
fi
grep -F 'Cannot install skill dispatch' "$tmp/conflict.out" >/dev/null ||
    fail 'conflict error did not name the foreign skill link'
[ "$(readlink "$config/skills/dispatch")" = "$tmp/other skill" ] || fail 'foreign skill link was changed'
pass 'install rejects a skill link pointing elsewhere and leaves it alone'

printf '# CLAUDE.md is a symbolic link\n'
HOME=$tmp/link\ home
config=$HOME/.claude
mkdir -p "$config" "$tmp/linked"
printf 'Linked user rules.\n' > "$tmp/linked/CLAUDE.md"
ln -s "$tmp/linked/CLAUDE.md" "$config/CLAUDE.md"
install
[ -L "$config/CLAUDE.md" ] || fail 'CLAUDE.md link was replaced by a regular file'
pass 'CLAUDE.md stays a symbolic link'
printf 'Linked user rules.\n%s\n%s\n%s\n' "$begin" "$rule" "$end" > "$tmp/expected"
same_file "$tmp/expected" "$tmp/linked/CLAUDE.md" 'rules are written through the link to the real file'

printf '# Unpaired marker\n'
HOME=$tmp/unpaired\ home
config=$HOME/.claude
mkdir -p "$config"
printf 'top\n%s\nold\nUSER KEEP ME\n' "$begin" > "$config/CLAUDE.md"
cp "$config/CLAUDE.md" "$tmp/original"
if install > "$tmp/unpaired.out" 2>&1; then
    fail 'install succeeded despite an unpaired marker'
fi
same_file "$tmp/original" "$config/CLAUDE.md" 'unpaired marker stops the install and keeps user bytes'
[ ! -e "$config/skills" ] || fail 'skills were linked despite an unpaired marker'
pass 'unpaired marker stops the install before any skill is linked'
install --check > "$tmp/check.out"
reports 'rules CLAUDE.md: conflict'

printf '# Skip tools without a config directory\n'
HOME=$tmp/skipped\ home
mkdir -p "$HOME/.agents/skills/dispatch"
install --check > "$tmp/check.out"
for tool in Codex Gemini; do
    for skill in prompt-library dispatch task-handoff; do
        reports "$tool skill $skill: skipped"
    done
done
reports 'Codex rules AGENTS.md: skipped'
reports 'Gemini rules GEMINI.md: skipped'
for skill in prompt-library dispatch task-handoff; do
    reports "skill $skill: skipped"
done
reports 'rules CLAUDE.md: skipped'
tar -cf "$tmp/before.tar" -C "$HOME" .agents
install > "$tmp/install.out"
grep -Fx 'No Claude, Codex, or Gemini config directory found. Installed shared commands only.' "$tmp/install.out" >/dev/null ||
    fail 'install did not explain that no host config directories exist'
pass 'install reports that all host config directories are absent'
tar -cf "$tmp/after.tar" -C "$HOME" .agents
same_file "$tmp/before.tar" "$tmp/after.tar" 'skipping Codex leaves the shared skill directory alone'
[ ! -e "$HOME/.claude" ] && [ ! -e "$HOME/.codex" ] && [ ! -e "$HOME/.gemini" ] ||
    fail 'install created a config directory for a skipped tool'
pass 'install skips absent Codex and Gemini config directories'

printf '# First install and rerun with Codex and Gemini\n'
HOME=$tmp/multi-tool\ home
codex_file=$HOME/.codex/AGENTS.md
gemini_file=$HOME/.gemini/GEMINI.md
mkdir -p "$HOME/.codex" "$HOME/.gemini"
install --check > "$tmp/check.out"
for tool in Codex Gemini; do
    for skill in prompt-library dispatch task-handoff; do
        reports "$tool skill $skill: missing"
    done
done
reports 'Codex rules AGENTS.md: missing'
reports 'Gemini rules GEMINI.md: missing'
install
[ ! -e "$HOME/.claude" ] || fail 'install created a Claude directory in a non-Claude home'
pass 'Codex and Gemini install without a Claude config directory'
printf '%s\n%s\n%s\n' "$begin" "$rule" "$end" > "$tmp/expected"
same_file "$tmp/expected" "$codex_file" 'first install writes the Codex rules'
same_file "$tmp/expected" "$gemini_file" 'first install writes the Gemini rules'
for skill_dir in "$HOME/.agents/skills" "$HOME/.gemini/skills"; do
    for skill in prompt-library dispatch task-handoff; do
        link=$skill_dir/$skill
        [ -L "$link" ] && [ "$(readlink "$link")" = "$fake_repo/skills/$skill" ] ||
            fail "wrong target for $link"
    done
    pass "all skills link to their sources in ${skill_dir#"$HOME"/}"
done
install
same_file "$tmp/expected" "$codex_file" 'Codex rerun keeps the same bytes and one marker pair'
same_file "$tmp/expected" "$gemini_file" 'Gemini rerun keeps the same bytes and one marker pair'
install --check > "$tmp/check.out"
for tool in Codex Gemini; do
    for skill in prompt-library dispatch task-handoff; do
        reports "$tool skill $skill: installed"
    done
done
reports 'Codex rules AGENTS.md: installed'
reports 'Gemini rules GEMINI.md: installed'

printf '# Existing Codex and Gemini user content\n'
for file in "$codex_file" "$gemini_file"; do
    filename=${file##*/}
    mkdir -p "$tmp/${filename%.md}"
    linked_file=$tmp/${filename%.md}/user.md
    printf '# Personal rules  \r\n\nUser text without a final newline.  ' > "$linked_file"
    {
        cat "$linked_file"
        printf '\n%s\n%s\n%s\n' "$begin" "$rule" "$end"
    } > "$tmp/expected"
    rm "$file"
    ln -s "$linked_file" "$file"
    install
    [ "$(readlink "$file")" = "$linked_file" ] || fail "$filename link was changed"
    same_file "$tmp/expected" "$linked_file" "$filename appends through the link and preserves existing user bytes"

    {
        printf '# Personal rules  \r\n\n%s\nOld rule.\n%s\n' "$begin" "$end"
        printf '\nUser text without a final newline.  '
    } > "$linked_file"
    {
        printf '# Personal rules  \r\n\n%s\n%s\n%s\n' "$begin" "$rule" "$end"
        printf '\nUser text without a final newline.  '
    } > "$tmp/expected"
    install
    [ "$(readlink "$file")" = "$linked_file" ] || fail "$filename link was changed"
    same_file "$tmp/expected" "$linked_file" "$filename replaces rules through the link and preserves surrounding bytes"
done

printf '# Conflicts prevent writes to all targets\n'
for tool in Claude Codex Gemini; do
    HOME=$tmp/$tool\ conflict\ home
    mkdir -p "$HOME/.codex" "$HOME/.gemini" "$HOME/.claude"
    case $tool in
        Claude)
            file=$HOME/.claude/CLAUDE.md
            skill_dir=$HOME/.claude/skills
            label=
            ;;
        Codex)
            file=$HOME/.codex/AGENTS.md
            skill_dir=$HOME/.agents/skills
            label='Codex '
            ;;
        Gemini)
            file=$HOME/.gemini/GEMINI.md
            skill_dir=$HOME/.gemini/skills
            label='Gemini '
            ;;
    esac
    printf 'User text\n%s\nOld rule.\nKeep this line.\n' "$begin" > "$file"
    install --check > "$tmp/check.out"
    reports "${label}rules ${file##*/}: conflict"
    tar -cf "$tmp/before.tar" -C "$HOME" .
    if install > "$tmp/conflict.out" 2>&1; then
        fail "install succeeded despite an unpaired marker in $file"
    fi
    grep -F "$file has unpaired or repeated markers" "$tmp/conflict.out" >/dev/null ||
        fail "marker conflict error did not name $file"
    tar -cf "$tmp/after.tar" -C "$HOME" .
    same_file "$tmp/before.tar" "$tmp/after.tar" "$tool marker conflict leaves all targets untouched"

    printf 'User text.\n' > "$file"
    mkdir -p "$skill_dir/task-handoff"
    printf 'User skill.\n' > "$skill_dir/task-handoff/SKILL.md"
    install --check > "$tmp/check.out"
    reports "${label}skill task-handoff: conflict"
    tar -cf "$tmp/before.tar" -C "$HOME" .
    if install > "$tmp/conflict.out" 2>&1; then
        fail "install succeeded despite a conflicting skill in $skill_dir"
    fi
    grep -F "$skill_dir/task-handoff" "$tmp/conflict.out" >/dev/null ||
        fail 'skill conflict error did not name the conflicting path'
    tar -cf "$tmp/after.tar" -C "$HOME" .
    same_file "$tmp/before.tar" "$tmp/after.tar" "$tool skill conflict leaves all targets untouched"
done

printf '# Blocked skill directory\n'
HOME=$tmp/blocked\ home
mkdir -p "$HOME/.codex" "$HOME/.gemini"
printf 'User file.\n' > "$HOME/.agents"
install --check > "$tmp/check.out"
reports 'Codex skill dispatch: conflict'
tar -cf "$tmp/before.tar" -C "$HOME" .
if install > "$tmp/conflict.out" 2>&1; then
    fail 'install succeeded despite a file blocking the Codex skill directory'
fi
tar -cf "$tmp/after.tar" -C "$HOME" .
same_file "$tmp/before.tar" "$tmp/after.tar" 'a blocked skill directory leaves all targets untouched'

printf '# Unwritable or broken destinations stop the install before any write\n'
for case in readonly dangling crlf readonly-dir closed-dir; do
    HOME=$tmp/$case\ home
    mkdir -p "$HOME/.codex" "$HOME/.gemini"
    case $case in
        readonly) printf 'user\n' > "$HOME/.codex/AGENTS.md"; chmod 444 "$HOME/.codex/AGENTS.md" ;;
        dangling) ln -s "$tmp/nowhere/x.md" "$HOME/.codex/AGENTS.md" ;;
        crlf) printf 'user\r\n%s\r\nold\r\n%s\r\n' "$begin" "$end" > "$HOME/.codex/AGENTS.md" ;;
        readonly-dir) mkdir -p "$HOME/.agents/skills"; chmod 555 "$HOME/.agents/skills" ;;
        closed-dir) chmod 600 "$HOME/.codex" ;;
    esac
    install --check > "$tmp/check.out"
    case $case in
        readonly-dir) reports 'Codex skill dispatch: conflict' ;;
        *) reports 'Codex rules AGENTS.md: conflict' ;;
    esac
    [ "$case" != closed-dir ] || chmod 700 "$HOME/.codex"
    tar -cf "$tmp/before.tar" -C "$HOME" .
    [ "$case" != closed-dir ] || chmod 600 "$HOME/.codex"
    if install > "$tmp/conflict.out" 2>&1; then
        fail "install succeeded despite a $case Codex destination"
    fi
    [ "$case" != closed-dir ] || chmod 700 "$HOME/.codex"
    tar -cf "$tmp/after.tar" -C "$HOME" .
    same_file "$tmp/before.tar" "$tmp/after.tar" "a $case Codex destination leaves all targets untouched"
    chmod -R u+w "$HOME"
done

printf '# An existing file without the rules reports missing\n'
HOME=$tmp/plain\ home
mkdir -p "$HOME/.codex"
printf 'user\n' > "$HOME/.codex/AGENTS.md"
install --check > "$tmp/check.out"
reports 'Codex rules AGENTS.md: missing'

printf '# Install quota-status\n'
HOME=$tmp/command\ home
command_dir=$HOME/.local/bin
command_link=$command_dir/quota-status
mkdir -p "$HOME"
tar -cf "$tmp/before.tar" -C "$HOME" .
PATH=/usr/bin:/bin install --check > "$tmp/check.out" 2> "$tmp/check.err"
reports 'command quota-status: missing'
reports 'command model-route: missing'
[ "$(wc -l < "$tmp/check.out")" -eq 14 ] &&
    [ "$(tail -n 2 "$tmp/check.out")" = "$(printf 'command quota-status: missing\ncommand model-route: missing')" ] ||
    fail 'command statuses should be the last two of 14 check lines'
[ ! -s "$tmp/check.err" ] || fail '--check printed a PATH hint'
tar -cf "$tmp/after.tar" -C "$HOME" .
same_file "$tmp/before.tar" "$tmp/after.tar" 'checking a missing command leaves HOME untouched and prints no hint'

PATH=/usr/bin:/bin install 2> "$tmp/install.err"
[ -L "$command_link" ] && [ "$(readlink "$command_link")" = "$fake_repo/bin/quota-status" ] ||
    fail 'quota-status does not link to the repository command'
pass 'fresh install links quota-status to the repository command'
route_link=$command_dir/model-route
[ -L "$route_link" ] && [ "$(readlink "$route_link")" = "$fake_repo/bin/model-route" ] ||
    fail 'model-route does not link to the repository command'
"$route_link" --settings >/dev/null
pass 'fresh install links a working model-route to the repository command'
[ "$(cat "$tmp/install.err")" = 'Add ~/.local/bin to your PATH to run quota-status and model-route.' ] ||
    fail 'install did not print one PATH hint when the directory was absent'
pass 'install hints when ~/.local/bin is missing from PATH'

PATH=/usr/bin:"$command_dir":/bin install > "$tmp/install.out"
for text in 'defaults to compound-engineering' 'the README' 'config.json' 'your own skill' \
    'empty string' 'workflow to {}' 'terminalDispatch to "none"'; do
    grep -F "$text" "$tmp/install.out" >/dev/null || fail "missing workflow guidance: $text"
done
pass 'install explains how to choose or disable workflow stages and terminal dispatch'

ls -di "$command_link" > "$tmp/link.before"
ls -di "$route_link" > "$tmp/route.before"
PATH=/usr/bin:"$command_dir":/bin install 2> "$tmp/install.err"
[ ! -s "$tmp/install.err" ] || fail 'install printed a PATH hint despite the directory being on PATH'
pass 'install is quiet when ~/.local/bin is on PATH'
ls -di "$command_link" > "$tmp/link.after"
same_file "$tmp/link.before" "$tmp/link.after" 'rerun leaves the existing quota-status link untouched'
ls -di "$route_link" > "$tmp/route.after"
same_file "$tmp/route.before" "$tmp/route.after" 'rerun leaves the existing model-route link untouched'
install --check > "$tmp/check.out"
reports 'command quota-status: installed'
reports 'command model-route: installed'

rm "$command_link"
ln -s '../../../fake repo/bin/quota-status' "$command_link"
PATH=/usr/bin:"$command_dir":/bin install 2> "$tmp/install.err"
[ "$(readlink "$command_link")" = '../../../fake repo/bin/quota-status' ] ||
    fail 'install replaced a relative link to the repository command'
pass 'install preserves a relative link to the repository command'

printf '# quota-status conflicts prevent writes to all targets\n'
for case in file foreign-link directory readonly-dir closed-dir; do
    HOME=$tmp/command\ $case\ home
    command_dir=$HOME/.local/bin
    command_link=$command_dir/quota-status
    mkdir -p "$command_dir" "$HOME/.codex" "$HOME/.gemini"
    case $case in
        file) printf 'User command.\n' > "$command_link" ;;
        foreign-link) ln -s "$fake_repo/install.sh" "$command_link" ;;
        directory) mkdir "$command_link" ;;
        readonly-dir) chmod 555 "$command_dir" ;;
        closed-dir) chmod 600 "$command_dir" ;;
    esac
    [ "$case" != closed-dir ] || chmod 700 "$command_dir"
    tar -cf "$tmp/before.tar" -C "$HOME" .
    [ "$case" != closed-dir ] || chmod 600 "$command_dir"
    install --check > "$tmp/check.out"
    reports 'command quota-status: conflict'
    if install > "$tmp/conflict.out" 2>&1; then
        fail "install succeeded despite a $case quota-status destination"
    fi
    grep -F "$command_link" "$tmp/conflict.out" >/dev/null ||
        fail "command conflict error did not name $command_link"
    [ "$case" != closed-dir ] || chmod 700 "$command_dir"
    tar -cf "$tmp/after.tar" -C "$HOME" .
    same_file "$tmp/before.tar" "$tmp/after.tar" "a $case quota-status destination leaves HOME untouched"
    chmod u+w "$command_dir"
done

printf '# Our link in a read-only directory is still installed\n'
HOME=$tmp/readonly\ bin\ home
mkdir -p "$HOME/.local/bin"
ln -s "$fake_repo/bin/quota-status" "$HOME/.local/bin/quota-status"
chmod 555 "$HOME/.local/bin"
install --check > "$tmp/check.out"
reports 'command quota-status: installed'
chmod 755 "$HOME/.local/bin"

printf '# model-route conflict prevents all writes\n'
HOME=$tmp/route\ conflict\ home
mkdir -p "$HOME/.local/bin" "$HOME/.claude" "$HOME/.codex" "$HOME/.gemini"
route_link=$HOME/.local/bin/model-route
ln -s "$fake_repo/bin/quota-status" "$route_link"
install --check > "$tmp/check.out"
reports 'command quota-status: missing'
reports 'command model-route: conflict'
tar -cf "$tmp/before.tar" -C "$HOME" .
if install > "$tmp/conflict.out" 2>&1; then
    fail 'install succeeded despite a conflicting model-route link'
fi
grep -F "Cannot install command model-route: $route_link" "$tmp/conflict.out" >/dev/null ||
    fail 'model-route error did not name its conflicting path'
tar -cf "$tmp/after.tar" -C "$HOME" .
same_file "$tmp/before.tar" "$tmp/after.tar" 'a model-route conflict leaves all targets untouched'

printf '# Autoload round trip\n'
HOME=$tmp/autoload\ home
settings=$HOME/.config/multi-model-kit/config.json
claude_file=$HOME/.claude/CLAUDE.md
codex_file=$HOME/.codex/AGENTS.md
gemini_file=$HOME/.gemini/GEMINI.md
mkdir -p "${settings%/*}" "$HOME/.claude" "$HOME/.codex"
printf '{"autoload": true}\n' > "$settings"
printf 'User prefix  \r\n' > "$claude_file"
install
printf 'User suffix  \r\nNo final newline.  ' >> "$claude_file"
printf 'User prefix  \r\nUser suffix  \r\nNo final newline.  ' > "$tmp/disabled"
printf '{"autoload": false}\n' > "$settings"
mkdir -p "$HOME/.gemini"
tar -cf "$tmp/before.tar" -C "$HOME" .
install --check > "$tmp/check.out"
reports 'rules CLAUDE.md: outdated'
reports 'Codex rules AGENTS.md: outdated'
reports 'Gemini rules GEMINI.md: disabled'
tar -cf "$tmp/after.tar" -C "$HOME" .
same_file "$tmp/before.tar" "$tmp/after.tar" 'checking disabled autoload leaves existing blocks intact'

link_inodes() {
    ls -di "$HOME/.local/bin/"* "$HOME/.claude/skills/"* "$HOME/.agents/skills/"*
}
link_inodes > "$tmp/links.before"
install
same_file "$tmp/disabled" "$claude_file" 'autoload false removes the block and preserves exact outside bytes'
[ -f "$codex_file" ] && [ ! -s "$codex_file" ] || fail 'autoload false did not remove a rules-only block'
[ ! -e "$gemini_file" ] || fail 'autoload false created an instruction file'
pass 'autoload false empties a rules-only file and skips creating a missing file'
link_inodes > "$tmp/links.after"
same_file "$tmp/links.before" "$tmp/links.after" 'autoload false keeps installed skill and command links'
install --check > "$tmp/check.out"
reports 'rules CLAUDE.md: disabled'
reports 'Codex rules AGENTS.md: disabled'
reports 'Gemini rules GEMINI.md: disabled'
reports 'Gemini skill dispatch: installed'
printf '{"autoload": true}\n' > "$settings"
install
install --check > "$tmp/check.out"
reports 'rules CLAUDE.md: installed'
reports 'Codex rules AGENTS.md: installed'
reports 'Gemini rules GEMINI.md: installed'
sed "/^$begin$/,/^$end$/d" "$claude_file" > "$tmp/roundtrip"
# The installer needs a separator newline to append a marker after an unterminated line.
{ cat "$tmp/disabled"; printf '\n'; } > "$tmp/roundtrip.expected"
same_file "$tmp/roundtrip.expected" "$tmp/roundtrip" 'autoload true restores the block after the original user bytes'

printf '# Bad settings fail before writes\n'
printf '{"workflow": {"plan": false}}\n' > "$settings"
tar -cf "$tmp/before.tar" -C "$HOME" .
for mode in install check; do
    set --
    [ "$mode" != check ] || set -- --check
    if install "$@" > "$tmp/config.out" 2> "$tmp/config.err"; then
        fail "$mode succeeded despite invalid settings"
    fi
    [ ! -s "$tmp/config.out" ] && grep -F 'workflow.plan' "$tmp/config.err" >/dev/null ||
        fail "$mode did not report the invalid settings field"
    pass "$mode rejects bad settings and names the field"
done
tar -cf "$tmp/after.tar" -C "$HOME" .
same_file "$tmp/before.tar" "$tmp/after.tar" 'invalid settings leave HOME untouched'

printf '# Migrate one host at a time\n'
HOME=$tmp/migrate\ home
claude_file=$HOME/.claude/CLAUDE.md
codex_file=$HOME/.codex/AGENTS.md
linked_file=$HOME/linked.md
mkdir -p "$HOME/.claude" "$HOME/.codex" "$HOME/.gemini" "$HOME/other-skill"
printf 'Prefix  \r\n' > "$linked_file"
ln -s ../linked.md "$codex_file"
install
printf 'Suffix  \r\nNo final newline.  ' >> "$linked_file"
printf 'Prefix  \r\nSuffix  \r\nNo final newline.  ' > "$tmp/expected"
codex_skills=$HOME/.agents/skills
rm "$codex_skills/dispatch" "$codex_skills/prompt-library"
ln -s ../../other-skill "$codex_skills/dispatch"
mkdir "$codex_skills/prompt-library"
printf 'User skill\n' > "$codex_skills/prompt-library/SKILL.md"
tar -cf "$tmp/foreign.before" -C "$codex_skills" dispatch prompt-library
tar -cf "$tmp/before.tar" -C "$HOME" .claude .gemini .local

install --check > "$tmp/check.before"
tar -cf "$tmp/check-home.before" -C "$HOME" .
install --migrate-to-plugin codex --check > "$tmp/check.out" 2> "$tmp/check.err"
same_file "$tmp/check.before" "$tmp/check.out" '--check reports normal status when combined with migration'
grep -F 'not a migration preview' "$tmp/check.err" >/dev/null ||
    fail 'combined check did not explain that it is not a migration preview'
pass 'combined check explains its output on stderr'
tar -cf "$tmp/check-home.after" -C "$HOME" .
same_file "$tmp/check-home.before" "$tmp/check-home.after" 'combined check leaves HOME untouched'
install --migrate-to-plugin codex
[ "$(readlink "$codex_file")" = ../linked.md ] || fail 'migration replaced the instruction symlink'
same_file "$tmp/expected" "$linked_file" 'migration writes through the instruction symlink and preserves outside bytes'
[ ! -L "$codex_skills/task-handoff" ] || fail 'migration kept an owned skill link'
pass 'Codex migration removes its own skill links'
tar -cf "$tmp/foreign.after" -C "$codex_skills" dispatch prompt-library
same_file "$tmp/foreign.before" "$tmp/foreign.after" 'migration preserves foreign links and same-name user skill directories'
tar -cf "$tmp/after.tar" -C "$HOME" .claude .gemini .local
same_file "$tmp/before.tar" "$tmp/after.tar" 'Codex migration leaves Claude, Gemini and the command links untouched'
tar -cf "$tmp/before.tar" -C "$HOME" .
install --migrate-to-plugin codex
tar -cf "$tmp/after.tar" -C "$HOME" .
same_file "$tmp/before.tar" "$tmp/after.tar" 'repeating the Codex migration leaves HOME untouched'

tar -cf "$tmp/before.tar" -C "$HOME" .codex .agents linked.md .gemini .local
install --migrate-to-plugin claude
[ -f "$claude_file" ] && [ ! -s "$claude_file" ] || fail 'Claude migration kept its rules'
for skill in prompt-library dispatch task-handoff; do
    [ ! -L "$HOME/.claude/skills/$skill" ] || fail "Claude migration kept its $skill link"
done
pass 'Claude migration removes its rules and skill links'
tar -cf "$tmp/after.tar" -C "$HOME" .codex .agents linked.md .gemini .local
same_file "$tmp/before.tar" "$tmp/after.tar" 'Claude migration leaves Codex, Gemini and the command links untouched'

printf '# Migration rejects shared rules and skills before any writes\n'
for scenario in common-file codex-link claude-link hard-link skill-dir closed-skill-dir closed-skill-parent unreadable-skill-dir; do
    HOME=$tmp/migrate-$scenario
    claude_file=$HOME/.claude/CLAUDE.md
    codex_file=$HOME/.codex/AGENTS.md
    codex_skills=$HOME/.agents/skills
    mkdir -p "$HOME/.claude" "$HOME/.codex" "$HOME/.gemini"
    printf 'Prefix  \r\n' > "$codex_file"
    install > "$tmp/install.out" 2> "$tmp/install.err"
    printf 'Suffix without final newline.  ' >> "$codex_file"
    case $scenario in
        common-file)
            mv "$codex_file" "$HOME/shared.md"
            rm "$claude_file"
            ln -s ../shared.md "$claude_file"
            ln -s ../shared.md "$codex_file"
            ;;
        codex-link)
            mv "$codex_file" "$claude_file"
            ln -s ../.claude/CLAUDE.md "$codex_file"
            ;;
        claude-link)
            rm "$claude_file"
            ln -s ../.codex/AGENTS.md "$claude_file"
            ;;
        hard-link)
            rm "$claude_file"
            ln "$codex_file" "$claude_file"
            ;;
        skill-dir)
            mv "$codex_skills" "$HOME/shared-skills"
            mv "$HOME/.gemini/skills" "$HOME/old-gemini-skills"
            ln -s ../shared-skills "$codex_skills"
            ln -s ../shared-skills "$HOME/.gemini/skills"
            ;;
    esac
    closed_dir=
    closed_mode=600
    case $scenario in
        closed-skill-dir) closed_dir=$codex_skills ;;
        closed-skill-parent) closed_dir=${codex_skills%/*} ;;
        unreadable-skill-dir) closed_dir=$codex_skills; closed_mode=300 ;;
    esac
    [ -z "$closed_dir" ] || chmod 700 "$closed_dir"
    tar -cf "$tmp/before.tar" -C "$HOME" .
    [ -z "$closed_dir" ] || chmod "$closed_mode" "$closed_dir"
    result=0
    install --migrate-to-plugin codex > "$tmp/migrate.out" 2> "$tmp/migrate.err" || result=$?
    [ -z "$closed_dir" ] || chmod 700 "$closed_dir"
    tar -cf "$tmp/after.tar" -C "$HOME" .
    [ "$result" -ne 0 ] || fail "migration accepted $scenario"
    case $scenario in
        closed-*|unreadable-*) set -- "$closed_dir" ;;
        skill-dir) set -- "$codex_skills" "$HOME/.gemini/skills" Codex Gemini ;;
        *) set -- "$codex_file" "$claude_file" Codex Claude ;;
    esac
    for field do
        grep -F "$field" "$tmp/migrate.err" >/dev/null || fail "$scenario error omitted $field"
    done
    same_file "$tmp/before.tar" "$tmp/after.tar" "$scenario leaves instructions, skills and commands untouched"
done

printf '# Migration skips absent hosts and shared paths that need no changes\n'
HOME=$tmp/migrate-absent
mkdir -p "$HOME/.claude"
install > "$tmp/install.out" 2> "$tmp/install.err"
mkdir -p "$HOME/.agents"
ln -s ../.claude/skills "$HOME/.agents/skills"
tar -cf "$tmp/before.tar" -C "$HOME" .
install --migrate-to-plugin codex
tar -cf "$tmp/after.tar" -C "$HOME" .
same_file "$tmp/before.tar" "$tmp/after.tar" 'absent Codex leaves shared skills and the rest of HOME untouched'

settings=$HOME/.config/multi-model-kit/config.json
mkdir -p "${settings%/*}"
printf '{malformed settings\n' > "$settings"
tar -cf "$tmp/before.tar" -C "$HOME" .
install --migrate-to-plugin codex
tar -cf "$tmp/after.tar" -C "$HOME" .
same_file "$tmp/before.tar" "$tmp/after.tar" 'migration for absent Codex skips malformed settings and leaves HOME untouched'

HOME=$tmp/migrate-no-changes
settings=$HOME/.config/multi-model-kit/config.json
mkdir -p "$HOME/.codex" "$HOME/.claude/skills" "$HOME/.gemini" "$HOME/.agents" "${settings%/*}"
printf '{"autoload": false}\n' > "$settings"
printf 'User rules.\n' > "$HOME/.claude/CLAUDE.md"
ln -s ../.claude/CLAUDE.md "$HOME/.codex/AGENTS.md"
ln -s ../.claude/skills "$HOME/.agents/skills"
chmod 555 "$HOME/.codex" "$HOME/.claude" "$HOME/.gemini"
tar -cf "$tmp/before.tar" -C "$HOME" .
result=0
install --migrate-to-plugin codex > "$tmp/migrate.out" 2> "$tmp/migrate.err" || result=$?
install --check > "$tmp/check.out" || result=$?
tar -cf "$tmp/after.tar" -C "$HOME" .
chmod u+w "$HOME/.codex" "$HOME/.claude" "$HOME/.gemini"
[ "$result" -eq 0 ] || fail 'migration or check failed without any rules to remove'
reports 'rules CLAUDE.md: disabled'
reports 'Codex rules AGENTS.md: disabled'
reports 'Gemini rules GEMINI.md: disabled'
same_file "$tmp/before.tar" "$tmp/after.tar" 'shared paths without owned content stay intact in read-only config dirs'

printf '# Agent install plans\n'
HOME=$tmp/agent\ home
mkdir -p "$HOME/.claude" "$HOME/.codex" "$HOME/.agents/skills/dispatch"
printf 'Codex user skill\n' > "$HOME/.agents/skills/dispatch/SKILL.md"
tar -cf "$tmp/agent.before" -C "$HOME" .
install --host claude --global --plan --json > "$tmp/plan.json"
tar -cf "$tmp/agent.after" -C "$HOME" .
same_file "$tmp/agent.before" "$tmp/agent.after" 'planning leaves HOME untouched'
digest=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["digest"])' < "$tmp/plan.json")
printf 'New user rules\n' > "$HOME/.claude/CLAUDE.md"
result=0
install --host claude --global --apply --digest "$digest" --yes > "$tmp/apply.out" 2>&1 || result=$?
[ "$result" -eq 3 ] || fail 'stale approval must exit with a conflict'
[ ! -e "$HOME/.claude/skills" ] || fail 'stale approval modified the target'
install --host claude --global --plan --json > "$tmp/plan.json"
digest=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["digest"])' < "$tmp/plan.json")
install --host claude --global --apply --digest "$digest" --yes
[ -L "$HOME/.claude/skills/dispatch" ] && [ ! -L "$HOME/.agents/skills/dispatch" ] &&
    [ "$(cat "$HOME/.agents/skills/dispatch/SKILL.md")" = 'Codex user skill' ] ||
    fail 'a scoped Claude apply must leave Codex alone'
pass 'approved scoped apply installs only Claude'

printf '# Saved routing choices and offline fallback preview\n'
settings=$HOME/.config/multi-model-kit/config.json
mkdir -p "${settings%/*}"
printf '%s\n' '{"enabled":["claude","gemini"],"fallback":["gemini","claude"],"takeover":"on","roles":{"design":{"effort":"high"}}}' > "$settings"
cp "$settings" "$tmp/saved.json"
install --host claude --global --plan --json > "$tmp/plan.json"
python3 - "$tmp/plan.json" <<'PY'
import json, sys
plan = json.load(open(sys.argv[1]))
assert plan["subscriptions"]["disabled"] == ["codex"], plan["subscriptions"]
assert plan["fallbackSuggestions"]
assert all(route["provider"] in {"claude", "gemini"} for route in plan["fallbackSuggestions"].values())
assert plan["takeover"]["setting"] == "on"
PY
same_file "$tmp/saved.json" "$settings" 'fallback preview preserves the saved config bytes'
digest=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["digest"])' < "$tmp/plan.json")
install --host claude --global --apply --digest "$digest" --yes > "$tmp/rerun.out"
same_file "$tmp/saved.json" "$settings" 'rerun preserves takeover, fallback and role overrides'
python3 - "$fake_repo/install.sh" "$tmp/non-tty.json" <<'PY'
import json, subprocess, sys
with open(sys.argv[2], "w") as output:
    result = subprocess.run(["sh", sys.argv[1], "--host", "claude", "--global"],
                            stdout=output, stdin=subprocess.DEVNULL, start_new_session=True, timeout=5)
assert result.returncode == 2, result.returncode
assert json.load(open(sys.argv[2]))["digest"]
PY
pass 'unattended installer returns decision status and a plan without hanging'

printf '# Explicit ZeroSub settings\n'
python3 - "$fake_repo/install.sh" "$settings" "$tmp/zerosub home" <<'PYTEST'
import json
import os
from pathlib import Path
import subprocess
import sys

script, source, home = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3])
original = source.read_bytes()
settings = home / ".config/multi-model-kit/config.json"
settings.parent.mkdir(parents=True)
settings.write_bytes(original)
env = dict(os.environ, HOME=str(home))

def run(*args, status=0):
    result = subprocess.run(["sh", script, "--host", "claude", "--global", *args],
                            env=env, capture_output=True, text=True, timeout=15)
    assert result.returncode == status, (args, result.stdout, result.stderr)
    return result

def plan(*args):
    return json.loads(run("--plan", "--json", *args).stdout)

baseline = plan()
assert baseline["settings"]["zerosub"] is None and baseline["settings"]["takeover"] == "on"
proposals = {state: plan("--zerosub", state) for state in ("absent", "fork-off", "fork-on")}
assert len({proposal["digest"] for proposal in [baseline, *proposals.values()]}) == 4
for state, proposal in proposals.items():
    assert proposal["settings"]["zerosub"] == state
    assert any(action["action"] == "updateConfig" and action["changes"]["zerosub"] == state
               for action in proposal["actions"])
assert settings.read_bytes() == original
approval = ("--apply", "--digest", proposals["fork-off"]["digest"], "--yes")
run(*approval, "--zerosub", "fork-on", status=3)
assert "invalid choice" in run("--plan", "--zerosub", "unknown", status=1).stderr
assert settings.read_bytes() == original
print("ok - ZeroSub plan settings bind the digest and reject invalid or changed choices")

run(*approval, "--zerosub", "fork-off")
saved = settings.read_bytes()
assert json.loads(saved) == {**json.loads(original), "zerosub": "fork-off"}
rerun = plan()
assert rerun["settings"]["zerosub"] == "fork-off"
run("--apply", "--digest", rerun["digest"], "--yes")
assert settings.read_bytes() == saved
print("ok - explicit ZeroSub setting is written and preserved on rerun")
PYTEST

printf '# Package and native-host fixtures\n'
fake_bin="$tmp/fake commands"
mkdir -p "$fake_bin"
cat > "$fake_bin/paseo" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >> "$MMK_PASEO_LOG"
case "$*" in
    '--version')
        printf '%s\n' "${MMK_TEST_PASEO_VERSION:-0.18.0}"
        case ${MMK_TEST_PASEO_VERSION_BEHAVIOR:-} in
            fail) exit 1 ;;
            timeout) exec sleep 6 ;;
        esac
        ;;
    'reload')
        case ${MMK_TEST_RELOAD:-} in
            fail)
                cat "$PASEO_HOME/config.json"
                cat "$PASEO_HOME/config.json" >&2
                exit 1
                ;;
            drop-profiles)
                python3 - "$PASEO_HOME/config.json" <<'PYTEST'
import json, sys
from pathlib import Path
path = Path(sys.argv[1])
config = json.loads(path.read_text())
del config["daemon"]["agentProfiles"]
path.write_text(json.dumps(config))
PYTEST
                ;;
        esac
        ;;
    'ls --global --background --json')
        printf '%s\n' "${MMK_TEST_SESSIONS:-[]}"
        ;;
    'status --json')
        if [ "${MMK_DAEMON_STOPPED:-}" = 1 ]; then
            printf '%s\n' '{"localDaemon":"stopped","connectedDaemon":"not_probed"}'
        else
            printf '%s\n' '{"localDaemon":"running","connectedDaemon":"reachable"}'
        fi
        ;;
    'plugin ls --json')
        python3 - <<'PYTEST'
import json, os
from pathlib import Path
home = Path.home()
entries = [{"id": "zerosub"}] if os.environ.get("MMK_TEST_ZEROSUB") == "1" else []
if (home / "paseo-plugin-test").is_file():
    entries.append({"id": "multi-model-kit-usage", "path": "fake durable plugin source"})
fork = home / "paseo-fork-test"
if fork.is_file():
    entries.append({"id": "multi-model-kit-fork", "path": fork.read_text().strip()})
print(json.dumps({"data": {"plugins": entries}}))
PYTEST
        ;;
    'plugin install '*' --id multi-model-kit-fork')
        [ -f "$3/paseo-plugin.json" ] && [ -f "$3/index.server.ts" ] || exit 9
        printf '%s\n' "$3" > "$HOME/paseo-fork-test"
        ;;
    'plugin install '*) touch "$HOME/paseo-plugin-test" ;;
    'plugin remove multi-model-kit-usage') rm "$HOME/paseo-plugin-test" ;;
    'plugin remove multi-model-kit-fork') rm "$HOME/paseo-fork-test" ;;
    'stop '*) ;;
    *) exit 9 ;;
esac
FAKE
cat > "$fake_bin/claude" <<'FAKE'
#!/usr/bin/env python3
import json
import os
from pathlib import Path
import sys

args = sys.argv[1:]
root = Path(os.environ.get("CLAUDE_CONFIG_DIR", str(Path.home() / ".claude"))) / "plugins"
root.mkdir(parents=True, exist_ok=True)
name = "multi-model-kit"
plugin = f"{name}@{name}"
markets = root / "known_marketplaces.json"
inventory = root / "installed_plugins.json"
market_data = json.loads(markets.read_text()) if markets.exists() else {}
installed_data = json.loads(inventory.read_text()) if inventory.exists() else {"plugins": {}}
with open(os.environ["MMK_NATIVE_LOG"], "a") as log:
    log.write("claude " + " ".join(args) + "\n")
if args[:3] == ["plugin", "marketplace", "add"]:
    market_data[name] = {"source": {"source": "directory", "path": args[3]},
                         "installLocation": args[3]}
    markets.write_text(json.dumps(market_data))
elif args[:3] == ["plugin", "marketplace", "remove"]:
    del market_data[name]
    markets.write_text(json.dumps(market_data))
elif args[:2] in (["plugin", "install"], ["plugin", "update"]):
    location = Path(market_data[name]["installLocation"])
    catalog = json.loads((location / ".claude-plugin/marketplace.json").read_text())
    source = (location / catalog["plugins"][0]["source"]).resolve()
    assert (source / ".claude-plugin/plugin.json").is_file()
    installed_data["plugins"][plugin] = [{"scope": "user", "installPath": str(source)}]
    inventory.write_text(json.dumps(installed_data))
elif args[:2] == ["plugin", "uninstall"]:
    del installed_data["plugins"][plugin]
    inventory.write_text(json.dumps(installed_data))
else:
    sys.exit(9)
FAKE
cat > "$fake_bin/codex" <<'FAKE'
#!/usr/bin/env python3
import json
import os
from pathlib import Path
import re
import shutil
import sys

args = sys.argv[1:]
root = Path(os.environ.get("CODEX_HOME", str(Path.home() / ".codex")))
root.mkdir(parents=True, exist_ok=True)
config = root / "config.toml"
settings = config.read_text() if config.exists() else ""
market = '[marketplaces.multi-model-kit]'
plugin = '[plugins."multi-model-kit@multi-model-kit"]'
cache = root / "plugins/cache/multi-model-kit/multi-model-kit"
with open(os.environ["MMK_NATIVE_LOG"], "a") as log:
    log.write("codex " + " ".join(args) + "\n")
if args[:3] == ["plugin", "marketplace", "add"]:
    location = Path(args[3]).resolve()
    assert (location / ".agents/plugins/marketplace.json").is_file()
    settings += f'{market}\nsource_type = "local"\nsource = {json.dumps(str(location))}\n'
elif args[:2] == ["plugin", "add"]:
    location = Path(json.loads(re.search(r"(?m)^source = (.*)$", settings)[1]))
    catalog = json.loads((location / ".agents/plugins/marketplace.json").read_text())
    source = (location / catalog["plugins"][0]["source"]["path"]).resolve()
    manifest = json.loads((source / ".codex-plugin/plugin.json").read_text())
    shutil.copytree(source, cache / manifest["version"], dirs_exist_ok=True)
    if plugin not in settings:
        settings += f"{plugin}\nenabled = true\n"
elif args[:2] == ["plugin", "remove"]:
    settings = settings.replace(f"{plugin}\nenabled = true\n", "")
    shutil.rmtree(cache)
elif args[:3] == ["plugin", "marketplace", "remove"]:
    settings = re.sub(r"(?m)^\[marketplaces\.multi-model-kit\]\nsource_type = .*\nsource = .*\n",
                      "", settings)
else:
    sys.exit(9)
config.write_text(settings)
FAKE
printf '#!/bin/sh\nexit 0\n' > "$fake_bin/agy"
chmod +x "$fake_bin/"*
# Retain the local Node/npm binary directory, with no live provider commands.
node_dir=$(dirname "$(PATH=$original_path command -v node)")
npm_dir=$(dirname "$(PATH=$original_path command -v npm)")
PATH=$fake_bin:$node_dir:$npm_dir:/usr/bin:/bin
export PATH
unset CODEX_THREAD_ID CODEX_SESSION_ID CODEX_PLUGIN_ROOT CLAUDE_PLUGIN_ROOT CLAUDECODE CLAUDE_CODE_ENTRYPOINT PASEO_AGENT_ID PASEO_WORKSPACE_ID T3CODE_THREAD_ID T3_THREAD_ID T3CODE_AGENT_ID T3_AGENT_ID
MMK_PASEO_LOG=$tmp/paseo.log
MMK_NATIVE_LOG=$tmp/native.log
export MMK_PASEO_LOG MMK_NATIVE_LOG
: > "$MMK_PASEO_LOG"
: > "$MMK_NATIVE_LOG"

printf '# Uninstall waits for an explicit session decision\n'
MMK_TEST_SESSIONS='[{"id":"watch-1","status":"running","labels":{"mmk.role":"watcher"}},{"id":"other","labels":{"other.role":"watcher"}},{"id":"old","status":"idle","labels":{"mmk.role":"watcher"}}]'
export MMK_TEST_SESSIONS
python3 - "$fake_repo/install.sh" <<'PY'
import subprocess, sys
result = subprocess.run(["sh", sys.argv[1], "--uninstall"], stdin=subprocess.DEVNULL,
                        capture_output=True, text=True, start_new_session=True, timeout=10)
assert result.returncode == 2, result
assert "watch-1" in result.stderr and "--sessions stop or keep" in result.stderr, result.stderr
assert "other" not in result.stderr and "old" not in result.stderr, result.stderr
PY
grep -Fx 'ls --global --background --json' "$MMK_PASEO_LOG" >/dev/null || fail 'Paseo list omitted scope flags'
[ -L "$HOME/.claude/skills/dispatch" ] || fail 'uninstall changed files while awaiting decision'
sh "$fake_repo/install.sh" --uninstall --plan --json > "$tmp/uninstall.plan"
digest=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["digest"])' < "$tmp/uninstall.plan")
result=0
sh "$fake_repo/install.sh" --uninstall --apply --digest "$digest" --yes > "$tmp/uninstall.out" 2>&1 || result=$?
[ "$result" -eq 2 ] && grep -F 'watch-1' "$tmp/uninstall.out" >/dev/null ||
    fail 'unattended uninstall did not list sessions and exit for a decision'
result=0
sh "$fake_repo/install.sh" --uninstall --apply --digest "$digest" --yes --sessions stop > "$tmp/uninstall.out" 2>&1 || result=$?
[ "$result" -eq 3 ] && grep -F 'Uninstall plan changed' "$tmp/uninstall.out" >/dev/null ||
    fail 'uninstall accepted a session stop added after planning'
[ -L "$HOME/.claude/skills/dispatch" ] || fail 'uninstall changed files with a mismatched digest'
if grep -Fx 'stop watch-1' "$MMK_PASEO_LOG" >/dev/null; then
    fail 'uninstall stopped sessions with a mismatched digest'
fi
pass 'uninstall digest rejects a session stop added after planning'
approved_uninstall "$fake_repo/install.sh" --sessions stop
grep -Fx 'stop watch-1' "$MMK_PASEO_LOG" >/dev/null || fail 'approved stop was not sent'
[ ! -L "$HOME/.claude/skills/dispatch" ] || fail 'owned Claude skill stayed installed'
[ -f "$HOME/.agents/skills/dispatch/SKILL.md" ] || fail 'uninstall removed a foreign skill'
same_file "$tmp/saved.json" "$settings" 'uninstall preserves user routing settings'
unset MMK_TEST_SESSIONS

printf '# Package allowlist and standalone skills\n'
HOME=$tmp/npm\ audit
mkdir -p "$HOME" "$tmp/pack"
export npm_config_cache="$HOME/npm cache" npm_config_userconfig=/dev/null npm_config_offline=true
(cd "$repo" && npm pack --dry-run --json --ignore-scripts) > "$tmp/pack-list.json"
python3 - "$repo" "$tmp/pack-list.json" <<'PY'
import json
from pathlib import Path
import sys
root = Path(sys.argv[1])
manifest = json.loads((root / "package.json").read_text())
meta, = json.load(open(sys.argv[2]))
files = {entry["path"] for entry in meta["files"]}
for unwanted in ("orgs.json", "docs/plans", "docs/sources", ".handoff.md", ".mmk-profiles.json"):
    assert not any(path == unwanted or path.startswith(unwanted + "/") for path in files), unwanted
assert "orgs.example.json" in files
assert "bin/multi-model-kit" in files and "INSTALL-AGENT.md" in files
assert "config/paseo-agent-profiles.json" in files
assert not manifest.get("dependencies")
for host in ("claude", "codex"):
    assert manifest["version"] == json.loads((root / f".{host}-plugin/plugin.json").read_text())["version"]
for skill in ("dispatch", "task-handoff", "prompt-library"):
    assert f"skills/{skill}/SKILL.md" in files
assert len([path for path in files if path.startswith("skills/prompt-library/prompts/")]) == 12
assert "skills/task-handoff/references/handoff-template.md" in files
PY
mkdir -p "$tmp/skill only"
cp -R "$repo/skills/task-handoff" "$tmp/skill only/"
python3 - "$tmp/skill only/task-handoff" <<'PY'
from pathlib import Path
import re, sys
root = Path(sys.argv[1])
for document in root.rglob("*.md"):
    for target in re.findall(r"\]\(([^ )]+)\)", document.read_text()):
        target = target.split("#")[0]
        if target and "://" not in target and not target.startswith("mailto:"):
            ref = (document.parent / target).resolve()
            assert root in ref.parents and ref.exists(), (document, target)
PY
pass 'archive contains three independent skills, 12 prompts and the handoff template'
(cd "$repo" && npm pack --ignore-scripts --pack-destination "$tmp/pack" --json) > "$tmp/pack.json"
archive=$(python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["filename"])' < "$tmp/pack.json")
archive=$tmp/pack/$archive

printf '# Offline npx agent path and durable links\n'
HOME=$tmp/npx\ agent
mkdir -p "$HOME/.claude" "$HOME/.codex" "$HOME/.agents/skills/dispatch"
printf '%s\n' 'User-owned Codex skill' > "$HOME/.agents/skills/dispatch/SKILL.md"
export npm_config_cache="$tmp/npx agent cache"
npx_mmk() {
    npx --offline --yes --package "$archive" -- multi-model-kit "$@"
}
npx_mmk --host claude --plan --json > "$tmp/npx.plan"
[ ! -e "$HOME/.local" ] && [ ! -e "$HOME/.config" ] || fail 'npx plan staged the package or wrote configuration'
digest=$(python3 -c 'import json,sys; p=json.load(sys.stdin); assert p["targets"]==["claude"] and not p["conflicts"], p; print(p["digest"])' < "$tmp/npx.plan")
npx_mmk --host claude --apply --digest "$digest" --yes
npx_mmk --host claude --check --json > "$tmp/npx.check"
python3 - "$tmp/npx.check" <<'PY'
import json, sys
check = json.load(open(sys.argv[1]))
assert check["daemon"]["reachable"] is True, check
assert all(check["skills"]["claude"].values()), check
assert all(item == "installed" for item in check["commands"].values()), check
PY
(MMK_DAEMON_STOPPED=1 npx_mmk --host claude --check --json) > "$tmp/npx.stopped"
python3 -c 'import json,sys; assert json.load(sys.stdin)["daemon"]["reachable"] is False' < "$tmp/npx.stopped"
pass 'check distinguishes a stopped daemon from a successful CLI exit'
(CLAUDECODE=1 npx_mmk --check) > "$tmp/npx.bare-check"
grep -Fx 'claude skill dispatch: installed' "$tmp/npx.bare-check" >/dev/null
CLAUDECODE=1 sh "$repo/install.sh" --check > "$tmp/checkout.bare-check"
same_file "$tmp/npx.bare-check" "$tmp/checkout.bare-check" 'bare check from npm and checkout uses native visibility'
alias=$HOME/claude\ org
mkdir -p "$alias"
ln -s "$HOME/.claude/plugins" "$alias/plugins"
(CLAUDE_CONFIG_DIR="$alias" npx_mmk --host claude --plan --json) > "$tmp/npx.org"
python3 -c 'import json,sys; assert not json.load(sys.stdin)["conflicts"]' < "$tmp/npx.org"
pass 'Claude orgs sharing one real plugins directory have the same receipt owner'
grep -Fx 'User-owned Codex skill' "$HOME/.agents/skills/dispatch/SKILL.md" >/dev/null
if grep -q '^codex ' "$MMK_NATIVE_LOG"; then fail 'Claude install invoked Codex'; fi
printf 'keep\n' > "$HOME/.claude/user-file"
stage=$HOME/.local/share/multi-model-kit/current
mv "$npm_config_cache" "$tmp/cache removed from original path"
"$HOME/.local/bin/model-route" --settings >/dev/null
"$HOME/.local/bin/quota-status" --json >/dev/null || fail 'cached quota-status link broke'
for skill in dispatch task-handoff prompt-library; do
    [ -f "$stage/skills/$skill/SKILL.md" ] || fail "durable $skill missing"
done
[ -f "$stage/skills/task-handoff/references/handoff-template.md" ] || fail 'handoff template missing'
pass 'npx Agent install survives removal of its cache path'
approved_uninstall "$stage/install.sh"
[ ! -L "$HOME/.local/bin/model-route" ] && [ -f "$HOME/.claude/user-file" ] ||
    fail 'native uninstall did not preserve ownership boundaries'
grep -Fx 'claude plugin uninstall multi-model-kit@multi-model-kit' "$MMK_NATIVE_LOG" >/dev/null
pass 'native uninstall removes the registered plugin and keeps user files'

printf '# Old installer to offline npx migration\n'
HOME=$tmp/legacy\ npm
mkdir -p "$HOME/.claude" "$HOME/.gemini" "$tmp/old checkout"
old=$tmp/old\ checkout
git -C "$repo" archive HEAD install.sh bin config rules skills .claude-plugin/plugin.json | tar -xf - -C "$old"
mkdir "$old/.git"
# The kept legacy mode lays files out the way the old global installer did.
sh "$old/install.sh" --host all --global --yes > "$tmp/legacy-npm.old" </dev/null
printf 'Private user instructions\n' >> "$HOME/.claude/CLAUDE.md"
printf 'old command -> %s\n' "$(readlink "$HOME/.local/bin/model-route")"
export npm_config_cache="$tmp/npx legacy cache"
npx_mmk --host claude --plan --json > "$tmp/legacy-npm.plan"
digest=$(python3 - "$tmp/legacy-npm.plan" <<'PYTEST'
import json, sys
data = json.load(open(sys.argv[1]))
assert not data["conflicts"], data
assert data["needsDecision"] and "migrat" in data["needsDecision"].lower(), data
assert any(a["action"] == "migrateFromGlobal" and a["host"] == "claude" and len(a["remove"]) == 4
           for a in data["actions"]), data["actions"]
assert any(a["action"] == "retargetCommands" for a in data["actions"]), data["actions"]
print(data["digest"])
PYTEST
)
printf 'plan -> migrateFromGlobal (Claude), conflicts=[]\n'
npx_mmk --host claude --apply --digest "$digest" --yes > "$tmp/legacy-npm.apply"
printf 'apply -> exit 0\n'
[ "$(cat "$HOME/.claude/CLAUDE.md")" = 'Private user instructions' ] || fail 'npx migration changed user rules'
[ ! -L "$HOME/.claude/skills/dispatch" ] || fail 'legacy Claude link survived npx migration'
[ -L "$HOME/.gemini/skills/dispatch" ] || fail 'Claude migration touched Gemini'
"$HOME/.local/bin/model-route" --settings >/dev/null
npx_mmk --host claude --check --json > "$tmp/legacy-npm.check"
python3 -c 'import json,sys; p=json.load(sys.stdin); assert all(p["skills"]["claude"].values()) and set(p["commands"].values())=={"installed"}, p' < "$tmp/legacy-npm.check"
printf 'check -> Claude skills 3/3, commands 2/2, legacy Claude block removed\n'
npx_mmk --host gemini --plan --json > "$tmp/legacy-gemini.plan"
digest=$(python3 -c 'import json,sys; p=json.load(sys.stdin); assert not p["conflicts"], p; print(p["digest"])' < "$tmp/legacy-gemini.plan")
npx_mmk --host gemini --apply --digest "$digest" --yes > "$tmp/legacy-gemini.apply"
[ "$(readlink "$HOME/.gemini/skills/dispatch")" = "$old/skills/dispatch" ] || fail 'legacy Gemini link changed unexpectedly'
pass 'npx accepts old checkout command and Gemini skill links during apply'
stage=$HOME/.local/share/multi-model-kit/current
for name in model-route quota-status; do
    [ "$(readlink "$HOME/.local/bin/$name")" = "$stage/bin/$name" ] ||
        fail "$name did not move to current"
done
mv "$old" "$tmp/removed old checkout"
"$HOME/.local/bin/model-route" --settings >/dev/null
"$HOME/.local/bin/quota-status" --json >/dev/null
pass 'migrated commands run after the old checkout disappears'

printf '# Writes without a digest require a decision\n'
HOME=$tmp/approval\ only
mkdir -p "$HOME"
for option in --enable-takeover --agy-snapshot --quota-plugin --fork-plugin; do
    result=0
    sh "$repo/install.sh" --host all --global --yes "$option" > "$tmp/bypass.out" 2>&1 || result=$?
    [ "$result" -eq 2 ] || fail "legacy shortcut accepted $option without approval"
done
for action in install uninstall; do
    result=0
    if [ "$action" = install ]; then
        npx_mmk --host all --global --yes > "$tmp/bypass.out" 2>&1 || result=$?
    else
        npx_mmk --uninstall --yes > "$tmp/bypass.out" 2>&1 || result=$?
    fi
    [ "$result" -eq 2 ] || fail "packaged $action accepted --yes without a digest"
done
[ ! -e "$HOME/.local" ] && [ ! -e "$HOME/.config" ] || fail 'unapproved command modified HOME'
pass 'only the exact legacy checkout shortcut writes without digest approval'

printf '# Offline npx interactive path\n'
HOME=$tmp/npx\ tty
mkdir -p "$HOME/.gemini/antigravity-cli"
printf '%s\n' '{"statusLine":{"type":"command","command":"cat"},"keep":"user"}' > "$HOME/.gemini/antigravity-cli/settings.json"
export npm_config_cache="$tmp/npx tty cache"
python3 - "$archive" <<'PY'
import errno, os, pty, select, sys, time

def exercise(detected):
    pid, fd = pty.fork()
    if pid == 0:
        env = {key: value for key, value in os.environ.items()
               if not key.startswith("CODEX_") and key not in ("CLAUDECODE", "PASEO_AGENT_ID")}
        env["MMK_TEST_ZEROSUB"] = "1" if detected else "0"
        env["CODEX_HOME"] = os.path.join(env["HOME"], "custom codex home")
        os.execvpe("npx", ["npx", "--offline", "--yes", "--package", sys.argv[1], "--",
                           "multi-model-kit", "--host", "paseo", "--provider", "gemini"], env)
    answers = [
        (b"Enter subscribed providers", b"claude,gemini\n"),
        (b"Install Multi-Model Kit agent profiles in Paseo? (y/n) [n]", b"\n"),
        (b"Install the bundled Paseo quota plugin?", b"y\n"),
        (b"Change agy settings", b"y\n"),
        (b"Enable automatic cross-provider takeover?", b"n\n"),
        (b"Assignment (", b"fallbacks\n"),
        (b"Workflow (", b"direct\n"),
        (b"Apply this plan?", b"y\n" if detected else b"n\n"),
    ]
    if detected:
        answers[2:2] = [
            (b"Install the bundled Paseo fork plugin? (y/n) [y]", b"\n"),
            (b"When every account is out, fork the chat to the other provider", "关\n".encode()),
        ]
    answers = iter(answers)
    pending = next(answers, None)
    output = b""
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline:
        if not select.select([fd], [], [], 0.25)[0]:
            continue
        try:
            chunk = os.read(fd, 8192)
        except OSError as error:
            if error.errno != errno.EIO:
                raise
            break
        if not chunk:
            break
        output += chunk
        if pending and pending[0] in output:
            os.write(fd, pending[1])
            pending = next(answers, None)
    else:
        os.kill(pid, 9)
        raise AssertionError(output.decode(errors="replace"))
    _, status = os.waitpid(pid, 0)
    assert pending is None and os.WIFEXITED(status) and os.WEXITSTATUS(status) == (0 if detected else 2), output.decode(errors="replace")
    assert b'"missingHosts"' in output
    assert output.count(b"Install Multi-Model Kit agent profiles in Paseo?") == 1
    assert b'"installAgentProfiles"' not in output
    assert output.count(b"When every account is out, fork the chat to the other provider") == int(detected)
    assert output.count(b"Install the bundled Paseo fork plugin?") == int(detected)
    assert (b'"installPaseoForkPlugin"' in output) == detected
    assert b"In Paseo, enabling automatic takeover grants standing consent. T3 still requires consent for each unit." in output

exercise(False)
exercise(True)
print("ok - Paseo wizard asks about ZeroSub only when detected and explains takeover consent")
PY
grep -F 'plugin install ' "$MMK_PASEO_LOG" >/dev/null
stage=$HOME/.local/share/multi-model-kit/current
python3 - "$HOME" <<'PY'
from pathlib import Path
import json, subprocess, sys
home = Path(sys.argv[1])
config = json.loads((home / ".config/multi-model-kit/config.json").read_text())
assert config["enabled"] == ["claude", "gemini"]
assert config["workflow"] == {} and config["terminalDispatch"] == "none"
assert "takeover" not in config
assert config["zerosub"] == "fork-off"
assert config["roles"]["backend"]["provider"] in {"claude", "gemini"}
agy = json.loads((home / ".gemini/antigravity-cli/settings.json").read_text())
assert agy["keep"] == "user" and "capture-quota.cjs" in agy["statusLine"]["command"]
assert subprocess.check_output(agy["statusLine"]["command"], input=b'{"sentinel":true}', shell=True) == b'{"sentinel":true}'
PY
for skill in dispatch prompt-library task-handoff; do
    [ -L "$HOME/.gemini/skills/$skill" ] || fail "interactive install did not link $skill"
done
mv "$npm_config_cache" "$tmp/interactive cache removed from original path"
"$HOME/.local/bin/model-route" --settings >/dev/null
for skill in dispatch prompt-library task-handoff; do
    [ -f "$HOME/.gemini/skills/$skill/SKILL.md" ] || fail "cache removal broke $skill"
done
approved_uninstall "$stage/install.sh"
grep -F '"command": "cat"' "$HOME/.gemini/antigravity-cli/settings.json" >/dev/null
grep -Fx 'plugin remove multi-model-kit-usage' "$MMK_PASEO_LOG" >/dev/null
grep -Fx 'plugin remove multi-model-kit-fork' "$MMK_PASEO_LOG" >/dev/null
pass 'npx wizard preserves agy status and keeps links outside the cache'

printf '# Paseo fork plugin plan, apply, check and uninstall\n'
HOME=$tmp/fork\ plugin
mkdir -p "$HOME"
python3 - "$repo/install.sh" <<'PYTEST'
import json, subprocess, sys
from pathlib import Path

def run(*args, status=0):
    result = subprocess.run(["sh", sys.argv[1], *args], capture_output=True, text=True, stdin=subprocess.DEVNULL)
    assert result.returncode == status, (args, result.stdout, result.stderr)
    return result.stdout

def plan(*args):
    return json.loads(run(*args, "--plan", "--json"))

def apply(approval, *args, status=0):
    run(*args, "--apply", "--digest", approval["digest"], "--yes", status=status)

host = ("--host", "paseo", "--provider", "gemini")
fork = (*host, "--fork-plugin")
base, proposed, explicit = plan(*host), plan(*fork), plan(*fork, "--zerosub", "fork-on")
assert not proposed["conflicts"], proposed
assert len({p["digest"] for p in (base, proposed, explicit)}) == 3
assert any(a["action"] == "installPaseoForkPlugin" for a in proposed["actions"])
assert "--zerosub fork-on" in proposed["zeroSubRecommendation"]
assert proposed["settings"]["zerosub"] is None and "zeroSubRecommendation" not in explicit
assert plan("--host", "claude", "--fork-plugin")["conflicts"]
assert not plan("--host", "all", "--fork-plugin")["conflicts"]
assert json.loads(run(*host, "--check", "--json"))["paseoForkPlugin"] == "missing"
assert not (Path.home() / "paseo-fork-test").exists()
apply(proposed, *host, status=3)
apply(proposed, *fork)
assert "paseo fork plugin: installed" in run(*host, "--check").splitlines()
assert json.loads(run(*host, "--check", "--json"))["paseoForkPlugin"] == "installed"
assert json.loads(run(*fork, "--plan", "--json"))["settings"]["zerosub"] is None
remove = ("--uninstall", *host, "--sessions", "keep")
removal = plan(*remove)
assert any(a["action"] == "removeOwnedPaseoForkPlugin" for a in removal["actions"])
apply(removal, *remove)
assert "paseo fork plugin: missing" in run(*host, "--check").splitlines()

# A separately registered plugin at the same ID must not be adopted or removed.
marker = Path.home() / "paseo-fork-test"
marker.write_text("foreign plugin path\n")
apply(plan(*fork), *fork)
removal = plan(*remove)
assert not any(a["action"] == "removeOwnedPaseoForkPlugin" for a in removal["actions"])
apply(removal, *remove)
assert marker.read_text() == "foreign plugin path\n"
print("ok - fork plugin is bound to the plan digest, checked and uninstalled with ownership")
PYTEST

printf '# Native Codex upgrade reads the new immutable version\n'
HOME=$tmp/npx\ upgrade
mkdir -p "$HOME/.codex" "$tmp/upgrade"
export npm_config_cache="$tmp/npx upgrade cache"
export PASEO_AGENT_ID=install-fixture CODEX_PLUGIN_ROOT=$tmp/codex-fixture
npx_mmk --enable-takeover --plan --json > "$tmp/codex.plan"
digest=$(python3 -c 'import json,sys; p=json.load(sys.stdin); assert p["host"]=="paseo" and p["targets"]==["codex"] and p["takeover"]["setting"]=="on", p; print(p["digest"])' < "$tmp/codex.plan")
npx_mmk --enable-takeover --apply --digest "$digest" --yes
grep -F '"takeover": "on"' "$HOME/.config/multi-model-kit/config.json" >/dev/null
cur=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$repo/package.json")
next=$(python3 -c 'import sys; a=sys.argv[1].split("."); a[-1]=str(int(a[-1])+1); print(".".join(a))' "$cur")
stage=$HOME/.local/share/multi-model-kit/current
[ "$(readlink "$stage")" = "$cur" ] || fail "first Codex install did not stage version $cur"
tar -xf "$archive" -C "$tmp/upgrade"
python3 - "$tmp/upgrade/package" "$next" <<'PY'
import json, sys
from pathlib import Path
root = Path(sys.argv[1])
for target in ("package.json", ".claude-plugin/plugin.json", ".codex-plugin/plugin.json"):
    path = root / target
    data = json.loads(path.read_text())
    data["version"] = sys.argv[2]
    path.write_text(json.dumps(data) + "\n")
PY
(cd "$tmp/upgrade/package" && npm pack --ignore-scripts --pack-destination "$tmp/upgrade" --json) > "$tmp/upgrade.pack"
archive=$tmp/upgrade/$(python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["filename"])' < "$tmp/upgrade.pack")
MMK_TEST_SESSIONS='{"data":[{"id":"upgrade-watcher","status":"running","labels":{"mmk.role":"watcher"}}]}'
export MMK_TEST_SESSIONS
npx_mmk --plan --json > "$tmp/upgrade.plan"
digest=$(python3 -c 'import json,sys; p=json.load(sys.stdin); assert p["takeover"]["setting"]=="on"; assert any(a["action"]=="reviewActivePaseoSessions" for a in p["actions"]); print(p["digest"])' < "$tmp/upgrade.plan")
result=0
npx_mmk --apply --digest "$digest" --yes > "$tmp/upgrade.out" 2>&1 || result=$?
[ "$result" -eq 2 ] && [ "$(readlink "$stage")" = "$cur" ] || fail 'upgrade did not stop before switching versions'
grep -F 'upgrade-watcher' "$tmp/upgrade.out" >/dev/null
result=0
npx_mmk --apply --digest "$digest" --yes --sessions stop > "$tmp/upgrade.out" 2>&1 || result=$?
[ "$result" -eq 3 ] && grep -F 'Install plan has changed' "$tmp/upgrade.out" >/dev/null ||
    fail 'upgrade accepted a session stop added after planning'
[ "$(readlink "$stage")" = "$cur" ] || fail 'upgrade switched versions with a mismatched digest'
if grep -Fx 'stop upgrade-watcher' "$MMK_PASEO_LOG" >/dev/null; then
    fail 'upgrade stopped sessions with a mismatched digest'
fi
pass 'upgrade digest rejects a session stop added after planning'
npx_mmk --plan --json --sessions keep > "$tmp/upgrade.plan"
digest=$(python3 -c 'import json,sys; p=json.load(sys.stdin); assert p["sessions"]=="keep"; print(p["digest"])' < "$tmp/upgrade.plan")
npx_mmk --apply --digest "$digest" --yes --sessions keep
[ "$(readlink "$stage")" = "$next" ] || fail 'approved upgrade did not switch current'
[ -f "$HOME/.codex/plugins/cache/multi-model-kit/multi-model-kit/$next/skills/dispatch/SKILL.md" ] ||
    fail 'native Codex marketplace installed the old version'
[ "$(grep -c '^codex plugin marketplace add ' "$MMK_NATIVE_LOG")" -eq 1 ] ||
    fail 'upgrade re-registered the local marketplace'
grep -F '"takeover": "on"' "$HOME/.config/multi-model-kit/config.json" >/dev/null
pass 'upgrade asks about active sessions, then switches the Codex plugin and preserves takeover'
unset MMK_TEST_SESSIONS PASEO_AGENT_ID CODEX_PLUGIN_ROOT

python3 - "$HOME/.codex/config.toml" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
path.write_text(path.read_text().replace("enabled = true", "enabled = false"))
PY
cp "$HOME/.codex/config.toml" "$tmp/codex-edited.toml"
approved_uninstall "$stage/install.sh" --host codex
same_file "$tmp/codex-edited.toml" "$HOME/.codex/config.toml" 'uninstall leaves a user-modified plugin registration in place'

printf '# Legacy checkout to native installation\n'
HOME=$tmp/legacy\ checkout
mkdir -p "$HOME/.claude"
sh "$repo/install.sh" --host all --global --yes > "$tmp/old-checkout.out"
[ "$(readlink "$HOME/.local/bin/model-route")" = "$repo/bin/model-route" ] || fail 'legacy checkout did not own the command'
printf 'Personal instructions\n' >> "$HOME/.claude/CLAUDE.md"
sh "$repo/install.sh" --host claude --plan --json > "$tmp/legacy-checkout.plan"
digest=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["digest"])' < "$tmp/legacy-checkout.plan")
sh "$repo/install.sh" --host claude --apply --digest "$digest" --yes > "$tmp/new-checkout.out"
python3 - "$tmp/legacy-checkout.plan" <<'PYTEST'
import json, sys
plan = json.load(open(sys.argv[1]))
assert any(action["action"] == "migrateFromGlobal" for action in plan["actions"]), plan["actions"]
assert plan["needsDecision"] and "migrat" in plan["needsDecision"].lower()
PYTEST
[ "$(cat "$HOME/.claude/CLAUDE.md")" = 'Personal instructions' ] || fail 'old rule block still loads alongside native rules'
[ ! -L "$HOME/.claude/skills/dispatch" ] || fail 'old Claude skill still loads alongside the native plugin'
"$HOME/.local/bin/model-route" --settings >/dev/null
[ -f "$HOME/.claude/plugins/installed_plugins.json" ] || fail 'native Claude registration is missing'
pass 'legacy checkout switches to a single native Claude install'


printf '# TTY gating and interactive uninstall preview\n'
HOME=$tmp/tty\ checks
mkdir -p "$HOME/.claude"
install > "$tmp/tty.install"
python3 - "$fake_repo/install.sh" <<'PYTEST'
import errno
import os
import pty
import select
import signal
import sys
import time

script = sys.argv[1]
base_env = {key: value for key, value in os.environ.items()
            if not key.startswith("CODEX_") and key not in ("CLAUDECODE", "PASEO_AGENT_ID")}

def exercise(args, agent_var=None, redirect_stdin=False, decline=False):
    pid, fd = pty.fork()
    if pid == 0:
        env = base_env.copy()
        if agent_var:
            env[agent_var] = "fixture"
        if redirect_stdin:
            os.dup2(os.open(os.devnull, os.O_RDONLY), 0)
        os.execvpe("sh", ["sh", script, *args], env)
    output = b""
    answered = False
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        if not select.select([fd], [], [], 0.1)[0]:
            continue
        try:
            data = os.read(fd, 8192)
        except OSError as error:
            if error.errno != errno.EIO:
                raise
            break
        if not data:
            break
        output += data
        prompt = b"Uninstall the items listed above?"
        if decline and not answered and prompt in output:
            before = output.split(prompt, 1)[0]
            assert b"removeGlobalLinksAndRuleBlock" in before and b"/skills/dispatch" in before, before
            os.write(fd, b"n\n")
            answered = True
    else:
        os.kill(pid, signal.SIGKILL)
        os.waitpid(pid, 0)
        raise AssertionError(f"Installer waited for input: {output!r}")
    os.close(fd)
    _, status = os.waitpid(pid, 0)
    assert os.WIFEXITED(status) and os.WEXITSTATUS(status) == 2, output
    assert answered if decline else b"1/5 Host" not in output, output

for marker in ("CLAUDECODE", "CODEX_THREAD_ID", "CODEX_SESSION_ID", "CODEX_PLUGIN_ROOT", "PASEO_AGENT_ID"):
    exercise(["--host", "claude", "--global"], agent_var=marker)
exercise(["--host", "claude", "--global"], redirect_stdin=True)
exercise(["--uninstall", "--host", "claude"], decline=True)
assert os.path.islink(os.path.expanduser("~/.claude/skills/dispatch"))
PYTEST
pass 'agent environments and redirected stdin skip prompts, and interactive uninstall previews before confirmation'

sh "$fake_repo/install.sh" --uninstall --plan --json > "$tmp/stale-uninstall.plan"
digest=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["digest"])' < "$tmp/stale-uninstall.plan")
printf 'New personal instruction\n' >> "$HOME/.claude/CLAUDE.md"
result=0
sh "$fake_repo/install.sh" --uninstall --apply --digest "$digest" --yes > "$tmp/stale-uninstall.out" 2>&1 || result=$?
[ "$result" -eq 3 ] && [ -L "$HOME/.claude/skills/dispatch" ] || fail 'stale uninstall plan modified HOME'
pass 'uninstall rejects a changed target before removing files'

printf '# Dangling command link recovery\n'
HOME=$tmp/dangling\ commands
mkdir -p "$HOME/.local/bin" "$HOME/missing target"
ln -s "$HOME/missing target/model-route" "$HOME/.local/bin/model-route"
install --host terminal --plan --json > "$tmp/dangling-command.plan"
python3 - "$tmp/dangling-command.plan" "$HOME/.local/bin/model-route" <<'PYTEST'
import json, sys
conflicts = json.load(open(sys.argv[1]))["conflicts"]
assert any(sys.argv[2] in item and "remove" in item.lower() for item in conflicts), conflicts
PYTEST
pass 'dangling command conflict identifies the symlink to remove'

printf '# Optional Paseo agent profiles\n'
python3 - "$fake_repo" "$tmp" <<'PYTEST'
import json
import os
from pathlib import Path
import stat
import subprocess
import sys

repo, tmp = map(Path, sys.argv[1:])
home = tmp / "profiles installer home"
paseo = tmp / "custom paseo home"
config = paseo / "config.json"
log = tmp / "profiles paseo commands"
paseo.mkdir()
env = dict(os.environ, HOME=str(home), PASEO_HOME=str(paseo), MMK_PASEO_LOG=str(log))
for key in ("MMK_TEST_SESSIONS", "XDG_CONFIG_HOME", "CODEX_HOME", "CLAUDE_CONFIG_DIR"):
    env.pop(key, None)
secret = "fake-bcrypt-never-print"
personal = [{"id": "mine", "name": "My profile", "provider": "codex"},
            {"id": "custom", "name": "Custom profile", "provider": "claude"}]
initial = {"version": 1, "daemon": {"auth": {"password": secret}, "agentProfiles": personal}}
config.write_text(json.dumps(initial))
config.chmod(0o640)
original = config.read_bytes()
install = ("--host", "paseo", "--provider", "gemini", "--global", "--agent-profiles")
check = ("--check", "--host", "paseo", "--provider", "gemini")
uninstall = ("--uninstall", "--host", "paseo", "--provider", "gemini", "--sessions", "keep")

def invoke(*args, status=0, **extra_env):
    result = subprocess.run(["sh", str(repo / "install.sh"), *args], env={**env, **extra_env},
                            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=25)
    assert secret not in result.stdout and secret not in result.stderr, "Paseo config leaked into command output"
    assert result.returncode == status, (args, result.returncode, result.stdout, result.stderr)
    return result

def plan(args, **extra_env):
    return json.loads(invoke(*args, "--plan", "--json", **extra_env).stdout)

def apply(args, approval, **options):
    return invoke(*args, "--apply", "--digest", approval["digest"], "--yes", **options)

def installed_profiles():
    return json.loads(config.read_text())["daemon"]["agentProfiles"]

assert "paseo agent profiles: missing" in invoke(*check).stdout
approval = plan(install)
templates = json.loads((repo / "config/paseo-agent-profiles.json").read_text())
action, = [action for action in approval["actions"] if action["action"] == "installAgentProfiles"]
assert action == {"action": "installAgentProfiles", "path": str(config),
                  "profiles": [item["name"] for item in templates], "backup": True, "reload": "paseo reload"}
assert not approval["conflicts"] and approval["digest"] != plan(install[:-1])["digest"]
assert config.read_bytes() == original and not list(paseo.glob("config.json.mmk-backup-*"))
assert "reload" not in log.read_text().splitlines()
print("ok - Paseo profiles plan lists names, backup and reload without writing")

config.write_bytes(original + b"\n")
apply(install, approval, status=3)
config.write_bytes(original)
assert not list(paseo.glob("config.json.mmk-backup-*"))
old = plan(install, MMK_TEST_PASEO_VERSION="0.17.6")
assert any("0.18.0" in conflict for conflict in old["conflicts"]), old["conflicts"]
apply(install, old, status=3, MMK_TEST_PASEO_VERSION="0.17.6")
for options in ({"MMK_TEST_PASEO_VERSION": "unknown"},
                {"MMK_TEST_PASEO_VERSION_BEHAVIOR": "fail"},
                {"MMK_TEST_PASEO_VERSION_BEHAVIOR": "timeout"}):
    rejected = plan(install, **options)
    assert "Cannot determine Paseo version." in rejected["conflicts"], rejected["conflicts"]
wrong = ("--host", "terminal", "--agent-profiles")
rejected = plan(wrong)
assert any("--host paseo" in conflict for conflict in rejected["conflicts"])
apply(wrong, rejected, status=3)
assert config.read_bytes() == original
print("ok - Paseo profiles refuse stale plans, incompatible versions and other hosts")

initial["daemon"]["agentProfiles"] = [personal[0], {"id": "mmk-old", "name": "Stale"}, personal[1]]
config.write_text(json.dumps(initial))
before = config.read_bytes()
assert "paseo agent profiles: outdated" in invoke(*check).stdout
routing = home / ".config/multi-model-kit/config.json"
routing.parent.mkdir(parents=True)
routing.write_text(json.dumps({"models": {"codex": {"small": "custom-small"}},
                               "roles": {"search": {"effort": "high"}}}))
result = apply(install, plan(install))
stored = json.loads(config.read_text())
assert stored["version"] == 1 and stored["daemon"]["auth"]["password"] == secret
profiles = installed_profiles()
assert profiles[:2] == personal and len(profiles) == len(templates) + 2
assert [{key: profile[key] for key in template} for profile, template in zip(profiles[2:], templates)] == templates
by_id = {item["id"]: item for item in profiles[2:]}
quick = by_id["mmk-quick-tasks"]
assert (quick["model"], quick["thinkingOptionId"], quick["modeId"]) == ("custom-small", "high", "auto-review")
assert by_id["mmk-writing"]["provider"] == "antigravity" and by_id["mmk-writing"]["modeId"] == "auto"
lead = by_id["mmk-lead-gemini"]
assert (lead["model"], lead["thinkingOptionId"], lead["modeId"]) == (by_id["mmk-writing"]["model"], "high", "auto")
backup, = paseo.glob("config.json.mmk-backup-*")
assert str(backup) in result.stderr.splitlines()
assert backup.read_bytes() == before and stat.S_IMODE(backup.stat().st_mode) == 0o600
assert stat.S_IMODE(config.stat().st_mode) == 0o640
assert log.read_text().splitlines().count("reload") == 1
assert "paseo agent profiles: installed" in invoke(*check).stdout
assert json.loads(invoke(*check, "--json").stdout)["paseoAgentProfiles"] == "installed"
print("ok - Paseo apply replaces managed profiles using current routes and preserves user profiles and file modes")

single = ("--host", "all", "--global", "--agent-profiles", "--providers", "codex")
older = [paseo / f"config.json.mmk-backup-{timestamp}" for timestamp in (1, 2, 10)]
unrelated = paseo / "config.json.mmk-backup-manual"
for path in [*older, unrelated]:
    path.write_bytes(original)

def managed_backups():
    return {path for path in paseo.glob("config.json.mmk-backup-*") if path.name.rsplit("-", 1)[-1].isdigit()}

result = apply(single, plan(single))
backups = managed_backups()
assert len(backups) == 3 and {backup, older[-1]} <= backups
second_backup, = backups - {backup, older[-1]}
assert str(second_backup) in result.stderr.splitlines()
managed = installed_profiles()[2:]
assert all(item["provider"] == "codex" for item in managed)
reviews = [item for item in managed if item["id"].startswith("mmk-review-")]
assert len(reviews) == 1 and "same-provider" in reviews[0]["notes"] and "same-model" in reviews[0]["notes"]
unknown_version = {"MMK_TEST_PASEO_VERSION": "unknown"}
uninstall_plan = plan(uninstall, **unknown_version)
assert not uninstall_plan["conflicts"], uninstall_plan["conflicts"]
assert any(action["action"] == "removeAgentProfiles" for action in uninstall_plan["actions"])
result = apply(uninstall, uninstall_plan, **unknown_version)
backups = managed_backups()
assert len(backups) == 3 and {backup, second_backup} <= backups and not any(path.exists() for path in older)
uninstall_backup, = backups - {backup, second_backup}
assert str(uninstall_backup) in result.stderr.splitlines() and unrelated.read_bytes() == original
assert installed_profiles() == personal
assert json.loads(config.read_text())["daemon"]["auth"]["password"] == secret
assert "paseo agent profiles: missing" in invoke(*check).stdout
print("ok - Paseo profiles support one provider and uninstall removes only managed profiles")
print("ok - Paseo apply and uninstall print backup paths and keep the latest three managed backups")

failure_install = (*install, "--providers", "gemini,codex", "--enable-takeover", "--zerosub", "fork-on", "--quota-plugin")
plugin_marker = home / "paseo-plugin-test"
reload_failed = "paseo reload failed; profiles are written. Start Paseo and run `paseo reload`."
for behavior, message in (("fail", reload_failed), ("drop-profiles", "did not retain")):
    result = apply(failure_install, plan(failure_install), status=1, MMK_TEST_RELOAD=behavior)
    assert secret not in result.stdout + result.stderr
    assert message in result.stderr and "config.json.mmk-backup-" in result.stderr
    assert any(str(path) in result.stderr for path in paseo.glob("config.json.mmk-backup-*"))
    saved = json.loads(routing.read_text())
    assert (saved["enabled"], saved["takeover"], saved["zerosub"]) == (["gemini", "codex"], "on", "fork-on")
    assert plugin_marker.exists()
    if behavior == "fail":
        assert len(installed_profiles()) > len(personal)
        removed = apply(uninstall, plan(uninstall), status=1, MMK_TEST_RELOAD="fail")
        assert reload_failed in removed.stderr and not plugin_marker.exists()
        assert installed_profiles() == personal
receipt = routing.with_name("install-receipt.json")
assert not receipt.exists() or secret not in receipt.read_text()
print("ok - Paseo reload failures and dropped profiles report the backup with no config disclosure")

config.write_bytes(original)
unattended = (*install, "--paseo-agy-mode", "full-access")
approval = plan(unattended)
assert approval["settings"]["paseoAgyMode"] == "full-access" and not approval["conflicts"]
apply(install, approval, status=3)
apply(unattended, approval)
assert installed_profiles()[:2] == personal
managed = installed_profiles()[2:]
assert {item["modeId"] for item in managed if item["provider"] == "antigravity"} == {"full-access"}
assert {item["modeId"] for item in managed if item["provider"] == "codex"} == {"auto-review"}
assert json.loads(routing.read_text())["paseoAgyMode"] == "full-access"
assert "paseo agent profiles: installed" in invoke(*check).stdout
print("ok - explicit agy Full Access is bound to approval and only changes managed agy profiles")
PYTEST
printf 'All install tests passed.\n'
