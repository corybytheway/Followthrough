// Created by Cory McCabe
import * as membershipMode from '../lib/membership-mode';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { compileFunction } from 'node:vm';
import ts from 'typescript';
import { applyAction } from '../lib/actions';
import { normalizeCaptureStatus } from '../lib/capture-status';
import { newAccountWorkspace, normalizeTaskSplitting, type BusyEvent, type Workspace } from '../lib/model';
import { localDay, plan } from '../lib/scheduler';
import { InputError, object, taskInput, text } from '../lib/validation';

const storeSource = ts.transpileModule(
  readFileSync(new URL('../lib/store.ts', import.meta.url), 'utf8'),
  { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 } },
).outputText;

function workspaceStore(workspace: Workspace, race: (attempt: number, stored: Workspace) => boolean = () => false) {
  let stored = structuredClone(workspace);
  let revision = 1;
  let writes = 0;
  const deps: Record<string, unknown> = {
    './model': { normalizeTaskSplitting },
    'cloudflare:workers': {
      env: {
        DB: {
          prepare(sql: string) {
            return { bind(...params: unknown[]) {
              return {
                first: async () => ({ document: JSON.stringify(stored), revision }),
                run: async () => {
                  assert.match(sql, /^UPDATE workspaces/);
                  assert.equal(params[3], revision);
                  if (race(++writes, stored)) {
                    revision++;
                    return { meta: { changes: 0 } };
                  }
                  stored = JSON.parse(String(params[0])) as Workspace;
                  revision++;
                  return { meta: { changes: 1 } };
                },
              };
            } };
          },
        },
      },
    },
    './actions': { applyAction },
    './validation': { InputError, object, text },
    './scheduler': { plan, localDay },
    './membership-mode': membershipMode,
    './capture-status': { normalizeCaptureStatus },
    './calendar-store': { calendarConfig: () => ({}), calendarFlags: async () => ({}) },
    './openai-connection': { hasOpenAIConnection: async () => false },
    './email-connection': { emailCaptureStatus: async () => ({}) },
  };
  const api = {} as Pick<typeof import('../lib/store'), 'mutate' | 'saveCalendarAvailability'>;
  // Load the production D1 store against a deterministic compare-and-swap stub.
  compileFunction(storeSource, ['require', 'exports'])((name: string) => deps[name], api);
  return { ...api, attempts: () => writes };
}

void test('calendar imports advance the revision only for real availability or plan changes', async () => {
  const workspace = newAccountWorkspace();
  const manual: BusyEvent = {
    id: 'manual', source: 'manual', title: 'Manual block',
    start: '2026-12-09T10:00:00Z', end: '2026-12-09T10:30:00Z',
  };
  const google = { ...manual, id: 'google', source: 'google' as const, accountId: 'account' };
  const icloud = { ...manual, id: 'icloud', source: 'icloud' as const };
  workspace.busy = [manual, google, icloud];
  const store = workspaceStore(workspace);
  const unchanged = await store.saveCalendarAvailability('owner', [icloud, google]);
  assert.equal(unchanged.revision, 1);
  assert.equal(store.attempts(), 0);
  const moved = { ...google, end: '2026-12-09T11:00:00Z' };
  const changed = await store.saveCalendarAvailability('owner', [icloud, moved]);
  assert.equal(changed.revision, 2);
  assert.equal(store.attempts(), 1);
  assert.deepEqual(changed.workspace.busy, [manual, icloud, moved]);
  assert.equal((await store.saveCalendarAvailability('owner', [moved, icloud])).revision, 2);

  workspace.tasks.push(taskInput({ title: 'Task to schedule' }, workspace));
  const unscheduled = workspaceStore(workspace);
  const planned = await unscheduled.saveCalendarAvailability('owner', [google, icloud]);
  assert.equal(planned.revision, 2);
  assert.ok(planned.workspace.blocks.length > 0);
});

void test('storage contention retries safe saves against the latest workspace', async () => {
  const workspace = newAccountWorkspace();
  const task = taskInput({ title: 'Original title' }, workspace);
  workspace.tasks = [task, taskInput({ title: 'Independent task' }, workspace)];
  const store = workspaceStore(workspace, (attempt, current) => {
    if (attempt !== 1) return false;
    current.tasks[1].notes = 'Changed on another device';
    current.tasks[1].updatedAt = 'remote';
    return true;
  });
  const patch = {
    action: 'update_task', id: task.id, requestId: 'title-change',
    task: { title: 'Saved title', expectedUpdatedAt: task.updatedAt },
  };
  const saved = await store.mutate('owner', patch);
  assert.equal(store.attempts(), 2);
  assert.equal(saved.state.tasks[0].title, 'Saved title');
  assert.equal(saved.state.tasks[1].notes, 'Changed on another device');
  assert.deepEqual(saved.state.recentRequests, [patch.requestId]);
  const duplicate = await store.mutate('owner', patch);
  assert.equal(duplicate.result.duplicate, true);
  assert.equal(store.attempts(), 2);
  const busy = workspaceStore(workspace, () => true);
  await assert.rejects(busy.mutate('owner', patch), { status: 503 });
  assert.equal(busy.attempts(), 4);
  const strict = workspaceStore(workspace, () => true);
  await assert.rejects(strict.mutate('owner', { ...patch, revision: 1 }), { status: 409 });
  assert.equal(strict.attempts(), 1);
  const competing = workspaceStore(workspace, (_attempt, current) => {
    current.tasks[0].title = 'Competing title';
    current.tasks[0].updatedAt = 'remote';
    return true;
  });
  await assert.rejects(competing.mutate('owner', patch), { code: 'task_edit_conflict' });
  assert.equal(competing.attempts(), 1);
});

void test('stale task editor patches preserve other fields and acknowledge matching edits', () => {
  const workspace = newAccountWorkspace();
  const original = taskInput({ title: 'Original title', notes: 'Original notes' }, workspace);
  const remote = { ...original, title: 'A different title', updatedAt: 'remote' };
  workspace.tasks = [remote];
  const change = {
    action: 'update_task', id: original.id,
    task: { notes: 'Updated notes', expectedUpdatedAt: original.updatedAt, expectedFields: { notes: original.notes, status: original.status } },
  };

  const merged = applyAction(workspace, change).workspace;
  assert.equal(merged.tasks[0].title, remote.title);
  assert.equal(merged.tasks[0].notes, 'Updated notes');
  const converged = applyAction(merged, change).workspace;
  assert.equal(converged.tasks[0].updatedAt, merged.tasks[0].updatedAt);

  const conflict = { status: 409, code: 'task_edit_conflict' };
  assert.throws(() => applyAction({
    ...workspace, tasks: [{ ...remote, notes: 'Other notes' }],
  }, change), conflict);
  assert.throws(() => applyAction({
    ...workspace, tasks: [{ ...remote, status: 'done' }],
  }, change), conflict);
  assert.throws(() => applyAction({
    ...workspace, tasks: [{ ...remote, status: 'archived', deletedAt: 'remote' }],
  }, change), conflict);
  assert.throws(() => applyAction(workspace, {
    ...change, task: { ...change.task, expectedFields: undefined },
  }), conflict);
});

void test('remote duration and status changes protect edits to related fields', () => {
  const workspace = newAccountWorkspace();
  const original = taskInput({ title: 'Task', estimateMinutes: 120 }, workspace);
  const remote = { ...original, remainingMinutes: 15, updatedAt: 'remote' };
  workspace.tasks = [remote];
  const edit = {
    action: 'update_task', id: original.id,
    task: { estimateMinutes: 240, expectedUpdatedAt: original.updatedAt, expectedFields: original },
  };
  assert.throws(() => applyAction(workspace, edit), { code: 'task_edit_conflict' });
  const merged = applyAction({ ...workspace, tasks: [{ ...original, updatedAt: 'remote' }] }, edit).workspace;
  assert.equal(merged.tasks[0].estimateMinutes, 240);
  assert.equal(merged.tasks[0].remainingMinutes, 240);
});

void test('a log retry is credited once and a stale estimate cannot replace its progress', async () => {
  const w = newAccountWorkspace();
  const original = taskInput({ title: 'Review', estimateMinutes: 120 }, w);
  original.updatedAt = 'opening-version';
  w.tasks = [original];
  const store = workspaceStore(w);
  const log = {
    requestId: 'confirmed-log', action: 'update_task', id: original.id,
    task: { loggedMinutes: 30, expectedUpdatedAt: original.updatedAt, expectedFields: original },
  };
  const first = await store.mutate('owner', log);
  const retry = await store.mutate('owner', log);
  assert.equal(retry.result.duplicate, true);
  assert.equal(store.attempts(), 1);
  assert.equal(retry.state.tasks[0].loggedMinutes, 30);
  assert.equal(retry.state.tasks[0].remainingMinutes, 90);
  const correction = {
    requestId: 'correction', action: 'update_task', id: original.id,
    task: { estimateMinutes: 60, expectedUpdatedAt: original.updatedAt, expectedFields: original },
  };
  await assert.rejects(store.mutate('owner', correction), { code: 'task_edit_conflict' });
  const reviewed = first.state.tasks[0];
  const saved = await store.mutate('owner', {
    ...correction, task: { estimateMinutes: 60, expectedUpdatedAt: reviewed.updatedAt, expectedFields: reviewed },
  });
  assert.equal(saved.state.tasks[0].loggedMinutes, 30);
  assert.equal(saved.state.tasks[0].remainingMinutes, 30);
  assert.equal(saved.state.blocks.reduce((sum, b) => sum + (Date.parse(b.end) - Date.parse(b.start)) / 60000, 0), 30);
});
