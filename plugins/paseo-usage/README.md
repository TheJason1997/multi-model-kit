# Paseo usage plugin

This optional plugin shows ZeroSub's extra Claude orgs and the Gemini and Claude/GPT quota pools from the official Antigravity CLI (`agy`) in Paseo Usage.

## Installation

With Paseo 0.18.1 or newer, turn on **Enable plugins** in **Settings → Plugins** for the target daemon. You can install the plugin (and optionally wire `agy` status-line capture after user approval) through the kit installer with `--host paseo --quota-plugin` (or `--host all`; add `--agy-snapshot` to update `~/.gemini/antigravity-cli/settings.json` while preserving any existing custom `statusLine.command`), or run these manual commands from the Multi Model Kit repository on the daemon machine using the same plugin ID (`multi-model-kit-usage`):

```sh
paseo plugin install "$PWD/plugins/paseo-usage" --id multi-model-kit-usage
paseo usage --json
```

ZeroSub supplies its own cache. For agy, the plugin uses any existing compatible snapshot. To enable capture yourself, set `statusLine.command` in `~/.gemini/antigravity-cli/settings.json` on the same machine. If you use a custom status line, feed the same JSON input to both commands so your existing status line stays visible.

```sh
node /absolute/path/to/multi-model-kit/plugins/paseo-usage/bridge/capture-quota.cjs
```

The bridge reads agy's status-line JSON on stdin and writes the quota snapshot atomically. It saves only the observation time and the supported quota windows.

## Data access

The Paseo plugin reads these three files on the daemon machine.

| File | Fields used |
| --- | --- |
| `$PASEO_HOME/zerosub/state.json` | `accounts`, with only `id`, `family`, `organization`, `label`, `disabled`, and `limitedUntil` from each account |
| `$PASEO_HOME/zerosub/usage.json` | The entry for a discovered account ID, using `fetchedAt`, the presence of an `error`, and each window's `id`, `label`, `usedPercent`, and `resetsAt` |
| `~/.gemini/antigravity-cli/paseo-quota.json` | `observedAt` and each supported window's `id`, `label`, `usedPct`, and `resetsAt`. The capture bridge also reads this file to avoid rewriting an identical recent snapshot. |

`PASEO_HOME` defaults to `~/.paseo`. The plugin skips disabled accounts and ZeroSub's reserved `claude-main` ID, which represents the native Claude CLI login already covered by Paseo. Accounts with other IDs appear under their ZeroSub names.

Missing or invalid files yield an unavailable report with a reason. Readings older than 30 minutes, or dated in the future, are marked as possibly stale and show their last observation time. `quota-status --json` calls `paseo usage --json` and emits one `source: "paseo"` row per `(sourceId, id, window)` when `report.status` is `"available"` (computing `state` and `availableForReturn` from `observedAt` — falling back to `successfulAt` or `fetchedAt` — and each window's `usedPct` and `resetsAt`), or an `unknown` row (`window: null`) when a report is unavailable or the Paseo query fails.

The plugin and capture bridge never read credential files, Keychain, or the `auth` field in ZeroSub state, and make no network requests.
