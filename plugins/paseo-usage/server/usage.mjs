import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";

const MAX_AGE_MS = 30 * 60_000;
const AGY_WINDOWS = new Set(["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"]);
const CLAUDE_DURATIONS = new Map([
  ["five_hour", 18_000],
  ["seven_day", 604_800],
]);

async function readCache(path) {
  try {
    return { data: JSON.parse(await readFile(path, "utf8")), missing: false };
  } catch (error) {
    return { data: null, missing: error?.code === "ENOENT" };
  }
}

function iso(value) {
  if (typeof value !== "string") return null;
  const timestamp = Date.parse(value);
  return Number.isFinite(timestamp) ? new Date(timestamp).toISOString() : null;
}

function name(value) {
  return typeof value === "string" ? value.trim() : "";
}

function windowList(rawWindows, percentField, allowedIds) {
  const windows = new Map();
  if (!Array.isArray(rawWindows)) return [];

  for (const window of rawWindows) {
    const id = name(window?.id);
    const label = name(window?.label);
    const usedPct = window?.[percentField];
    if (!id || !label || windows.has(id) || (allowedIds && !allowedIds.has(id))) continue;
    if (!Number.isFinite(usedPct) || usedPct < 0 || (allowedIds && usedPct > 100)) continue;
    const durationSeconds = allowedIds
      ? (id.endsWith("-5h") ? 18_000 : 604_800)
      : CLAUDE_DURATIONS.get(id);
    windows.set(id, { id, label, usedPct: Math.min(100, usedPct), resetsAt: iso(window.resetsAt), durationSeconds });
  }
  return [...windows.values()];
}

function unavailable(detail, observedAt = null) {
  return {
    status: /** @type {const} */ ("unavailable"),
    problem: { kind: /** @type {const} */ ("no_quota"), detail },
    ...(observedAt && { observedAt }),
  };
}

function reading(observedAt, windows, now, limitedUntil = null) {
  if (!observedAt) return unavailable("The cached quota has no valid observation time.");
  const age = now - Date.parse(observedAt);
  if (age < 0 || age > MAX_AGE_MS) {
    return unavailable(`Quota may be stale. Last observed at ${observedAt}.`, observedAt);
  }
  if (!windows.length) return unavailable(`No quota windows at ${observedAt}.`, observedAt);

  const details = [{ id: "observed-at", label: "Observed at (UTC)", value: observedAt }];
  if (limitedUntil && Date.parse(limitedUntil) > now) {
    details.push({ id: "limited-until", label: "ZeroSub limit until (UTC)", value: limitedUntil });
  }
  return { status: /** @type {const} */ ("available"), observedAt, windows, details };
}

function defaultPaseoHome() {
  return process.env.PASEO_HOME || join(homedir(), ".paseo");
}

async function claudeAccounts(paseoHome) {
  const { data, missing } = await readCache(join(paseoHome, "zerosub", "state.json"));
  if (!Array.isArray(data?.accounts)) {
    return {
      accounts: [],
      reason: missing ? "ZeroSub state.json was not found." : "ZeroSub state.json is unreadable or invalid.",
    };
  }

  const accounts = new Map();
  for (const account of data.accounts) {
    if (account?.family !== "claude" || account.disabled === true || account.id === "claude-main") continue;
    const id = account.id;
    if (typeof id !== "string" || !id.trim() || accounts.has(id)) continue;
    const label = name(account.label);
    const organization = name(account.organization);
    accounts.set(id, {
      id,
      label: label && organization && label !== organization ? `${label} · ${organization}` : label || organization || id,
      limitedUntil: iso(account.limitedUntil),
    });
  }
  return { accounts: [...accounts.values()], reason: "No enabled extra Claude orgs in ZeroSub." };
}

export async function discoverClaudeOrgs(paseoHome = defaultPaseoHome()) {
  const { accounts } = await claudeAccounts(paseoHome);
  if (!accounts.length) {
    return [{ key: "missing", harness: "Claude", input: { accountId: null } }];
  }
  return accounts.map(({ id, label }) => ({
    key: createHash("sha256").update(id).digest("hex"),
    label,
    harness: "Claude",
    provider: "claude",
    input: { accountId: id },
  }));
}

export async function readClaudeUsage(accountId, { paseoHome = defaultPaseoHome(), now = Date.now() } = {}) {
  const { accounts, reason } = await claudeAccounts(paseoHome);
  if (!accounts.length) return unavailable(reason);

  const account = accounts.find(({ id }) => id === accountId);
  if (!account) return unavailable("This extra Claude org is no longer listed as enabled in ZeroSub.");

  const { data, missing } = await readCache(join(paseoHome, "zerosub", "usage.json"));
  if (!data || typeof data !== "object" || Array.isArray(data)) {
    return unavailable(missing ? "ZeroSub usage.json was not found." : "ZeroSub usage.json is unreadable or invalid.");
  }
  const entry = Object.hasOwn(data, account.id) ? data[account.id] : null;
  if (!entry || entry.error) return unavailable("ZeroSub has no successful quota reading for this org.");

  return reading(iso(entry.fetchedAt), windowList(entry.windows, "usedPercent"), now, account.limitedUntil);
}

export async function readAgyUsage({ home = homedir(), now = Date.now() } = {}) {
  const { data, missing } = await readCache(join(home, ".gemini", "antigravity-cli", "paseo-quota.json"));
  if (!data || !Array.isArray(data.windows)) {
    return unavailable(missing
      ? "No agy quota snapshot found. Enable quota capture in the agy status line."
      : "The agy quota snapshot is unreadable or invalid.");
  }
  return reading(iso(data.observedAt), windowList(data.windows, "usedPct", AGY_WINDOWS), now);
}
