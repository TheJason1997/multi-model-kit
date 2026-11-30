import { stat } from "node:fs/promises";
import { join } from "node:path";
import type { PluginServerContext } from "@getpaseo/plugin/server";

const SELF_CLAIM = "You are a ZeroSub fork of a multi-model-kit lead. Before any other work, follow the 'ZeroSub fork self-claim' section of the task-handoff skill: read .handoff.md, verify, claim, then continue. If any check fails, do not edit files; tell the user.";
// Injected into every ZeroSub cross-provider Codex fork, board or not, so a
// subtask fork in a worktree without .handoff.md still waits before writing.
const SUBTASK_GUARD = "If the session you were forked from carries multi-model-kit labels (mmk.role) and is not the lead, do not edit files: tell the lead named in its mmk.lead label that a fork candidate exists and wait for the lead to register you and say continue. If it has no mmk labels, ignore this note.";

export default function contribute(server: PluginServerContext) {
  return server.addHook("agent.create.before", async ({ request }, { paseo }) => {
    const { config, metadata, workspaceId } = request;
    // ZeroSub v1.35.0 server/handoff.ts:382–419. Same-provider account moves also
    // carry the transient account marker, but use "(continued)" as the suffix.
    // Paseo 0.18.1 runs multi-model-kit-fork before zerosub by ID, so the
    // marker is still present here. Leave it in place for ZeroSub to consume.
    const account = metadata?.["zerosub.handoff-account"];
    if (config.provider !== "codex" || !workspaceId ||
        typeof account !== "string" || !account.trim() ||
        !config.title?.endsWith(" (continued on ChatGPT)")) {
      return;
    }

    const guarded = {
      ...request,
      config: { ...config, systemPrompt: [config.systemPrompt, SUBTASK_GUARD].filter(Boolean).join("\n\n") },
    };
    // A throwing hook fails the whole create, so ZeroSub's fork would be lost.
    // ZeroSub already maps an explicitly chosen Claude bypass mode to Full Access.
    // Preserve that choice without promoting a request in any other mode.
    const modeId = config.modeId === "full-access" ? "full-access" : "auto-review";
    const { modes = [] } = await paseo.providers.listModes("codex").catch(() => ({ modes: [] }));
    if (!modes.some((mode) => mode.id === modeId)) return guarded;
    const workspace = await paseo.workspaces.ref(workspaceId).refresh().catch(() => null);
    if (!workspace?.workspaceDirectory) return guarded;
    const handoff = await stat(join(workspace.workspaceDirectory, ".handoff.md")).catch(() => undefined);
    if (!handoff?.isFile()) return guarded;

    return {
      ...request,
      config: {
        ...config,
        modeId,
        systemPrompt: [config.systemPrompt, SUBTASK_GUARD, SELF_CLAIM].filter(Boolean).join("\n\n"),
      },
    };
  });
}
