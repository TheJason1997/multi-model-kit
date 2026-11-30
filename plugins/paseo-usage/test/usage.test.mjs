import assert from "node:assert/strict";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { discoverClaudeOrgs, readAgyUsage, readClaudeUsage } from "../server/usage.mjs";

const now = Date.parse("2026-11-29T08:00:00.000Z");
const recent = "2026-11-29T07:50:00.000Z";
const old = "2026-11-29T06:00:00.000Z";
const reset = "2026-11-29T10:00:00.000Z";
const extra = { id: "studio", family: "claude", organization: "Studio", label: "Work" };

async function fixture(t) {
  const home = await mkdtemp(join(tmpdir(), "paseo-usage-test-"));
  t.after(() => rm(home, { recursive: true, force: true }));
  const paseoHome = join(home, ".paseo");
  const state = join(paseoHome, "zerosub", "state.json");
  const usage = join(paseoHome, "zerosub", "usage.json");
  const snapshot = join(home, ".gemini", "antigravity-cli", "paseo-quota.json");
  return { home, paseoHome, state, usage, snapshot };
}

async function writeJson(path, data) {
  await mkdir(dirname(path), { recursive: true });
  await writeFile(path, JSON.stringify(data));
}

test("projects whitelisted ZeroSub fields into discovery and quota reports", async (t) => {
  const { paseoHome, state, usage } = await fixture(t);
  await writeJson(state, {
    auth: "state-root-marker",
    accounts: [{
      ...extra,
      limitedUntil: reset,
      auth: { token: "synthetic-token-marker" },
      email: "private-email-marker",
      home: "private-home-marker",
    }],
  });
  await writeJson(usage, {
    studio: {
      fetchedAt: recent,
      auth: "cache-entry-marker",
      windows: [
        { id: "five_hour", label: "Session", usedPercent: 67, resetsAt: reset, auth: "window-marker" },
      ],
    },
  });

  const accounts = await discoverClaudeOrgs(paseoHome);
  assert.equal(accounts.length, 1);
  assert.equal(accounts[0].label, "Work · Studio");
  assert.match(accounts[0].key, /^[a-f0-9]{64}$/);
  assert.deepEqual(accounts[0].input, { accountId: "studio" });
  const report = await readClaudeUsage(accounts[0].input.accountId, { paseoHome, now });
  assert.equal(report.status, "available");
  assert.equal(report.observedAt, recent);
  assert.deepEqual(report.windows, [
    { id: "five_hour", label: "Session", usedPct: 67, resetsAt: reset, durationSeconds: 18_000 },
  ]);
  assert.ok(report.details.some(({ id, value }) => id === "limited-until" && value === reset));
  assert.doesNotMatch(JSON.stringify({ accounts, report }), /auth|marker/);
});

test("skips disabled orgs and the reserved native Claude login", async (t) => {
  const { paseoHome, state } = await fixture(t);
  await writeJson(state, {
    accounts: [
      { ...extra, id: "disabled", disabled: true },
      { ...extra, id: "claude-main" },
      { ...extra, id: "not-claude", family: "codex" },
      extra,
    ],
  });
  const accounts = await discoverClaudeOrgs(paseoHome);
  assert.deepEqual(accounts.map(({ input }) => input.accountId), [extra.id]);
  await writeJson(state, { accounts: [{ ...extra, disabled: true }] });
  const report = await readClaudeUsage(extra.id, { paseoHome, now });
  assert.equal(report.status, "unavailable");
});

test("marks a two-hour-old agy snapshot as possibly stale and shows when it was captured", async (t) => {
  const { home, snapshot } = await fixture(t);
  await writeJson(snapshot, {
    observedAt: old,
    windows: [{ id: "gemini-5h", label: "Gemini · 5 hours", usedPct: 44, resetsAt: reset }],
  });
  const report = await readAgyUsage({ home, now });
  assert.equal(report.status, "unavailable");
  assert.equal(report.observedAt, old);
  assert.equal(report.problem.detail, `Quota may be stale. Last observed at ${old}.`);
  assert.equal(report.windows, undefined);
});

test("missing caches produce unavailable reports with a reason", async (t) => {
  const { home, paseoHome } = await fixture(t);
  const [account] = await discoverClaudeOrgs(paseoHome);
  const claude = await readClaudeUsage(account.input.accountId, { paseoHome, now });
  assert.equal(claude.status, "unavailable");
  assert.match(claude.problem.detail, /ZeroSub state\.json was not found/);

  const agy = await readAgyUsage({ home, now });
  assert.equal(agy.status, "unavailable");
  assert.match(agy.problem.detail, /No agy quota snapshot found/);
});

test("shows both fresh agy pools and ignores unsupported windows", async (t) => {
  const { home, snapshot } = await fixture(t);
  await writeJson(snapshot, {
    observedAt: recent,
    windows: [
      { id: "gemini-5h", label: "Gemini · 5 hours", usedPct: 44, resetsAt: reset },
      { id: "3p-weekly", label: "Claude/GPT · Weekly", usedPct: 17, resetsAt: null },
      { id: "other", label: "Unsupported", usedPct: 0, resetsAt: null },
    ],
  });
  const report = await readAgyUsage({ home, now });
  assert.equal(report.status, "available");
  assert.equal(report.observedAt, recent);
  assert.deepEqual(report.windows.map(({ id, usedPct, resetsAt }) => [id, usedPct, resetsAt]), [
    ["gemini-5h", 44, reset],
    ["3p-weekly", 17, null],
  ]);
});

test("does not include raw cache errors or malformed JSON in quota reports", async (t) => {
  const { paseoHome, state, usage } = await fixture(t);
  await writeJson(state, { accounts: [extra] });
  await writeJson(usage, { studio: { fetchedAt: recent, error: "private-cache-error" } });
  const read = () => readClaudeUsage(extra.id, { paseoHome, now });
  const failed = await read();
  assert.equal(failed.status, "unavailable");
  assert.doesNotMatch(JSON.stringify(failed), /private-cache-error/);

  await writeFile(usage, "malformed-private-marker{");
  const broken = await read();
  assert.equal(broken.status, "unavailable");
  assert.match(broken.problem.detail, /unreadable or invalid/);
  assert.doesNotMatch(JSON.stringify(broken), /private-marker/);
});
