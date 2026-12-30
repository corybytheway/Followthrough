// Created by Cory McCabe
import * as modes from '../lib/membership-mode';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync, type SQLInputValue } from 'node:sqlite';
import test from 'node:test';
import { compileFunction } from 'node:vm';
import ts from 'typescript';
import * as actions from '../lib/actions';
import * as captureStatus from '../lib/capture-status';
import { readMembership } from '../lib/membership';
import * as model from '../lib/model';
import * as scheduler from '../lib/scheduler';
import type * as Store from '../lib/store';
import * as validation from '../lib/validation';

const config = {
  FT_SUPABASE_URL: 'https://example.supabase.co',
  FT_SUPABASE_SECRET_KEY: 'sb_secret_test',
};
const start = '2026-12-01T00:00:00.000Z';
const end = '2026-12-31T00:00:00.000Z';
function row(status: string, overrides = {}) {
  return {
    status,
    plan: null,
    paidThrough: null,
    trialStartedAt: status === 'eligible' ? null : start,
    trialEndsAt: status === 'eligible' ? null : end,
    aiCapturesUsed: 0,
    aiCapturesPerWeek: 7,
    handoffsUsed: 0,
    ...overrides,
  };
}

void test('only a trusted owner, workspace time zone and saved timestamp reach Supabase', async () => {
  const trial = await readMembership(
    config,
    'owner',
    'America/Chicago',
    start,
    async (url, init) => {
      assert.ok(url instanceof URL);
      assert.equal(
        url.href,
        config.FT_SUPABASE_URL + '/rest/v1/rpc/followthrough_membership',
      );
      assert.equal(init?.method, 'POST');
      assert.equal(init?.redirect, 'manual');
      const headers = new Headers(init?.headers);
      assert.equal(headers.get('apikey'), config.FT_SUPABASE_SECRET_KEY);
      assert.equal(headers.get('authorization'), null);
      assert.ok(typeof init?.body === 'string');
      assert.deepEqual(JSON.parse(init.body), {
        p_owner_id: 'owner',
        p_time_zone: 'America/Chicago',
        p_first_capture_at: start,
      });
      return Response.json(
        row('trial', { owner_id: 'private', app_account_token: 'secret' }),
      );
    },
  );
  assert.equal(trial?.hasPro, true);
  assert.equal(trial?.trialEndsAt, end);
  assert.equal(trial?.freeUsage, null);
  assert.equal(trial?.features.emailForwarding, true);
  assert.doesNotMatch(JSON.stringify(trial), /private|secret/);
});

void test('subscription, grace, lifetime and day 31 produce consistent permissions', async () => {
  const lookup = (data: unknown) =>
    readMembership(config, 'owner', 'UTC', undefined, async () =>
      Response.json(data),
    );
  for (const data of [
    row('grace', { plan: 'annual', paidThrough: end }),
    row('paid', { plan: 'monthly', paidThrough: end }),
    row('paid', { plan: 'lifetime' }),
  ]) {
    const access = await lookup(data);
    assert.equal(access?.hasPro, true);
    assert.equal(access?.features.controlCenterWidgets, true);
  }
  const free = await lookup(
    row('free', { aiCapturesUsed: 6, handoffsUsed: 1 }),
  );
  assert.equal(free?.hasPro, false);
  assert.equal(free?.features.lockScreenWidgets, false);
  assert.deepEqual(free?.freeUsage, {
    aiCapturesThisWeek: { used: 6, limit: 7 },
    handoffsToday: { used: 1, limit: 1 },
  });
  assert.equal(await lookup(null), null);
  await assert.rejects(lookup(row('paid')));
  await assert.rejects(lookup(row('trial', { trialEndsAt: null })));
  await assert.rejects(lookup(row('free', { aiCapturesUsed: 8 })));
  await assert.rejects(lookup(row('free', { aiCapturesPerWeek: undefined })));
  await assert.rejects(lookup(row('free', { handoffsUsed: 2 })));
  await assert.rejects(lookup(row('unknown')));
});

void test('invalid credentials, redirects and malformed endpoints never forward secrets', async () => {
  let attempts = 0;
  const redirect = async () => {
    attempts++;
    return Response.redirect('https://elsewhere.example/', 307);
  };
  for (const wrong of [
    { FT_SUPABASE_URL: 'http://example.com' },
    { FT_SUPABASE_URL: 'https://example.com/extra' },
    { FT_SUPABASE_SECRET_KEY: 'sb_publishable_test' },
  ])
    await assert.rejects(
      readMembership({ ...config, ...wrong }, 'a', 'UTC', undefined, redirect),
    );
  assert.equal(attempts, 0);
  await assert.rejects(readMembership(config, 'a', 'UTC', undefined, redirect));
  assert.equal(attempts, 1);
});

// Exercise the production store, action validation and SQL write order using
// SQLite for D1. Only peripheral services and the RPC transport are replaced.
const storeSource = ts.transpileModule(
  readFileSync(new URL('../lib/store.ts', import.meta.url), 'utf8'),
  {
    compilerOptions: {
      target: ts.ScriptTarget.ES2022,
      module: ts.ModuleKind.CommonJS,
    },
  },
).outputText;

function fixture() {
  const db = new DatabaseSync(':memory:');
  db.exec(
    'CREATE TABLE workspaces(owner_id TEXT PRIMARY KEY, revision INTEGER, document TEXT, updated_at TEXT)',
  );
  const calls: Array<{ owner: string; at?: string }> = [];
  const state = { outage: false, conflict: false };
  const env = {
    FT_MEMBERSHIP_ENABLED: 'true',
    DB: {
      prepare: (sql: string) => ({
        bind: (...values: SQLInputValue[]) => ({
          first: async () => db.prepare(sql).get(...values),
          run: async () => ({
            meta: {
              changes: state.conflict
                ? 0
                : db.prepare(sql).run(...values).changes,
            },
          }),
        }),
      }),
    },
  };
  const stored = (owner: string) => {
    const record = db
      .prepare('SELECT document FROM workspaces WHERE owner_id = ?')
      .get(owner);
    return record && (JSON.parse(String(record.document)) as model.Workspace);
  };
  const deps: Record<string, unknown> = {
    'cloudflare:workers': { env },
    './model': model,
    './membership-mode': modes,
    './actions': actions,
    './validation': validation,
    './capture-status': captureStatus,
    './scheduler': scheduler,
    './calendar-store': {
      calendarConfig: () => ({}),
      calendarFlags: async () => ({}),
    },
    './openai-connection': { hasOpenAIConnection: async () => false },
    './email-connection': {
      emailCaptureStatus: async () => ({ connected: false }),
    },
    './membership': {
      readMembership: async (
        _env: unknown,
        owner: string,
        _zone: string,
        at?: string,
        _request?: typeof fetch,
        mode = 'Production',
      ) => {
        calls.push({ owner, at });
        if (state.outage) throw new Error('unavailable');
        assert.equal(
          mode === 'Sandbox'
            ? stored(owner)?.firstSandboxCaptureAt
            : stored(owner)?.firstTrialCaptureAt,
          at,
        );
        return readMembership(config, owner, 'UTC', at, async () =>
          Response.json(
            at
              ? row('trial', {
                  trialStartedAt: at,
                  trialEndsAt: new Date(
                    Date.parse(at) + 720 * 3600000,
                  ).toISOString(),
                })
              : row('eligible'),
          ),
        );
      },
    },
  };
  const store = {} as typeof Store;
  compileFunction(storeSource, ['require', 'exports'])(
    (name: string) => deps[name],
    store,
  );
  return { store, calls, state, env, stored, db };
}
const manual = {
  action: 'create_task',
  requestId: 'r1',
  task: { title: 'First task' },
};
const captureId = 'capture_' + 'a'.repeat(64);

void test('rollout gives existing owners a fresh trial only on a new successful capture', async (t) => {
  const { store, calls, state, env, stored, db } = fixture();
  t.after(() => db.close());
  env.FT_MEMBERSHIP_ENABLED = 'false';
  const before = await store.mutate('mine', {
    action: 'capture_task',
    captureId,
    requestId: 'old',
    task: manual.task,
  });
  assert.equal('membership' in before.state, false);
  assert.equal(stored('mine')?.firstTrialCaptureAt, undefined);
  assert.equal(calls.length, 0);
  env.FT_MEMBERSHIP_ENABLED = 'true';
  assert.equal((await store.snapshot('mine')).membership?.status, 'eligible');
  await store.mutate('mine', { action: 'replan', requestId: 'replan' });
  await store.mutate('mine', {
    action: 'capture_task',
    captureId,
    requestId: 'resend',
    task: manual.task,
  });
  await assert.rejects(store.mutate('mine', { ...manual, task: {} }));
  assert.ok(calls.every(({ at }) => at === undefined));
  const count = calls.length;
  state.conflict = true;
  await assert.rejects(store.mutate('mine', { ...manual, revision: 3 }), {
    status: 409,
  });
  assert.equal(calls.length, count);
  assert.equal(stored('mine')?.firstTrialCaptureAt, undefined);
  state.conflict = false;
  const first = await store.mutate('mine', {
    ...manual,
    ownerId: 'attacker',
    firstTrialCaptureAt: start,
    membership: { status: 'paid' },
  });
  const at = stored('mine')?.firstTrialCaptureAt;
  assert.ok(at);
  assert.notEqual(at, start);
  assert.equal(first.state.membership?.trialStartedAt, at);
  assert.equal('firstTrialCaptureAt' in first.state, false);
  assert.equal(first.state.tasks.length, 2);
  assert.equal((await store.mutate('mine', manual)).result.duplicate, true);
  assert.equal(
    (await store.mutate('mine', { ...manual, requestId: 'r2' })).state
      .membership?.trialStartedAt,
    at,
  );
  assert.equal((await store.snapshot('mine')).membership?.trialStartedAt, at);
  assert.ok(calls.slice(count).every((c) => c.owner === 'mine' && c.at === at));
  assert.equal((await store.snapshot('other')).membership?.status, 'eligible');
});

for (const action of ['capture_task', 'capture_tasks', 'capture_email_tasks']) {
  void test(
    action + ' survives an outage and reconciles from its committed timestamp',
    async (t) => {
      const { store, state, stored, db } = fixture();
      t.after(() => db.close());
      state.outage = true;
      const task = { captureId, task: manual.task };
      const saved = await store.mutate('mine', {
        action,
        requestId: 'save',
        ...task,
        captureGroupId: captureId,
        captures: [task],
      });
      assert.equal(saved.state.tasks.length, 1);
      assert.equal(saved.state.membership, null);
      const at = stored('mine')?.firstTrialCaptureAt;
      assert.ok(at);
      state.outage = false;
      const recovered = await store.snapshot('mine');
      assert.equal(recovered.membership?.trialStartedAt, at);
      assert.equal(recovered.revision, saved.state.revision);
      assert.deepEqual(recovered.tasks, saved.state.tasks);
    },
  );
}

void test('a beta capture only starts the isolated trial and stored markers stay private after switching off', async (t) => {
  const { store, env, stored, db } = fixture();
  t.after(() => db.close());
  Object.assign(env, {
    FT_APP_STORE_ENVIRONMENT: 'Sandbox',
    FT_TESTFLIGHT_MEMBERSHIPS: 'true',
    FT_MEMBERSHIP_ENABLED: 'false',
  });
  db.exec(
    "CREATE TABLE testflight_memberships(owner_id TEXT,expires_at INTEGER); INSERT INTO testflight_memberships VALUES ('mine',9999999999999)",
  );
  assert.equal((await store.snapshot('other')).membership, undefined);
  const { state } = await store.mutate('mine', {
    ...manual,
    firstSandboxCaptureAt: start,
  });
  assert.ok(stored('mine')?.firstSandboxCaptureAt);
  assert.notEqual(stored('mine')?.firstSandboxCaptureAt, start);
  assert.equal(stored('mine')?.firstTrialCaptureAt, undefined);
  assert.equal('firstSandboxCaptureAt' in state, false);
  assert.equal(state.membership?.status, 'trial');
  Object.assign(env, { FT_TESTFLIGHT_MEMBERSHIPS: 'false' });
  const after = await store.snapshot('mine');
  assert.equal('firstSandboxCaptureAt' in after, false);
  assert.equal('membership' in after, false);
  env.FT_MEMBERSHIP_ENABLED = 'true';
  assert.equal((await store.snapshot('mine')).membership?.status, 'eligible');
});
