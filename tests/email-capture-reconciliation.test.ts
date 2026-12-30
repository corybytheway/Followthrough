// Created by Cory McCabe
import * as membershipMode from '../lib/membership-mode';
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
import { emailProjectContext, emailTaskSource } from '../lib/email-capture';
import * as reconciliation from '../lib/email-task-reconciliation';
import type * as Store from '../lib/store';
import type * as SaveCapture from '../lib/save-capture';

// Reduced from the workbook reply behind Spark 84786. Addresses and older
// correspondence are omitted; this fixture captures the ongoing commitment.
const REPLY = {
  from: 'Cory <cory@example.com>',
  subject: 'Re: Plan Your Year Workbook',
  text: `Hey Chloe,
Yes, I should be able to have those sent over to you by Friday! I'll keep you updated and send you a link when it's uploaded to Google Drive.

On October 28, Chloe wrote:
> Are you able to get us the new edits by Friday?
> On October 22, Chloe wrote:
>> Cover: Make 2027 white like YOUR instead of pink.
>> Page 2: Use less color variation and one font size.`,
};
const EMAIL = emailTaskSource(REPLY);
const GROUP = 'capture_' + 'a'.repeat(64);

function draft(existingTaskId: string | null = 'workbook') {
  return {
    existingTaskId,
    title: 'Apply Plan Your Year workbook edits', projectId: 'blanc',
    steps: ['Make the 2027 cover text white', 'Simplify page 2 colors & font size', 'Upload the revised workbook to Google Drive', 'Send Chloe the workbook link'],
    estimateMinutes: 120, priority: 'high', dueDate: '2026-10-30', dueDateQuote: 'by Friday',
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

function fixture(message: Parameters<typeof emailTaskSource>[0] = REPLY) {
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
    './membership-mode': membershipMode,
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
  const source = emailTaskSource(message);
  const context = { email: emailProjectContext(message, 'tasks@example.com') };
  return { database, task, put, store, owner, save: (group = GROUP, email = true) => save.saveNaturalLanguageCapture(owner, source, group, email ? context : undefined) };
}

function respond(tasks: unknown[]) {
  return Response.json({ status: 'completed', output: [{ content: [{ type: 'output_text', text: JSON.stringify({ tasks }) }] }] });
}

for (const context of [
  { notes: 'Q4 workbook' },
  { steps: ['Locate the Q4 workbook'] },
  { source: 'Revise the Q4 workbook' },
]) {
  void test('a reply can match an unfinished task by ' + Object.keys(context)[0] + ' alone', async (t) => {
    const f = fixture({ from: REPLY.from, subject: 'Re: Q4 workbook', text: 'Please also correct page 2.' });
    t.after(() => f.database.close());
    const state = (await f.store.readWorkspace(f.owner)).workspace;
    state.tasks[0] = {
      ...validation.taskInput({ title: 'Apply revisions', projectId: 'blanc', ...context }, state),
      id: f.task.id,
    };
    f.put(state);
    t.mock.method(globalThis, 'fetch', async (_url: unknown, init?: RequestInit) => {
      const request = JSON.parse(init!.body as string);
      const ids = JSON.parse(request.input).existingTasks.map((task: model.Task) => task.id);
      assert.deepEqual(request.text.format.schema.properties.tasks.items.properties.existingTaskId.enum, [null, ...ids]);
      return respond([{ ...draft(ids.includes(f.task.id) ? f.task.id : null), dueDate: null, dueDateQuote: null }]);
    });
    const result = await f.save();
    assert.deepEqual(result.updatedTaskIds, [f.task.id]);
    assert.equal((await f.store.readWorkspace(f.owner)).workspace.tasks.length, 1);
  });
}

void test('shortlisting ignores shared mail headers, ranks distinct terms and limits the result to 20', () => {
  const state = model.newAccountWorkspace();
  const source = emailTaskSource({ from: REPLY.from, subject: 'Re: Q4 workbook', text: 'Correct page 2.' });
  const task = validation.taskInput({ title: 'Apply revisions' }, state);
  const unrelated = emailTaskSource({ from: REPLY.from, subject: 'Re: Event', text: 'Book venue.' });
  state.tasks = [
    { ...task, id: 'a', source: unrelated },
    { ...task, id: 'b', notes: 'Q4 workbook', status: 'done' },
    { ...task, id: 'c', notes: 'Q4 workbook', status: 'archived' },
    { ...task, id: 'd', notes: 'Q4 workbook', deletedAt: '2026-10-28T12:00:00Z' },
    ...Array.from({ length: 21 }, (_, i) => ({ ...task, id: 'other-' + i, notes: 'workbook '.repeat(25) })),
    { ...task, id: 'waiting', status: 'waiting', notes: 'Q4 workbook' },
    { ...task, id: 'title', title: 'Revise Q4 workbook' },
  ];
  const candidates = reconciliation.emailTaskCandidates(source, state);
  assert.equal(candidates.length, 20);
  assert.deepEqual(candidates.slice(0, 2).map((item) => item.id), ['title', 'waiting']);
  assert.ok(candidates.slice(2).every((item) => item.id.startsWith('other-')));
});

const history = '\r\n\r\nOn October 29, Chloe wrote:\r\n> Please finish by Friday.';
for (const { name, message, modelDue, quote, expected } of [
  { name: 'quoted weekday', message: { text: 'Please also correct page 2.' + history }, modelDue: null, expected: '2026-12-22' },
  { name: 'quoted date echoed by the model', message: { text: 'Correct page 2.\n> Due Friday.' }, modelDue: '2026-12-18', quote: 'Due Friday', expected: '2026-12-22' },
  { name: 'unprefixed reply history', message: { text: 'Correct page 2.\nOn Oct 29, Chloe\nwrote:\nDue Friday.' }, modelDue: null, expected: '2026-12-22' },
  { name: 'Outlook history', message: { text: 'Correct page 2.\nFrom: Chloe\nSent: October 29\nSubject: Due Friday' }, modelDue: null, expected: '2026-12-22' },
  { name: 'HTML quotation', message: { html: '<p>Correct page 2.</p><blockquote><p>Old message</p><p>Due Friday.</p></blockquote>' }, modelDue: null, expected: '2026-12-22' },
  { name: 'flattened plain text alongside HTML history', message: { text: 'Correct page 2.\nDue Friday.', html: '<p>Correct page 2.</p><div class="gmail_quote">Due Friday.</div>' }, modelDue: null, expected: '2026-12-22' },
  { name: 'carried-over subject', message: { subject: 'Re: Workbook by Friday', text: 'Correct page 2.' }, modelDue: null, expected: '2026-12-22' },
  { name: 'dated sentence before reply header', message: { text: 'On Monday, send the workbook by Monday.' + history }, modelDue: null, expected: '2026-12-21' },
  { name: 'new weekday', message: { text: 'Correct page 2 by Monday.' + history }, modelDue: null, expected: '2026-12-21' },
  { name: 'new calendar date', message: { text: 'Correct page 2 by December 21.' + history }, modelDue: '2026-12-21', quote: 'by December 21', expected: '2026-12-21' },
]) {
  void test('reply deadline uses only the current message — ' + name, async (t) => {
    t.mock.method(Date, 'now', () => Date.parse('2026-12-16T17:00:00Z'));
    const email = { from: REPLY.from, subject: REPLY.subject, ...message };
    const source = emailTaskSource(email);
    const f = fixture(email);
    t.after(() => f.database.close());
    const state = (await f.store.readWorkspace(f.owner)).workspace;
    state.tasks[0].dueDate = '2026-12-22';
    f.put(state);
    t.mock.method(globalThis, 'fetch', async (_url: unknown, init?: RequestInit) => {
      const request = JSON.parse(init!.body as string);
      assert.equal(JSON.parse(request.input).request, source);
      assert.ok(request.text.format.schema.properties.tasks.items.required.includes('dueDateQuote'));
      return respond([{ ...draft(), dueDate: modelDue, dueDateQuote: quote ?? null, notes: 'Correct page 2.' }]);
    });
    const result = await f.save();
    assert.deepEqual(result.updatedTaskIds, [f.task.id]);
    const [saved] = (await f.store.readWorkspace(f.owner)).workspace.tasks;
    assert.equal(saved.dueDate, expected);
    assert.equal(saved.emailUpdates?.[0].source, source);
  });
}

void test('a deadline for a second outcome does not change the existing task in a mixed reply', async (t) => {
  const f = fixture({ ...REPLY, text: 'Correct page 2. Prepare the invoice by Monday.' + history });
  t.after(() => f.database.close());
  t.mock.method(globalThis, 'fetch', async () => respond([
    { ...draft(), dueDate: '2026-12-18', dueDateQuote: 'by Friday' },
    { ...draft(null), title: 'Prepare invoice', dueDate: '2026-12-21', dueDateQuote: null },
  ]));
  const { tasks } = await f.save();
  assert.deepEqual(tasks.map((task) => task.dueDate), [f.task.dueDate, '2026-12-21']);
});

void test('basic capture keeps a fresh subject deadline and ignores forwarded planning details', async (t) => {
  t.mock.method(Date, 'now', () => Date.parse('2026-12-16T17:00:00Z'));
  const email = {
    from: REPLY.from,
    subject: 'Finish the workbook by Monday',
    text: 'Correct page 2.\n-----Original Message-----\nHigh priority. 90 minutes. Start Friday.',
  };
  const source = emailTaskSource(email);
  const [prepared] = await prepareCaptureDrafts(
    source, model.newAccountWorkspace(), undefined, undefined, undefined,
    { email: emailProjectContext(email, 'tasks@example.com') },
  );
  assert.equal(prepared.source, source);
  assert.equal(prepared.dueDate, '2026-12-21');
  assert.equal(prepared.notBefore, null);
  assert.equal(prepared.priority, 'medium');
  assert.equal(prepared.estimateProvisional, true);
});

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
