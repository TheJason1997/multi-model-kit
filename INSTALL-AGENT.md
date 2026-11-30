# Install multi-model-kit for the current agent host

Run `npx @jaxonshaw/multi-model-kit`, or `sh install.sh` from a checkout. The
same arguments work with `multi-model-kit` after a global npm install. Python 3.8 or newer is required.

## Get a plan and approval

1. Run the installer with `--plan --json`. The plan reads local files and CLI
   availability, then prints the selected host, actions, conflicts, routing and
   fallback suggestions, takeover setting, and digest. It writes no files and
   contacts no provider or daemon. npm itself may have to fetch the package
   before it can run the installer.
2. Show the user the plan. Resolve host choices and conflicts, then rerun the
   plan. If `needsDecision` asks about legacy migration, ask the user to approve
   removing the owned links and marker blocks shown in `migrateFromGlobal`.
   The approved digest covers that migration. Use `--host claude`,
   `--host codex`, `--host gemini`, or `--host antigravity` to select a host
   explicitly. A Paseo or T3 session uses
   the detected provider. Supply `--host paseo --provider codex`, for example,
   if it cannot be detected. `--host all` explicitly targets all detected hosts.
3. After the user approves that plan, use `--apply --digest DIGEST --yes` with
   the same host and options. A changed plan requires fresh approval.
4. Run `--check --json` with the same host options. It reports the three skills,
   shared commands and Paseo daemon reachability. Confirm the plugin is loaded
   in a new session. Codex may require trusting its `SessionStart` hook in
   `/hooks`.

Use these commands from a checkout.

```sh
sh install.sh --host codex --plan --json
sh install.sh --host codex --apply --digest DIGEST --yes
sh install.sh --host codex --check --json
```

Without flags, a terminal with interactive stdin opens the five-step wizard.
Agent environments and redirected stdin use the non-interactive path. The
installer prints a plan and exits for a decision.
Claude and Codex use the native plugin managers. Gemini and Antigravity use
their shared skills and instruction directory. To use direct rule and skill
links for Claude or Codex, include `--global` in both plan and apply.
A Git checkout also supports `--migrate-to-plugin claude|codex` to remove
earlier global links and rule blocks after a manual native plugin install.

### Settings that require a choice

- `--providers claude,gemini` records the user's approved subscriptions.
  CLI availability alone cannot confirm a subscription. The plan suggests
  replacements only from enabled providers. To adopt the suggestions, include
  `--use-fallbacks` in a new plan for approval, or select assignments with
  repeated `--role ROLE=PROVIDER`.
- Use `--workflow ce`, `--workflow direct`, or `--workflow custom` with
  `--workflow-skill STAGE=SKILL`. An empty skill disables that stage. The
  default keeps saved settings.
- Use `--enable-takeover` only after the user explicitly agrees in their own
  words to automatic cross-provider takeover. Include it separately in both
  plan and apply. General install approval is insufficient. The default is
  off and a repeat install keeps the existing setting. Enabling this switch
  acts as standing consent in the plain terminal (`claude-org`), whereas Paseo
  and T3 Code still require explicit user consent for the current unit at
  runtime. When `takeover.setting` is `"on"`, the plan lists any non-target
  provider host lacking all three installed skills in `takeover.missingHosts`
  (`[]` when `"off"`).
- Paseo can optionally install the bundled quota plugin with `--quota-plugin`
  and capture agy quota with `--agy-snapshot`. Show the settings change and
  get approval before adding `--agy-snapshot` to plan and apply. ZeroSub is a
  separate, optional plugin for Claude accounts and Claude↔GPT forks. See
  [ZeroSub’s installation guide](https://github.com/kapybara-org/zerosub).

## Upgrade or uninstall

Plan and apply the new package with `--upgrade` to request an upgrade. A
version change in the durable npm store is also treated as an upgrade. The
installer lists active `mmk.*` sessions before upgrade or `--uninstall`.
If unattended apply needs a session decision, it lists the session IDs on
stderr and exits with status 2. Review the list with the user. Generate a
fresh plan with `--sessions keep` or `--sessions stop`, then get approval for
that plan. The plan shows the choice in `sessions`. Pass the same option to
apply. Adding or changing the option after planning invalidates the digest
and exits with status 3.

Uninstall previews owned links, marker blocks and native registrations before
asking for confirmation. For unattended uninstall, present the output of
`--uninstall --plan --json`, then pass
`--uninstall --apply --digest DIGEST --yes` after approval. Use `--host`
to limit removal to that host. Routing config is retained. The versioned
package store remains available for other local installs that may still link
to it.

| Exit | Meaning |
| --- | --- |
| 0 | Completed. Inspect `conflicts` and `needsDecision` in a plan before applying it. |
| 1 | Invalid input or an operational error. Read stderr. |
| 2 | User decision required. No input is read from a pipe. |
| 3 | Conflicting destination or stale digest. Review a fresh plan. |
