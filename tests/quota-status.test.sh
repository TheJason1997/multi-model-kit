#!/bin/sh
set -eu

repo=$(CDPATH= cd -P "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/fake home" XDG_CONFIG_HOME="$tmp/config home" CLAUDE_ORG=alpha
unset CLAUDE_ORG_SOFT_PCT
store=$HOME/.claude/plugins/store
snapshot=$HOME/.gemini/antigravity-cli/paseo-quota.json
mkdir -p "$store" "${snapshot%/*}" "$XDG_CONFIG_HOME/multi-model-kit" "$tmp/bin"
ln -s "$(command -v python3)" "$tmp/bin/python3"

quota() { PATH="$tmp/bin:/usr/bin:/bin" sh "$repo/bin/quota-status" "$@"; }
ledger() {
    python3 -I - "$store/org-switch_test.json" "$1" <<'PY'
import json, sys, time
from datetime import datetime, timezone

now = time.time()
reset = datetime.fromtimestamp(now + 3600, timezone.utc).isoformat()
with open(sys.argv[1], 'w') as out:
    json.dump({
        'ledger:alpha': {'seenAt': now * 1000, 'windows': {'five_hour': {'percentUsed': int(sys.argv[2]), 'resetsAt': reset}}},
        'ledger:beta': {'seenAt': now * 1000 - 1000, 'windows': {'five_hour': {'percentUsed': 12, 'resetsAt': reset}}},
    }, out)
PY
}

for pct in 84 85 97 98; do
    ledger "$pct"
    quota > "$tmp/text"
    saving=开
    [ "$pct" -ge 85 ] || saving=关
    grep -qx "省额度模式: $saving" "$tmp/text"
    if [ "$pct" -ge 98 ]; then
        grep -qx '建议换到: beta' "$tmp/text"
    elif grep -q '^建议换到:' "$tmp/text"; then
        exit 1
    fi
done
printf '%s\n' 'ok - 84/85 and 97/98 boundaries preserve the Chinese lines'

ledger 85
CLAUDE_ORG_SOFT_PCT=99 quota > "$tmp/text"
grep -qx '省额度模式: 开' "$tmp/text"
printf '%s\n' 'ok - invalid environment override falls back to 85%'

printf '%s\n' '{"quota":{"softPct":70,"switchPct":90}}' > "$XDG_CONFIG_HOME/multi-model-kit/config.json"
"$repo/bin/model-route" --settings > /dev/null
ledger 90
quota > "$tmp/text"
grep -qx '建议换到: beta' "$tmp/text"
ledger 70
quota > "$tmp/text"
grep -qx '省额度模式: 开' "$tmp/text"
rm "$XDG_CONFIG_HOME/multi-model-kit/config.json"
printf '%s\n' 'ok - XDG user quota overrides both thresholds'

ledger 98
quota --json > "$tmp/without"
mkdir -p "$tmp/paseo bin"
cat > "$tmp/paseo bin/paseo" <<'FAKE'
#!/bin/sh
[ "$*" = 'usage --json' ] || exit 2
sleep "${PASEO_FIXTURE_DELAY:-0}"
exec python3 -I - <<'PY'
import hashlib, json
from datetime import datetime, timedelta, timezone

now = datetime.now(timezone.utc)
reset = (now + timedelta(hours=1)).isoformat()

def report(source, key, source_label, account_label, readings, observed=True):
    return {'sourceId': source, 'id': f'{source}:{key}', 'sourceLabel': source_label,
            'account': {'label': account_label} if account_label else {},
            'fetchedAt': now.isoformat(), 'successfulAt': now.isoformat(),
            'report': {'status': 'available', **({'observedAt': now.isoformat()} if observed else {}), 'windows': [
                {'id': window, 'label': window, 'usedPct': pct, 'remainingPct': 100 - pct, 'resetsAt': reset}
                for window, pct in readings
            ]}}

print(json.dumps([
    report('claude', 'alpha@example.invalid', 'Claude', 'Fictional Name', [('five_hour', 84), ('weekly', 98)], False),
    report('claude-orgs', 'acct-one', 'Claude', 'one@example.invalid', [('five_hour', 85), ('weekly', 97)]),
    report('claude-orgs', 'acct-two', 'Claude', 'two@example.invalid', [('five_hour', 12), ('weekly', 40)]),
    report('codex', '00000000-0000-4000-8000-000000000000', 'Codex', 'Fictional Codex', [('session', 85)], False),
    report('antigravity', 'local', 'Google Antigravity', None, [('gemini-5h', 12), ('3p-5h', 98)]),
    report('mmk-claude-orgs', hashlib.sha256(b'zerosub-alpha').hexdigest(), 'Claude orgs (ZeroSub)', 'alpha',
           [('five_hour', 2)]),
]))
PY
FAKE
chmod +x "$tmp/paseo bin/paseo"
python3 -I - "$snapshot" <<'PY'
import json, sys
from datetime import datetime, timedelta, timezone

now = datetime.now(timezone.utc)
with open(sys.argv[1], 'w') as out:
    json.dump({
        'observedAt': (now - timedelta(minutes=40)).isoformat(),
        'windows': [
            {'id': '3p-5h', 'label': '3P', 'usedPct': 100, 'resetsAt': (now - timedelta(minutes=5)).isoformat()},
            {'id': '3p-weekly', 'label': '3P weekly', 'usedPct': 10, 'resetsAt': None},
        ],
    }, out)
PY

with_paseo() { PATH="$tmp/paseo bin:$tmp/bin:/usr/bin:/bin" sh "$repo/bin/quota-status" "$@"; }
PASEO_FIXTURE_DELAY=4 with_paseo --json > "$tmp/with"
python3 -I - "$tmp/without" "$tmp/with" <<'PY'
import hashlib, json, sys

without, with_paseo = (json.load(open(path)) for path in sys.argv[1:])
assert {row['source'] for row in without} == {'org-switch'}, without
assert {row['source'] for row in with_paseo} == {'org-switch', 'paseo', 'agy'}, with_paseo
rows = {(row['source'], row['pool'], row['window']): row for row in with_paseo}
assert rows['org-switch', 'alpha', 'five_hour']['state'] == 'limited', rows
assert len([row for row in with_paseo if row['source'] == 'paseo']) == 10, rows
for source, account, expected in [
    ('claude', 'alpha@example.invalid', [('five_hour', 84, 'ok'), ('weekly', 98, 'limited')]),
    ('claude-orgs', 'acct-one', [('five_hour', 85, 'saving'), ('weekly', 97, 'saving')]),
    ('claude-orgs', 'acct-two', [('five_hour', 12, 'ok'), ('weekly', 40, 'ok')]),
    ('codex', '00000000-0000-4000-8000-000000000000', [('session', 85, 'saving')]),
]:
    key = hashlib.sha256(f'{source}:{account}'.encode()).hexdigest()[:8]
    for window, used, state in expected:
        row = rows['paseo', f'{source}:account-{key}', window]
        assert (row['sourceId'], row['usedPct'], row['state']) == (source, used, state), row
        assert row['seenAt'] and row['resetsAt'], row
assert 'example.invalid' not in json.dumps(with_paseo) and 'Fictional' not in json.dumps(with_paseo)
key = hashlib.sha256(b'zerosub-alpha').hexdigest()
assert rows['paseo', f'mmk-claude-orgs:{key}', 'five_hour']['usedPct'] == 2, rows
assert rows['paseo', 'antigravity:local', 'gemini-5h']['state'] == 'ok', rows
assert rows['paseo', 'antigravity:local', '3p-5h']['state'] == 'limited', rows
for window, can_return in [('3p-5h', True), ('3p-weekly', False)]:
    row = rows['agy', '3p', window]
    assert row['state'] == 'unknown' and row['availableForReturn'] is can_return, row
    assert row['seenAt'] and 'resetsAt' in row and 'usedPct' in row, row
PY
printf '%s\n' 'ok - delayed Paseo reports retain provider windows and thresholds without exposing accounts'

quota --json > "$tmp/local"
for action in 'exit 3' 'exec sleep 40' 'printf garbage' 'printf "{}"' 'printf "[{}]"'; do
    printf '#!/bin/sh\n%s\n' "$action" > "$tmp/paseo bin/paseo"
    with_paseo > "$tmp/text" &
    text_pid=$!
    with_paseo --json > "$tmp/failed"
    wait "$text_pid"
    python3 -I - "$tmp/local" "$tmp/failed" <<'PY'
import json, sys

local, failed = (json.load(open(path)) for path in sys.argv[1:])
assert [row for row in failed if row['source'] != 'paseo'] == local, failed
assert [row for row in failed if row['source'] == 'paseo'] == [{
    'source': 'paseo', 'sourceId': None, 'pool': None, 'window': None,
    'seenAt': None, 'resetsAt': None, 'usedPct': None, 'state': 'unknown',
    'availableForReturn': False,
}], failed
PY
    grep -qx 'Paseo 额度: 未知（查询失败）' "$tmp/text"
    grep -qx '建议换到: beta' "$tmp/text"
done
printf '%s\n' 'ok - Paseo failure, timeout and invalid output report unknown in JSON and text'


python3 -I - "$store/org-switch_test.json" <<'PY'
import json, sys, time
from datetime import datetime, timezone

now = time.time()
reset = datetime.fromtimestamp(now + 3 * 86400, timezone.utc).isoformat()
old = now * 1000 - 2 * 3600 * 1000
with open(sys.argv[1], 'w') as out:
    json.dump({
        'ledger:alpha': {'seenAt': old, 'windows': {'five_hour': {'percentUsed': 40, 'resetsAt': reset}}},
        'ledger:beta': {'seenAt': old, 'windows': {'seven_day': {'percentUsed': 100, 'resetsAt': reset}}},
    }, out)
PY
quota > "$tmp/text"
grep -qx '省额度模式: 未知（读数已过期）' "$tmp/text"
quota --json | python3 -I -c '
import json, sys
rows = {(r["pool"], r["window"]): r for r in json.load(sys.stdin)}
assert rows["alpha", "five_hour"]["state"] == "unknown", rows
beta = rows["beta", "seven_day"]
assert beta["state"] == "limited" and beta["availableForReturn"] is False, beta
'
printf '%s\n' 'ok - stale readings show unknown, but a full window before its reset stays limited'

python3 -I - "$repo" <<'PY'
import json, re, sys
from pathlib import Path

repo = Path(sys.argv[1])
defaults = json.loads((repo / 'config/defaults.json').read_text())['quota']
hook = (repo / 'mods/org-switch/hooks/register.ts').read_text()
fields = re.search(r'^const BUILTIN_QUOTA = \{([^}]+)\}', hook, re.M).group(1)
builtin = {name: int(pct) for name, pct in re.findall(r'(\w+):\s*(\d+)', fields)}
assert builtin == defaults, (builtin, defaults)
PY
printf '%s\n' 'ok - marketplace fallback matches defaults.json'
printf '%s\n' 'all quota-status tests passed'
