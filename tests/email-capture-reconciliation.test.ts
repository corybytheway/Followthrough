// Created by Cory McCabe
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync, type SQLInputValue } from 'node:sqlite';
import ts from 'typescript';
import * as actions from '../lib/actions';
import * as model from '../lib/model';
import * as validation from '../lib/validation';
import * as scheduler from '../lib/scheduler';
import * as captureStatus from '../lib/capture-status';
import { prepareCaptureDrafts, type CaptureContext } from '../lib/capture-pipeline';
import { emailTaskSource } from '../lib/email-capture';
import * as reconciliation from '../lib/email-task-reconciliation';
import type * as Store from '../lib/store';
import type * as SaveCapture from '../lib/save-capture';

// Reduced from the workbook reply behind Spark 84786. Addresses and older
// correspondence are omitted; this fixture captures the ongoing commitment.
const EMAIL = emailTaskSource({
  from: 'Cory <cory@example.com>',
  subject: 'Re: Plan Your Year Workbook',
  text: `Hey Chloe,
Yes, I should be able to have those sent over to you by Friday! I'll keep you updated and send you a link when it's uploaded to Google Drive.

On October 28, Chloe wrote:
> Are you able to get us the new edits by Friday?
> On October 22, Chloe wrote:
>> Cover: Make 2027 white like YOUR instead of pink.
>> Page 2: Use less color variation and one font size.`,
});
const GROUP = 'capture_' + 'a'.repeat(64);

function draft(existingTaskId: string | null = 'workbook') {
  return {
    existingTaskId,
    title: 'Apply Plan Your Year workbook edits', projectId: 'blanc',
    steps: ['Make the 2027 cover text white', 'Simplify page 2 colors & font size', 'Upload the revised workbook to Google Drive', 'Send Chloe the workbook link'],
    estimateMinutes: 120, priority: 'high', dueDate: '2026-10-30',
    notBefore: null, notes: 'Deliver the cover and page 2 revisions by Friday.',
    rationale: 'Continue the existing workbook deliverable.', blockedByTaskIndexes: [],
  };
}

function load<T>(file: string, dependencies: Record<string, unknown>): T {
  const output = ts.transpileModule(readFileSync(new URL(file, import.meta.url), 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 },
  }).outputText;
  const exports = {};
  // eslint-disable-next-line no-implied-eval
  new Function('require', 'exports', output)((name: string) => {
    assert.ok(name in dependencies, `Unexpected dependency: ${name}`);
    return dependencies[name];
  }, exports);
  return exports as T;
}

function fixture() {
  const database = new DatabaseSync(':memory:');
  database.exec('CREATE TABLE workspaces (owner_id TEXT PRIMARY KEY, revision INTEGER, document TEXT, updated_at TEXT)');
  class Query {
    constructor(readonly sql: string, readonly values: SQLInputValue[] = []) {}
    bind(...values: SQLInputValue[]) { return new Query(this.sql, values); }
    async first() { return database.prepare(this.sql).get(...this.values) ?? null; }
    async run() { return { meta: { changes: Number(database.prepare(this.sql).run(...this.values).changes) } }; }
  }
  const workspace = model.newAccountWorkspace();
  workspace.settings.timeZone = 'America/Los_Angeles';
  workspace.projects.push({ id: 'blanc', name: 'Blanc Media', aliases: [], description: '', color: '#4465ff' });
  const task = validation.taskInput({
    title: 'Fix Plan Your Year workbook', projectId: 'blanc',
    notes: 'Preserve the fillable PDF fields.', source: 'Plan Your Year workbook: cover and page 2 design revisions.',
    steps: [{ title: 'Locate the workbook source', done: true }, { title: 'Make the 2027 cover text white', done: false }],
    estimateMinutes: 480, remainingMinutes: 180, priority: 'top',
    dueDate: '2026-10-19', notBefore: '2026-10-10', splittable: false,
  }, workspace);
  task.id = 'workbook';
  task.behavior = { lastProgressAt: '2026-10-28T23:00:00Z' };
  task.provenance = { suggestionId: 'c'.repeat(64), kind: 'workflow' };
  workspace.tasks.push(task);
  const owner = 'test-owner';
  const put = (state: model.Workspace) => database.prepare('INSERT INTO workspaces VALUES (?, 1, ?, ?) ON CONFLICT(owner_id) DO UPDATE SET document = excluded.document, revision = revision + 1').run(owner, JSON.stringify(state), new Date().toISOString());
  put(workspace);
  const store = load<typeof Store>('../lib/store.ts', {
    'cloudflare:workers': { env: { DB: { prepare: (sql: string) => new Query(sql) } } },
    './model': model, './actions': actions, './scheduler': scheduler, './validation': validation,
    './capture-status': captureStatus,
    './calendar-store': { calendarConfig: () => ({}), calendarFlags: async () => ({}) },
    './openai-connection': { hasOpenAIConnection: async () => false },
    './email-connection': { emailCaptureStatus: async () => false },
  });
  const save = load<typeof SaveCapture>('../lib/save-capture.ts', {
    './openai-connection': { openAIConnection: async () => ({ key: 'test-key' }) },
    './capture-pipeline': { prepareCaptureDrafts: (source: string, state: model.Workspace, key?: string, configuredModel?: string, _owner?: string, context?: CaptureContext) => prepareCaptureDrafts(source, state, key, configuredModel, undefined, context) },
    './store': store,
    './shortcut-capture': { tokenHash: async (value: string) => (await import('node:crypto')).createHash('sha256').update(value).digest('hex') },
    './validation': validation,
    './email-task-reconciliation': reconciliation,
  });
  const context = { email: { subject: 'Re: Plan Your Year Workbook', from: 'cory@example.com', body: EMAIL, recipients: ['tasks@example.com'], inboundAddress: 'tasks@example.com' } };
  return { database, task, put, store, owner, save: (group = GROUP, email = true) => save.saveNaturalLanguageCapture(owner, EMAIL, group, email ? context : undefined) };
}

function respond(tasks: unknown[]) {
  return Response.json({ status: 'completed', output: [{ content: [{ type: 'output_text', text: JSON.stringify({ tasks }) }] }] });
}

void test('the workbook reply updates one unfinished task and replay never creates tasks or checklist entries', async (t) => {
  t.mock.method(Date, 'now', () => Date.parse('2026-10-29T14:17:00Z'));
  let request = { input: '', instructions: '' };
  const fetch = t.mock.method(globalThis, 'fetch', async (_url: unknown, init?: RequestInit) => {
    request = JSON.parse(init!.body as string);
    return respond([draft()]);
  });
  const f = fixture();
  try {
    const result = await f.save();
    const saved = (await f.store.readWorkspace(f.owner)).workspace;
    assert.equal(saved.tasks.length, 1);
    const updated = saved.tasks[0];
    assert.equal(updated.id, f.task.id);
    assert.equal(updated.title, f.task.title);
    assert.equal(updated.dueDate, '2026-10-30');
    assert.deepEqual(updated.steps.slice(0, 2), f.task.steps);
    assert.equal(updated.steps.length, 5);
    for (const field of ['source', 'createdAt', 'estimateMinutes', 'remainingMinutes', 'priority', 'status', 'notBefore', 'splittable', 'behavior', 'blockers', 'provenance'] as const)
      assert.deepEqual(updated[field], f.task[field], field);
    assert.ok(updated.notes.includes(f.task.notes));
    assert.equal(updated.emailUpdates?.[0].source, EMAIL);
    assert.deepEqual(result.updatedTaskIds, [f.task.id]);
    assert.equal(result.duplicate, false);
    assert.equal(JSON.parse(request.input).existingTasks[0].id, f.task.id);
    assert.match(request.instructions, /uploading.*checklist/i);

    // The ordinary request cache is bounded; the email association must last.
    saved.recentRequests = [];
    f.put(saved);
    const retry = await f.save();
    assert.equal(retry.duplicate, true);
    assert.deepEqual(retry.updatedTaskIds, [f.task.id]);
    assert.deepEqual((await f.store.readWorkspace(f.owner)).workspace.tasks, saved.tasks);
    assert.equal(fetch.mock.callCount(), 1);

    await f.save('capture_' + 'b'.repeat(64));
    const forwarded = (await f.store.readWorkspace(f.owner)).workspace.tasks;
    assert.equal(forwarded.length, 1);
    assert.deepEqual(forwarded[0].steps, saved.tasks[0].steps);
  } finally { f.database.close(); }
});

void test('email-looking text from a capture-only surface cannot opt into updating existing tasks', async (t) => {
  t.mock.method(globalThis, 'fetch', async (_url: unknown, init?: RequestInit) => {
    assert.equal(JSON.parse(JSON.parse(init!.body as string).input).existingTasks, undefined);
    return respond([draft()]);
  });
  const f = fixture();
  try {
    const before = (await f.store.readWorkspace(f.owner)).workspace.tasks[0];
    await f.save(GROUP, false);
    const saved = (await f.store.readWorkspace(f.owner)).workspace;
    assert.deepEqual(saved.tasks[0], before);
    assert.equal(saved.tasks.length, 2);
  } finally { f.database.close(); }
});

void test('three email stages targeting the same outcome become one task with checklist steps', async (t) => {
  t.mock.method(globalThis, 'fetch', async () => respond([
    { ...draft(), steps: ['Simplify page 2 colors & font size'] },
    { ...draft(), title: 'Upload the workbook', steps: ['Upload the revised workbook to Google Drive'], blockedByTaskIndexes: [0] },
    { ...draft(), title: 'Send Chloe the workbook link', steps: ['Send Chloe the workbook link'], blockedByTaskIndexes: [1] },
  ]));
  const f = fixture();
  try {
    const result = await f.save();
    assert.equal(result.tasks.length, 1);
    assert.deepEqual(result.updatedTaskIds, ['workbook']);
    assert.deepEqual(result.tasks[0].blockers, []);
    assert.equal(result.tasks[0].steps.length, 5);
    assert.equal((await f.store.readWorkspace(f.owner)).workspace.tasks.length, 1);
  } finally { f.database.close(); }
});

void test('a mixed reply keeps the existing split preference and replays the same linked tasks', async (t) => {
  const fetch = t.mock.method(globalThis, 'fetch', async () => respond([
    draft(),
    {
      ...draft(null),
      title: 'Prepare an invoice',
      notes: '',
      steps: ['Confirm the final amount'],
      blockedByTaskIndexes: [0],
    },
  ]));
  const f = fixture();
  try {
    const first = await f.save();
    assert.equal(first.tasks.length, 2);
    const [updated, created] = first.tasks;
    assert.equal(updated.id, f.task.id);
    assert.equal(updated.splitPreference, 'single');
    assert.deepEqual(created.blockers, [updated.id]);
    assert.deepEqual(first.updatedTaskIds, [updated.id]);

    const saved = (await f.store.readWorkspace(f.owner)).workspace;
    saved.recentRequests = [];
    f.put(saved);
    const replay = await f.save();
    assert.equal(replay.duplicate, true);
    assert.deepEqual(replay.tasks, first.tasks);
    assert.deepEqual(replay.updatedTaskIds, first.updatedTaskIds);
    assert.equal((await f.store.readWorkspace(f.owner)).workspace.tasks.length, 2);
    assert.equal(fetch.mock.callCount(), 1);
  } finally {
    f.database.close();
  }
});

void test('project routing cannot move an existing match to a different project', async (t) => {
  const f = fixture();
  t.mock.method(globalThis, 'fetch', async () => respond([draft()]));
  try {
    const current = (await f.store.readWorkspace(f.owner)).workspace;
    current.projects.push({ id: 'studio', name: 'Studio', aliases: [], description: '', color: '#4465ff' });
    const subject = 'Studio workbook';
    await assert.rejects(
      prepareCaptureDrafts(EMAIL, current, 'test-key', undefined, undefined, {
        email: { subject, body: EMAIL, from: 'a@example.com', recipients: [], inboundAddress: 'tasks@example.com' },
      }),
      /project does not match the existing task/,
    );
  } finally {
    f.database.close();
  }
});

void test('a different document in the same email subject remains a separate outcome', async (t) => {
  let sawScope = false;
  t.mock.method(globalThis, 'fetch', async (_url: unknown, init?: RequestInit) => {
    const request = JSON.parse(init!.body as string);
    const candidate = JSON.parse(request.input).existingTasks[0];
    sawScope = candidate.source.includes('Focus Course') && candidate.notes.includes('page 120');
    return respond([draft(null)]);
  });
  const f = fixture();
  try {
    const state = (await f.store.readWorkspace(f.owner)).workspace;
    state.tasks[0].source = 'Email subject: Re: Plan Your Year Workbook\n\nFix the separate Focus Course workbook.';
    state.tasks[0].notes = 'Repair core values and fonts on page 120 of the Focus Course workbook.';
    f.put(state);
    const result = await f.save();
    const saved = (await f.store.readWorkspace(f.owner)).workspace;
    assert.ok(sawScope);
    assert.equal(saved.tasks.length, 2);
    assert.deepEqual(saved.tasks[0], state.tasks[0]);
    assert.deepEqual(result.updatedTaskIds, []);
    assert.equal(result.tasks[0].steps.length, 4);
  } finally { f.database.close(); }
});

void test('unavailable or invalid email interpretations do not save a fallback duplicate', async (t) => {
  let response: unknown[] | null = null;
  t.mock.method(globalThis, 'fetch', async () => response ? respond(response) : Response.json({}, { status: 503 }));
  const f = fixture();
  try {
    const before = (await f.store.readWorkspace(f.owner)).workspace;
    for (const invalid of [null, [draft('missing-task')], [{ ...draft(), projectId: null }]]) {
      response = invalid;
      await assert.rejects(f.save());
      assert.deepEqual((await f.store.readWorkspace(f.owner)).workspace, before);
    }
  } finally { f.database.close(); }
});

void test('email updates reject completed, archived, trashed, or cross-project targets atomically', () => {
  for (const change of [{ status: 'done' }, { status: 'archived' }, { deletedAt: '2026-10-28T12:00:00Z' }, { projectId: null }]) {
    const state = model.newAccountWorkspace();
    state.projects.push({ id: 'blanc', name: 'Blanc Media', aliases: [], description: '', color: '#4465ff' });
    const target = validation.taskInput({ title: 'Fix the workbook', ...change }, state);
    target.id = 'workbook';
    state.tasks.push(target);
    const before = structuredClone(state);
    assert.throws(() => actions.applyAction(state, {
      action: 'capture_email_tasks', captureGroupId: GROUP,
      captures: [{ captureId: GROUP, task: { ...draft(), source: EMAIL } }],
    }), (error: unknown) => error instanceof validation.InputError && error.status === 409);
    assert.deepEqual(state, before);
  }
});

void test('a concurrent progress edit triggers reinterpretation against the latest workspace', async (t) => {
  const f = fixture();
  let calls = 0;
  t.mock.method(globalThis, 'fetch', async (_url: unknown, init?: RequestInit) => {
    calls++;
    if (calls === 1) {
      const latest = (await f.store.readWorkspace(f.owner)).workspace;
      latest.tasks[0].remainingMinutes = 75;
      latest.tasks[0].steps[1].done = true;
      latest.tasks[0].notes = 'A concurrent user edit must survive.';
      f.put(latest);
    } else {
      const candidate = JSON.parse(JSON.parse(init!.body as string).input).existingTasks[0];
      assert.equal(candidate.steps[1].done, true);
      assert.match(candidate.notes, /concurrent user edit/);
    }
    return respond([draft()]);
  });
  try {
    await f.save();
    const saved = (await f.store.readWorkspace(f.owner)).workspace;
    assert.equal(calls, 2);
    assert.equal(saved.tasks.length, 1);
    assert.equal(saved.tasks[0].remainingMinutes, 75);
    assert.equal(saved.tasks[0].steps[1].done, true);
    assert.match(saved.tasks[0].notes, /concurrent user edit/);
  } finally { f.database.close(); }
});
