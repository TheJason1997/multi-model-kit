import assert from "node:assert/strict";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import contribute from "../index.server.ts";

const instruction = "You are a ZeroSub fork of a multi-model-kit lead. Before any other work, follow the 'ZeroSub fork self-claim' section of the task-handoff skill: read .handoff.md, verify, claim, then continue. If any check fails, do not edit files; tell the user.";

const guard = "If the session you were forked from carries multi-model-kit labels (mmk.role) and is not the lead, do not edit files: tell the lead named in its mmk.lead label that a fork candidate exists and wait for the lead to register you and say continue. If it has no mmk labels, ignore this note.";
const guardedOnly = (request) => ({ ...request, config: { ...request.config, systemPrompt: `Existing instructions\n\n${guard}` } });

async function fixture(t) {
  const root = await mkdtemp(join(tmpdir(), "mmk-fork-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  let handler;
  const remove = () => {};
  assert.equal(contribute({
    addHook(name, callback) {
      assert.equal(name, "agent.create.before");
      handler = callback;
      return remove;
    },
  }), remove);

  const request = {
    config: {
      cwd: join(root, "subdir"),
      provider: "codex",
      modeId: "auto",
      title: "Task (continued on ChatGPT)",
      systemPrompt: "Existing instructions",
    },
    metadata: { "zerosub.handoff-account": "account-id", other: true },
    workspaceId: "workspace-id",
  };
  const apply = (input = request, { modes = [{ id: "auto" }, { id: "auto-review" }], refresh } = {}) => handler({ request: input }, {
    paseo: {
      providers: { listModes: async () => ({ modes }) },
      workspaces: {
        ref(id) {
          assert.equal(id, "workspace-id");
          return { refresh: refresh ?? (async () => ({ workspaceDirectory: root })) };
        },
      },
    },
  });
  return { root, request, apply };
}

test("a ZeroSub Codex fork with a root handoff gets the mode and appended instructions", async (t) => {
  const { root, request, apply } = await fixture(t);
  await writeFile(join(root, ".handoff.md"), "");
  const original = structuredClone(request);
  assert.deepEqual(await apply(), {
    ...request,
    config: { ...request.config, modeId: "auto-review", systemPrompt: `Existing instructions\n\n${guard}\n\n${instruction}` },
  });
  assert.deepEqual(request, original);
  const { systemPrompt, ...config } = request.config;
  assert.equal((await apply({ ...request, config })).config.systemPrompt, `${guard}\n\n${instruction}`);
});

test("a missing root handoff only adds the subtask guard even when its cwd has one", async (t) => {
  const { request, apply } = await fixture(t);
  await mkdir(request.config.cwd);
  await writeFile(join(request.config.cwd, ".handoff.md"), "");
  assert.deepEqual(await apply(), guardedOnly(request));
});

test("the hook preserves Full Access only when ZeroSub requested it", async (t) => {
  const { root, request, apply } = await fixture(t);
  await writeFile(join(root, ".handoff.md"), "");
  const modes = [{ id: "auto-review" }, { id: "full-access" }];
  const fullAccess = { ...request, config: { ...request.config, modeId: "full-access" } };
  const result = await apply(fullAccess, { modes });
  assert.equal(result.config.modeId, "full-access");
  assert.ok(result.config.systemPrompt.endsWith(instruction));
  assert.equal((await apply(request, { modes })).config.modeId, "auto-review");
  assert.deepEqual(await apply(request, { modes: [{ id: "full-access" }] }), guardedOnly(request));
});

test("an ordinary session, same-provider continuation or non-Codex target stays unchanged", async (t) => {
  const { root, request, apply } = await fixture(t);
  await writeFile(join(root, ".handoff.md"), "");
  assert.equal(await apply({ ...request, metadata: {} }), undefined);
  assert.equal(await apply({ ...request, config: { ...request.config, title: "Task (continued)" } }), undefined);
  assert.equal(await apply({ ...request, config: { ...request.config, provider: "claude" } }), undefined);
});

test("no auto-review mode or a failing workspace lookup only adds the subtask guard", async (t) => {
  const { root, request, apply } = await fixture(t);
  await writeFile(join(root, ".handoff.md"), "");
  assert.deepEqual(await apply(undefined, { modes: [{ id: "auto" }] }), guardedOnly(request));
  assert.deepEqual(await apply(undefined, { refresh: async () => { throw new Error("daemon gone"); } }), guardedOnly(request));
});
