# multi-model-kit

English | [简体中文](https://github.com/TheJason1997/multi-model-kit/blob/main/README_ZH.md)

<p align="center">
  <a href="https://thejason1997.github.io/multi-model-kit/">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/TheJason1997/multi-model-kit/main/docs/architecture/story-dark.svg">
      <img src="https://raw.githubusercontent.com/TheJason1997/multi-model-kit/main/docs/architecture/story-light.svg" alt="Animated walkthrough: npx install wizard and shared config, Paseo workspace-first dispatch and small-tier routing, independent review, 85%/98% rate-limit takeover chain through agy, and disk-first checkpoints" width="100%">
    </picture>
  </a>
</p>

<p align="center">
  <a href="https://thejason1997.github.io/multi-model-kit/"><b>Open the interactive version</b></a>
  (scrub the story, click any node, search, switch theme)
</p>

`multi-model-kit` is a lightweight toolkit of rules, skills, offline CLI scripts, and plugin manifests for coordinating AI coding models across [Paseo](https://github.com/getpaseo/paseo), [T3 Code](https://github.com/pingdotgg/t3code), [Claude Code](https://claude.com/claude-code), [Codex](https://github.com/openai/codex), [Gemini CLI](https://github.com/google-gemini/gemini-cli), and [Antigravity](https://antigravity.google) (`agy`). Whether you subscribe to one, two, or all three model providers, it routes tasks to the right model tier, isolates subtask edits in dedicated git worktrees, pairs authors with independent reviewers, and keeps work recoverable across context compaction, rate limits, and machines—with no server or database required.

## What it does

- **Works with your actual subscriptions:** Coordinates one, two, or three providers (`claude`, `codex`, `gemini`) from a single `config.json`, adapting fallback chains automatically to the accounts you enable.
- **Plugs into your workflow:** Connects your preferred skills for brainstorming, planning, doc review, and execution—or runs directly with all workflow stages skipped.
- **Right-sizes model tiers:** Sends routine lookups, test runs, formatting, translations, and mechanical edits to fast small-tier models while keeping complex implementation, debugging, long-form docs, and architecture on medium and large tiers.
- **Isolates subtask workspaces:** Runs subtasks inside separate git worktrees so subagents never edit your main working tree directly; only the lead verifies receipts and commits integrated work.
- **Enforces independent review:** Routes code review to an uninvolved provider whenever available, or falls back to a different model tier or clean-context second read on single-provider setups.
- **Handles rate limits smoothly:** Enters quota-saving mode at 85% usage and switches accounts, re-dispatches subtasks, or hands off along a configured fallback path at 98% instead of stalling mid-task.
- **Survives compaction and handoffs:** Writes a compact task board and pre-compaction checkpoint to `.handoff.md` on disk first, keeping state intact across context compaction, session restarts, and cloud-to-local handoffs.

## Architecture

Each diagram is interactive—click any node to trace its upstream inputs and downstream outputs:

- **[Overview](https://thejason1997.github.io/multi-model-kit/architecture/overview.html):** Shows how a single `config.json` drives `model-route` across Paseo, T3 Code, and terminal channels, letting whichever enabled provider receives your prompt act as the lead.

- **[Dispatch & review](https://thejason1997.github.io/multi-model-kit/architecture/dispatch.html):** Traces how routine lookups batch onto small-tier models with source spot-checks, while implementation units run in isolated worktrees and go through independent review before merge.

- **[Rate limits](https://thejason1997.github.io/multi-model-kit/architecture/quota.html):** Illustrates how `quota-status` unifies the 85% / 98% usage thresholds and coordinates fallback paths across Paseo, T3 Code, and terminal sessions.

- **[Handoff & recovery](https://thejason1997.github.io/multi-model-kit/architecture/handoff.html):** Covers disk-first `.handoff.md` checkpoints across context compaction, lead handoffs, isolated subtask branches, and cloud or mobile handback signals.

- **[Interactive story](https://thejason1997.github.io/multi-model-kit/architecture/story.html):** Walks end-to-end through installation, workspace-isolated dispatch, independent review, rate-limit recovery, and checkpoint restore in one step-by-step view.

At runtime, whichever enabled model receives your task acts as the **lead**, owning task breakdown, verification, and git commits. Before delegating work, the lead queries **`model-route`** offline to resolve the preferred model and ordered fallback candidates for a role, and checks `quota-status` to select a healthy quota pool. **Subtasks** run in isolated workspaces or worktrees to handle focused research, implementation, tests, or review, returning structured receipts without committing. Progress, workspace references, and pre-compaction checkpoints live on the disk-backed **board** (`.handoff.md`), while a lightweight cross-provider **watcher** in Paseo or T3 Code monitors quota and session health in the background to assist with recovery and handoffs. Detailed coordination rules, host-specific protocols, and edge cases are documented in [skills/dispatch/](https://github.com/TheJason1997/multi-model-kit/tree/main/skills/dispatch/) and [skills/task-handoff/](https://github.com/TheJason1997/multi-model-kit/tree/main/skills/task-handoff/).

## Installation

### Quick install

Core scripts require POSIX `sh` and [`python3`](https://www.python.org) (3.8+); the `npx` / `npm` installer and optional `agy` snapshot capture also require [Node.js](https://nodejs.org). Make sure `~/.local/bin` is on your `PATH`.

```sh
# Run the interactive wizard directly via npx:
npx @jaxonshaw/multi-model-kit

# Or install the CLI globally:
npm i -g @jaxonshaw/multi-model-kit
multi-model-kit

# Or install from a source checkout:
git clone https://github.com/TheJason1997/multi-model-kit.git
cd multi-model-kit
sh install.sh
```

Running without flags in an interactive terminal launches a five-step wizard to select your target host, subscribed providers, role routing, and workflow, previewing every change before staging durable command and skill links under `~/.local/share/multi-model-kit/current`.

### Agent-assisted install & uninstall

- **Non-interactive plan and apply:** AI agents can run `--plan --json` (side-effect-free) to generate an install plan and `digest`, present it for approval, and apply it with `--apply --digest "$digest" --yes`; see [INSTALL-AGENT.md](https://github.com/TheJason1997/multi-model-kit/blob/main/INSTALL-AGENT.md) for the full contract and exit codes.

  ```sh
  npx @jaxonshaw/multi-model-kit --plan --json
  npx @jaxonshaw/multi-model-kit --apply --digest "$digest" --yes
  ```

- **Opt-in takeover (`--enable-takeover`):** Automatic cross-provider takeover is off by default and is only enabled when `--enable-takeover` is explicitly passed in both `--plan` and `--apply`.
- **Uninstall:** Run `npx @jaxonshaw/multi-model-kit --uninstall` (or `sh install.sh --uninstall`, or `--uninstall --plan --json` / `--apply` for agents) to remove installed plugins, rule blocks, and command links while keeping `~/.config/multi-model-kit/config.json`.

### Host setup

- **Paseo (preferred channel):** Run the wizard inside Paseo or pass `--host paseo --provider <claude|codex|gemini>`. Paseo dispatches subtasks natively across isolated worktrees and provider sessions without extra dispatch plugins.
- **T3 Code:** Pass `--host t3 --provider <claude|codex|gemini>` to install rules, skills, and routing commands for your session provider. T3 Code coordinates subtasks and fallback switches through native worktree delegation and thread configuration.
- **Terminal (Claude Code / Codex / Gemini CLI):** Pass `--host claude`, `--host codex`, `--host gemini`, `--host antigravity`, or `--host terminal`. Claude Code and Codex register native plugins by default (pass `--global` for instruction-file marker blocks and skill symlinks), while Gemini CLI and Antigravity share `~/.gemini/GEMINI.md` and `~/.gemini/skills/` (you can also install only the skills via `npx skills add TheJason1997/multi-model-kit` ([skills](https://github.com/vercel-labs/skills)) TheJason1997/multi-model-kit`, or pair plain-terminal cross-model dispatch with [Compound Engineering](https://github.com/EveryInc/compound-engineering-plugin)).

### Optional components

- **[ZeroSub](https://github.com/kapybara-org/zerosub):** Pairs with Paseo to manage multiple Claude organizations and automatic session forking on rate limits.
- **[Paseo usage plugin](https://github.com/TheJason1997/multi-model-kit/blob/main/plugins/paseo-usage/README.md):** Read-only daemon plugin (`--quota-plugin`, Paseo 0.18.1+) that surfaces ZeroSub orgs and optional `agy` status-line quota snapshots (`--agy-snapshot`) in `paseo usage`.
- **`claude-org`:** Terminal launcher (`bin/claude-org` with `mods/org-switch`) for two-org Claude Code setups, providing automatic org switching at 98% usage and optional foreground takeover.
- **`byok-review`:** Read-only CLI (`bin/byok-review`) that strips recognized credentials from a UTF-8 diff file before sending it to a configured BYOK HTTP endpoint for code review.

## Configuration

User settings live at `~/.config/multi-model-kit/config.json` (or `$XDG_CONFIG_HOME/multi-model-kit/config.json`). If you subscribe to all three providers (`claude`, `codex`, `gemini`) and use the default role mappings, no config file is needed—`model-route` falls back to `config/defaults.json` automatically. Create `config.json` via the wizard or by hand to choose `enabled` providers and `fallback` order, override per-role `roles` or provider `models` (`small`, `medium`, `large`), adjust `quota` thresholds (default `85` / `98`), toggle `takeover` (`"on"` / `"off"`), customize `workflow` slots (`brainstorm`, `plan`, `doc-review`, `work`), set `terminalDispatch` (`"ce"` or `"none"`), toggle `autoload`, or configure BYOK `connections`. In Paseo, `takeover: "on"` counts as standing consent for every unit (as in the terminal; T3 Code still asks per unit), and `zerosub` (`"absent"` / `"fork-off"` / `"fork-on"`) declares ZeroSub's state; only when ZeroSub is verified absent (`"absent"`) or its own auto-fork is actually off (`"fork-off"`), every configured, usable Claude pool for the task is limited, and the takeover checks pass does the watcher start an `auto-review` GPT lead. With `"fork-on"` and the `multi-model-kit-fork` Paseo plugin enabled, no watcher is started: the plugin prepares the ZeroSub fork to claim the lead from the board. It uses `auto-review` by default and preserves `full-access` when ZeroSub carries it over from a Claude session in Bypass Permissions mode.

`model-route` runs completely offline without network calls or file writes. After updating `config.json`, run `model-route --preview` to inspect the resolved primary model and fallback chain for every role at once, or query a single role, workflow setting, or quota snapshot directly:

```json
{
  "enabled": ["claude", "codex"],
  "fallback": ["codex", "claude"],
  "roles": {
    "lead": { "provider": "claude", "tier": "large", "effort": "high" },
    "implement": { "provider": "claude", "tier": "medium", "effort": "medium" },
    "review": { "provider": "codex", "tier": "medium", "effort": "medium" }
  },
  "quota": { "softPct": 85, "switchPct": 98 },
  "workflow": {},
  "terminalDispatch": "none"
}
```

```sh
model-route --preview
model-route implement
model-route --settings
quota-status --json
```

## What's inside

| Path | Description |
|---|---|
| `package.json`, `bin/multi-model-kit`, `install.sh` | npm launcher, interactive wizard, `--plan`/`--apply` agent installer, `--check`, and `--uninstall`. |
| `INSTALL-AGENT.md` | Non-interactive agent installation, upgrade, uninstall, and exit-code contract. |
| `config/defaults.json` | Default roles, model tiers, `roleModels`, 85% / 98% quota thresholds, workflow slots, and fallback order. |
| `bin/model-route` | Offline POSIX `sh` + `python3` router (`model-route <role>`, `--preview`, `--settings`, and `review` resolution). |
| `bin/quota-status` | Quota reader aggregating `org-switch` records, `paseo usage --json`, and `agy` snapshots (`--json` and text output). |
| `bin/claude-org`, `mods/org-switch/` | Optional two-org Claude Code terminal launcher, window usage tracker, and foreground takeover helper. |
| `bin/byok-review` | Optional read-only diff review CLI with credential redaction for configured HTTP endpoints. |
| `plugins/paseo-usage/` | Optional read-only Paseo usage plugin (`multi-model-kit-usage`) for ZeroSub Claude orgs and `agy` snapshots. |
| `rules/multi-model.md` | Shared global coordination rules loaded via native plugin `SessionStart` hooks or `--global` markers. |
| `skills/dispatch/` | Routing tables, Paseo / T3 / terminal channel guides, watcher protocols, brief templates, and roundtable rules. |
| `skills/task-handoff/` | `.handoff.md` task board template, pre-compaction checkpoints, takeover prompts, and cross-machine handoff guides. |
| `skills/prompt-library/` | 12 thinking prompts and task-based selection guide. |
| `hooks/`, `.claude-plugin/`, `.codex-plugin/`, `.agents/plugins/` | Native plugin and marketplace manifests plus `SessionStart` hook for Claude Code and Codex. |
| `docs/architecture/` | Interactive HTML diagrams, light/dark animated SVGs, JSON sources, and `build.sh`. |

Rules and skills are authored in Chinese; models follow them in any conversation language.

## Rebuild the diagrams

The diagrams are generated with [Archify](https://github.com/tt-a1i/archify) from `docs/architecture/src/*.json`:

```sh
sh docs/architecture/build.sh /path/to/archify/bin/archify.mjs
```

## License

[MIT](https://github.com/TheJason1997/multi-model-kit/blob/main/LICENSE)
