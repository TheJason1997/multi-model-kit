#!/bin/sh
# Test the CLI against isolated config directories, including paths with spaces.
set -eu

repo=$(CDPATH= cd -P "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
HOME="$tmp/fake home"
export HOME
XDG_CONFIG_HOME="$tmp/xdg config"
export XDG_CONFIG_HOME
config="$XDG_CONFIG_HOME/multi-model-kit/config.json"
mkdir -p "$(dirname "$config")" "$HOME/.config/multi-model-kit"
route="$repo/bin/model-route"

check() {
    label=$1
    condition=$2
    shift 2
    "$route" "$@" > "$tmp/out"
    python3 -I - "$tmp/out" "$label" "$condition" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as stream:
    result = json.load(stream)
assert eval(sys.argv[3], {"r": result}), (sys.argv[2], result)
PY
    printf 'ok - %s\n' "$label"
}

reject() {
    field=$1
    shift
    if "$route" "$@" > "$tmp/out" 2> "$tmp/err" ||
        [ -s "$tmp/out" ] || ! grep -F -e "$field" "$tmp/err" > /dev/null; then
        cat "$tmp/out" "$tmp/err" >&2
        printf 'FAIL: expected an error for %s\n' "$field" >&2
        exit 1
    fi
    printf 'ok - rejected %s\n' "$field"
}

configure() { printf '%s\n' "$1" > "$config"; }

check 'missing config defaults to all three providers' \
    'r["primary"]["provider"] == "claude" and [x["provider"] for x in r["alternatives"]] == ["codex", "gemini"]' lead
while read -r role provider tier effort model; do
    check "default role $role" \
        "r['primary'] == dict(provider='$provider', model='$model', tier='$tier', effort='$effort', paseoMode={'claude': 'auto', 'codex': 'auto-review', 'gemini': None}['$provider'])" "$role"
done <<'ROLES'
fetch codex small low gpt-6.1-terra
search codex small low gpt-6.1-terra
locate claude small low claude-sonnet-5-5
triage codex small low gpt-6.1-terra
format codex small low gpt-6.1-terra
receipt codex small low gpt-6.1-terra
test codex small low gpt-6.1-terra
translate gemini small low gemini-4-hydrogen
mechanical claude small medium claude-sonnet-5-5
visual codex small low gpt-6.1-terra
watcher claude small low claude-sonnet-5-5
research codex medium medium gpt-6.2-sol
write gemini medium medium gemini-4-neon
write-long gemini medium medium gemini-4-carbon
implement claude medium medium claude-opus-5-5
backend codex medium medium gpt-6.2-sol
design claude medium medium claude-opus-5-5
debug codex medium medium gpt-6.2-sol
review codex medium medium gpt-6.2-sol
lead claude large high claude-fable-5-2
ROLES

while read -r role first second; do
    check "fallback order for $role" \
        "[x['provider'] for x in r['alternatives']] == '$first $second'.split()" "$role"
done <<'FALLBACKS'
fetch gemini claude
search gemini claude
triage claude gemini
test claude gemini
locate codex
mechanical codex
format claude gemini
receipt claude gemini
visual claude
watcher codex
translate claude
FALLBACKS
check 'all preview candidates include the recommended Paseo mode' \
    'all(x["paseoMode"] == {"claude": "auto", "codex": "auto-review", "gemini": None}[x["provider"]] for route in r.values() for x in [route["primary"], *route["alternatives"]])' --preview
check 'Gemini candidates explain the Paseo tool limitation' \
    '"agy sessions cannot call Paseo tools." in r["notes"]' fetch
check 'watcher excludes Claude and selects Codex' \
    'r["primary"] == dict(provider="codex", model="gpt-6.1-terra", tier="small", effort="low", paseoMode="auto-review") and r["alternatives"] == []' watcher --author claude
check 'watcher explains when both providers are excluded' \
    'r["primary"] is None and r["alternatives"] == [] and any("excluded by --author" in note for note in r["notes"])' watcher --author claude --author codex
configure '{"enabled":["claude","codex","gemini"],"fallback":["gemini","codex"]}'
check 'watcher skips Gemini in the global fallback' \
    'r["primary"]["provider"] == "claude" and [x["provider"] for x in r["alternatives"]] == ["codex"]' watcher
configure '{"enabled":["gemini"],"roles":{"watcher":{"provider":"gemini","fallback":["gemini","codex"]}}}'
check 'watcher rejects Gemini as the only enabled candidate' \
    'r["primary"] is None and r["alternatives"] == [] and any("No enabled provider" in note for note in r["notes"])' watcher
configure '{}'
reject '--author-model' watcher --author claude --author-model claude-sonnet-5-5
check 'subtask effort cap is high' 'r["effortCap"] == "high"' backend
check 'lead effort cap is high' 'r["effortCap"] == "high"' lead
check 'Carbon override only applies to non-small tiers' \
    'r["primary"]["model"] == "gemini-4-hydrogen"' write-long --tier small
configure '{"enabled":["claude","gemini"]}'
check 'search falls back to Hydrogen' 'r["primary"]["model"] == "gemini-4-hydrogen"' search
check 'triage falls back to Sonnet' 'r["primary"]["model"] == "claude-sonnet-5-5"' triage
check 'format falls back to Sonnet' 'r["primary"]["model"] == "claude-sonnet-5-5"' format
configure '{"enabled":["claude","codex"]}'
check 'write-long falls back and explains why Carbon was skipped' \
    'r["primary"]["model"] == "claude-opus-5-5" and any("gemini-4-carbon" in n and "fallback" in n for n in r["notes"])' write-long
configure '{"roles":{"write-long":{"provider":"codex"}}}'
check 'changing the preferred provider keeps Carbon on Gemini' \
    'r["primary"]["model"] == "gpt-6.2-sol" and all(x["model"] != "gemini-4-carbon" for x in r["alternatives"])' write-long
configure '{"roleModels":{"write-long":{"gemini":"custom-carbon"}}}'
check 'user role-model override wins' 'r["primary"]["model"] == "custom-carbon"' write-long
configure '{}'

check 'default workflow and settings' \
    'r == {"workflow": {"brainstorm": "ce-brainstorm", "plan": "ce-plan", "doc-review": "ce-doc-review", "work": "ce-work"}, "autoload": True, "terminalDispatch": "ce", "takeover": "off", "paseoAgyMode": "auto", "zerosub": None}' --settings
configure '{"workflow": {}}'
check 'empty workflow disables all slots' 'r["workflow"] == {}' --settings
configure '{"workflow":{"brainstorm":"","plan":"my-plan"},"autoload":false,"terminalDispatch":"none"}'
check 'empty slot skips only that slot and omitted slots inherit' \
    'r == {"workflow": {"brainstorm": "", "plan": "my-plan", "doc-review": "ce-doc-review", "work": "ce-work"}, "autoload": False, "terminalDispatch": "none", "takeover": "off", "paseoAgyMode": "auto", "zerosub": None}' --settings
configure '{"paseoAgyMode":"full-access"}'
check 'explicit Full Access applies to agy launches' 'r["paseoAgyMode"] == "full-access"' --settings
check 'agy Full Access does not make agy eligible for watcher' \
    'all(x["provider"] != "gemini" for x in [r["primary"], *r["alternatives"]] if x)' watcher --author claude
for state in absent fork-off fork-on; do
    configure "{\"takeover\":\"on\",\"zerosub\":\"$state\"}"
    check "settings expose takeover and ZeroSub $state" "r['takeover'] == 'on' and r['zerosub'] == '$state'" --settings
done
for value in '"unknown"' true null '[]' '{}'; do
    configure "{\"zerosub\":$value}"
    check "settings report invalid ZeroSub $value as null" 'r["zerosub"] is None' --settings
done
check 'invalid saved ZeroSub state leaves role routing available' 'r["primary"]["provider"] == "claude"' lead

configure '{"enabled":["claude","codex","gemini"]}'
check 'all three enabled and author excluded from review' \
    'r["reviewMode"] == "cross-provider" and r["primary"]["provider"] == "claude" and [x["provider"] for x in r["alternatives"]] == ["gemini"]' review --author codex
check 'two authors leave Gemini as the only independent reviewer' \
    'r["reviewMode"] == "cross-provider" and r["primary"]["provider"] == "gemini" and not r["alternatives"]' review --author codex --author claude
configure '{"enabled":["gemini"]}'
check 'only enabled provider can review independently of both authors' \
    'r["reviewMode"] == "cross-provider" and r["primary"]["provider"] == "gemini"' review --author codex --author claude
configure '{"enabled":["claude","codex"]}'
reject '--author-model' review --author claude --author codex --author-model claude-opus-5-5
check 'author models pair with authors in argument order' \
    'r["reviewMode"] == "same-provider" and r["primary"]["model"] == "gpt-6.2-astra" and not r["alternatives"]' \
    review --author claude --author codex --author-model claude-opus-5-5 --author-model gpt-6.2-sol
check 'same-model second read when both eligible models contributed' \
    'r["reviewMode"] == "same-model" and r["primary"]["model"] == "gpt-6.2-sol"' \
    review --author claude --author codex --author codex \
    --author-model claude-opus-5-5 --author-model gpt-6.2-sol --author-model gpt-6.2-astra
check 'Claude and Codex only, disabled preference falls back' \
    'r["primary"]["provider"] == "claude" and [x["provider"] for x in r["alternatives"]] == ["codex"] and r["notes"]' write
configure '{"enabled":["claude"]}'
check 'Claude only' 'r["primary"]["provider"] == "claude" and r["alternatives"] == []' debug
reject '--author-model' review
reject '--author-model' review --author claude
reject '--author-model' review --author codex
check 'same-provider review switches to the other eligible model' \
    'r["reviewMode"] == "same-provider" and r["primary"] == dict(provider="claude",model="claude-fable-5-2",tier="large",effort="medium",paseoMode="auto")' review --author-model claude-opus-5-5
configure '{"enabled":["claude"],"roles":{"review":{"tier":"small"}}}'
check 'same-provider review uses the non-small tier even when configured small' \
    'r["reviewMode"] == "same-provider" and r["primary"]["tier"] == "medium" and r["notes"]' review --author-model claude-fable-5-2
configure '{"enabled":["codex"]}'
check 'Codex only and mechanical falls back to Terra' \
    'r["primary"]["model"] == "gpt-6.1-terra" and r["alternatives"] == []' mechanical
configure '{"enabled":["gemini"],"roles":{"lead":{"effort":"low"}}}'
check 'Gemini only and large tier maps to Neon high' \
    'r["primary"] == dict(provider="gemini",model="gemini-4-neon",tier="medium",effort="high",paseoMode=None) and r["alternatives"] == [] and r["notes"]' lead
check 'same-model review when the non-small tiers use one model' \
    'r["reviewMode"] == "same-model" and r["primary"]["model"] == "gemini-4-neon" and r["primary"]["tier"] == "medium"' review --author gemini --author-model gemini-4-neon

configure '{"roles":{"research":{"effort":"low"}},"models":{"codex":{"medium":"custom-sol"}},"fallback":["gemini","codex","gemini","claude"]}'
check 'field overrides, custom model and ordered fallback without duplicates' \
    'r["primary"] == dict(provider="codex",model="custom-sol",tier="medium",effort="low",paseoMode="auto-review") and [x["provider"] for x in r["alternatives"]] == ["gemini","claude"]' research
configure '{"models":{"claude":{"small":"custom-small"}},"fallback":[]}'
check 'explicit model overrides the role preference and empty fallback stays empty' \
    'r["primary"]["model"] == "custom-small" and r["alternatives"] == []' mechanical
configure '{"fallback":["claude","gemini"]}'
check 'legacy top-level fallback overrides the bundled role order' \
    '[x["provider"] for x in r["alternatives"]] == ["claude","gemini"]' search
configure '{"fallback":["claude"],"roles":{"search":{"fallback":["gemini","gemini"]}}}'
check 'explicit role fallback overrides the user global order and deduplicates' \
    '[x["provider"] for x in r["alternatives"]] == ["gemini"]' search
configure '{"smallModels":{"claude":{"model":"legacy-locate","roles":["locate"]}}}'
check 'legacy role-specific small model applies to listed roles' \
    'r["primary"]["model"] == "legacy-locate"' locate
check 'legacy role-specific small model leaves other roles on the provider default' \
    'r["primary"]["model"] == "claude-sonnet-5-5"' mechanical
configure '{"models":{"claude":{"small":"claude-haiku-5-5"}},"smallModels":{"claude":{"model":"legacy-locate","roles":["locate"]}}}'
check 'legacy tier override takes precedence over role-specific small model' \
    'r["primary"]["model"] == "claude-haiku-5-5"' locate
configure '{"enabled":["gemini"],"fallback":[]}'
check 'disabled primary with empty fallback gives no route' \
    'r["primary"] is None and r["alternatives"] == [] and r["notes"]' research

configure '{broken'
reject 'config.json' lead
configure '{"preset":"all"}'
reject 'preset' lead
configure '{"roles":{"write":{"extra":true}}}'
reject 'roles.write.extra' write
configure '{"roles":{"review":{"effort":"fast"}}}'
reject 'roles.review.effort' review
for effort in xhigh max ultra; do
    configure "{\"roles\":{\"backend\":{\"effort\":\"$effort\"}}}"
    reject 'roles.backend.effort' backend
done
configure '{"roles":{"search":{"fallback":"gemini"}}}'
reject 'roles.search.fallback' search
configure '{"roles":{"search":{"fallback":["moon"]}}}'
reject 'roles.search.fallback[0]' search
configure '{"roleModels":{"write-long":{"gemini":" "}}}'
reject 'roleModels.write-long.gemini' write-long
configure '{"smallModels":{"claude":{"model":"legacy","roles":["unknown"]}}}'
reject 'smallModels.claude.roles[0]' locate
configure '{"enabled":[]}'
reject 'enabled' lead
configure '{"fallback":["moon"]}'
reject 'fallback[0]' lead
configure '{"models":{"codex":{"medium":null}}}'
reject 'models.codex.medium' lead
configure '{"models":{"codex":{"medium":" "}}}'
reject 'models.codex.medium' lead
configure '{"enabled":["moon"]}'
reject 'enabled' lead
configure '{"workflow":{"plan":" "}}'
reject 'workflow.plan' lead
configure '{"connections":{"openai":{"protocol":"openai-compatible","baseUrl":"https://api.example.test/v1","model":"fake-model","keyEnv":"BYOK_TEST_KEY"},"anthropic":{"protocol":"anthropic","baseUrl":"http://127.0.0.1:1234","model":"fake-model","keyEnv":"ANTHROPIC_TEST_KEY"},"gemini":{"protocol":"gemini","baseUrl":"http://localhost:2345","model":"fake-model","keyEnv":"GEMINI_TEST_KEY"}}}'
check 'accepts BYOK connections without changing routing' 'r["primary"]["provider"] == "claude"' lead
configure '{"connections":[]}'
reject 'connections' lead
configure '{"connections":{"review":[]}}'
reject 'connections.review' lead
configure '{"connections":{"review":{"apiKey":"test-key-not-real-0000"}}}'
reject 'connections.review.apiKey' lead
configure '{"connections":{"review":{"protocol":"anthropic","baseUrl":"https://api.example.test","model":"fake-model"}}}'
reject 'connections.review.keyEnv' lead
configure '{"connections":{"review":{"protocol":"unknown","baseUrl":"https://api.example.test","model":"fake-model","keyEnv":"TEST_KEY"}}}'
reject 'connections.review.protocol' lead
configure '{"connections":{"review":{"protocol":"anthropic","baseUrl":"https://api.example.test","model":7,"keyEnv":"TEST_KEY"}}}'
reject 'connections.review.model' lead
configure '{"connections":{"review":{"protocol":"anthropic","baseUrl":"https://api.example.test","model":"fake-model","keyEnv":"$TEST_KEY"}}}'
reject 'connections.review.keyEnv' lead
for url in http://api.example.test http://localhost.example.test http://localhost@api.example.test https:///v1 https://user:pass@api.example.test https://api.example.test?key=fake https://api.example.test:bad; do
    configure "{\"connections\":{\"review\":{\"protocol\":\"anthropic\",\"baseUrl\":\"$url\",\"model\":\"fake-model\",\"keyEnv\":\"TEST_KEY\"}}}"
    reject 'connections.review.baseUrl' lead
done
for takeover in '"on"' '"off"'; do
    configure "{\"takeover\":$takeover}"
    check "accepts takeover $takeover" 'r["primary"]["provider"] == "claude"' lead
done
for takeover in '"auto"' true null '[]'; do
    configure "{\"takeover\":$takeover}"
    reject 'expected one of on, off' lead
done
configure '{}'
check '--tier raises the tier and keeps the provider order' \
    'r["primary"]["model"] == "claude-fable-5-2" and r["primary"]["tier"] == "large" and r["alternatives"][0]["model"] == "gpt-6.2-astra"' implement --tier large
check '--tier large on a provider without one falls back with a note' \
    'r["primary"]["model"] == "gemini-4-neon" and r["primary"]["effort"] == "high" and r["notes"]' write --tier large
configure '{}'
reject 'role' unknown

snap() { (cd "$tmp" && find . -print | sort && find . -type f -exec cksum {} + | sort); }
before=$(snap)
first=$("$route" search)
second=$("$route" search)
[ "$first" = "$second" ]
[ "$before" = "$(snap)" ]
printf 'ok - repeated calls are identical and leave HOME and XDG config intact\n'

printf '%s\n' '{"enabled":["claude"]}' > "$HOME/.config/multi-model-kit/config.json"
configure '{"enabled":["gemini"]}'
package="$tmp/plugin package"
mkdir -p "$package/bin" "$package/config" "$tmp/global bin"
cp "$repo/bin/model-route" "$package/bin/model-route"
cp "$repo/config/defaults.json" "$package/config/defaults.json"
route="$package/bin/model-route"
check 'XDG overrides HOME from a plugin path with spaces' 'r["primary"]["provider"] == "gemini"' write
ln -s "$route" "$tmp/global bin/model-route"
PATH="$tmp/global bin:$PATH"
export PATH
route=model-route
check 'PATH symlink finds defaults using its real path' 'r["primary"]["provider"] == "gemini"' write
printf 'all model-route tests passed\n'
