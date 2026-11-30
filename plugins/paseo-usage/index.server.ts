import type { PluginServerContext } from "@getpaseo/plugin/server";
import { windowFromUsedPct, type UsageReport } from "@getpaseo/plugin/server/usage";
import { z } from "zod";
import { discoverClaudeOrgs, readAgyUsage, readClaudeUsage } from "./server/usage.mjs";

const claudeInput = z.object({ accountId: z.string().min(1).nullable() });

function toReport(reading: Awaited<ReturnType<typeof readAgyUsage>>): UsageReport {
  if (reading.status === "unavailable") return reading;

  return {
    ...reading,
    windows: reading.windows.map(({ usedPct, id, label, resetsAt, durationSeconds }) =>
      windowFromUsedPct({
        id,
        label,
        utilizationPct: usedPct,
        resetsAt,
        durationSeconds,
      }),
    ),
  };
}

export default function contribute(server: PluginServerContext) {
  server.registerUsageSource({
    id: "mmk-claude-orgs",
    label: "Claude orgs (ZeroSub)",
    providers: ["claude"],
    input: claudeInput,
    discover: async (scope) => scope.kind === "global" ? discoverClaudeOrgs() : [],
    fetch: async (input) => toReport(await readClaudeUsage(claudeInput.parse(input).accountId)),
  });

  server.registerUsageSource({
    id: "mmk-antigravity",
    label: "Google Antigravity (agy)",
    providers: ["antigravity"],
    input: z.object({}),
    discover: async (scope) => scope.kind === "global"
      ? [{ key: "local", harness: "Google Antigravity", provider: "antigravity", input: {} }]
      : [],
    fetch: async () => toReport(await readAgyUsage()),
  });

  return () => {};
}
