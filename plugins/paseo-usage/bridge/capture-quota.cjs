const { mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } = require("node:fs");
const { homedir } = require("node:os");
const { dirname, join } = require("node:path");

const labels = {
  "gemini-5h": "Gemini · 5 hours",
  "gemini-weekly": "Gemini · Weekly",
  "3p-5h": "Claude/GPT · 5 hours",
  "3p-weekly": "Claude/GPT · Weekly",
};

function captureQuota(payload, destination, now = new Date()) {
  if (payload?.product !== "antigravity") return;

  const windows = [];
  for (const [id, label] of Object.entries(labels)) {
    const bucket = payload.quota?.[id];
    const remaining = bucket?.remaining_fraction;
    if (bucket?.disabled || !Number.isFinite(remaining) || remaining < 0 || remaining > 1) continue;
    const reset = typeof bucket.reset_time === "string" ? Date.parse(bucket.reset_time) : NaN;
    windows.push({
      id,
      label,
      usedPct: (1 - remaining) * 100,
      resetsAt: Number.isFinite(reset) ? new Date(reset).toISOString() : null,
    });
  }
  if (!windows.length) return;

  try {
    const previous = JSON.parse(readFileSync(destination, "utf8"));
    const age = now.getTime() - Date.parse(previous?.observedAt);
    if (age >= 0 && age < 60_000 && JSON.stringify(previous.windows) === JSON.stringify(windows)) return;
  } catch (error) {
    if (error.code !== "ENOENT" && !(error instanceof SyntaxError)) throw error;
  }

  const temp = mkdtempSync(join(dirname(destination), ".paseo-quota-"));
  try {
    const file = join(temp, "snapshot.json");
    const snapshot = { observedAt: now.toISOString(), windows };
    writeFileSync(file, JSON.stringify(snapshot) + "\n", { mode: 0o600 });
    renameSync(file, destination);
  } finally {
    rmSync(temp, { recursive: true, force: true });
  }
}

if (require.main === module) {
  try {
    const payload = JSON.parse(readFileSync(0, "utf8"));
    captureQuota(payload, join(homedir(), ".gemini", "antigravity-cli", "paseo-quota.json"));
  } catch (error) {
    if (!(error instanceof SyntaxError)) {
      process.stderr.write("Could not write the agy quota snapshot.\n");
      process.exitCode = 1;
    }
  }
}
