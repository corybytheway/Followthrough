// Created by Cory McCabe
import * as nativeStore from '../lib/native-store';
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync, type SQLInputValue } from 'node:sqlite';
import { setImmediate } from 'node:timers/promises';
import ts from 'typescript';
import * as security from '../lib/calendar-security';
import * as validation from '../lib/validation';
import * as model from '../lib/model';
import * as calendarModel from '../lib/calendar-model';
import * as background from '../lib/calendar-background';
import * as calendarOperation from '../lib/calendar-operation';
import * as appOrigin from '../lib/app-origin';
import * as scheduler from '../lib/scheduler';
import * as actions from '../lib/actions';
import * as captureStatus from '../lib/capture-status';
import * as engine from '../lib/suggestion-engine';
import * as suggestionModel from '../lib/suggestion-model';
import * as acceptance from '../lib/suggestion-acceptance';
import * as groups from '../lib/suggestion-groups';
import { googleAccess, GOOGLE_SCOPES } from '../lib/google-calendar';
import type { SuggestionCandidate } from '../lib/suggestion-model';
import type * as CalendarStore from '../lib/calendar-store';
import type * as WorkspaceStore from '../lib/store';
import type * as SuggestionStore from '../lib/suggestion-store';

function deferred() {
  let resolve!: () => void;
  const promise = new Promise<void>((done) => { resolve = done; });
  return { promise, resolve };
}
function load<T>(file: string, dependencies: Record<string, unknown>): T {
  const output = ts.transpileModule(readFileSync(new URL(file, import.meta.url), 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 },
  }).outputText;
  const exports: Record<string, unknown> = {};
  // eslint-disable-next-line no-implied-eval
  new Function('require', 'exports', output)((name: string) => dependencies[name] ?? {}, exports);
  return exports as T;
}

function fixture(providers: {
  google?: Partial<typeof import('../lib/google-calendar')>;
} = {}) {
  const database = new DatabaseSync(':memory:');
  const journal = JSON.parse(readFileSync(new URL('../drizzle/meta/_journal.json', import.meta.url), 'utf8')) as { entries: { tag: string }[] };
  for (const entry of journal.entries) database.exec(readFileSync(new URL(`../drizzle/${entry.tag}.sql`, import.meta.url), 'utf8'));
  let onSuggestionLeaseAttempt: (() => void) | undefined;
  class Query {
    constructor(readonly sql: string, readonly values: SQLInputValue[] = []) {}
    bind(...values: SQLInputValue[]) { return new Query(this.sql, values); }
    async run() {
      const changes = Number(database.prepare(this.sql).run(...this.values).changes);
      if (this.sql.startsWith('INSERT INTO task_suggestion_locks')) onSuggestionLeaseAttempt?.();
      return { meta: { changes } };
    }
    async first() { return database.prepare(this.sql).get(...this.values) ?? null; }
    async all() { return { results: database.prepare(this.sql).all(...this.values) }; }
  }
  const owner = 'test-owner';
  const retained: Promise<unknown>[] = [];
  const workers = { env: { DB: {
    prepare: (sql: string) => new Query(sql),
    batch: async (queries: Query[]) => {
      database.exec('BEGIN');
      try {
        const results = await Promise.all(queries.map((query) => query.run()));
        database.exec('COMMIT');
        return results;
      } catch (error) {
        database.exec('ROLLBACK');
        throw error;
      }
    },
  }, SUGGESTIONS_PILOT_ENABLED: 'true', CALENDAR_BACKGROUND_OWNER_ID: owner, CALENDAR_ENCRYPTION_KEY: '01'.repeat(32) }, waitUntil: (operation: Promise<unknown>) => { retained.push(operation); } };
  const calendar = load<typeof CalendarStore>('../lib/calendar-store.ts', {
    'cloudflare:workers': workers, './calendar-model': calendarModel, './calendar-security': security,
    './validation': validation, './calendar-background': background, './app-origin': appOrigin, './calendar-operation': calendarOperation,
  });
  const workspace = load<typeof WorkspaceStore>('../lib/store.ts', {
    'cloudflare:workers': workers, './model': model, './calendar-store': calendar, './calendar-model': calendarModel,
    './openai-connection': { hasOpenAIConnection: async () => false }, './email-connection': { emailCaptureStatus: async () => false },
    './capture-status': captureStatus, './scheduler': scheduler, './actions': actions, './validation': validation,
  });
  const suggestions = load<typeof SuggestionStore>('../lib/suggestion-store.ts', {
    'cloudflare:workers': workers, './calendar-security': security, './calendar-store': calendar, './calendar-model': calendarModel,
    './store': workspace, './validation': validation, './suggestion-engine': engine,
    './suggestion-model': suggestionModel, './suggestion-acceptance': acceptance, './suggestion-groups': groups,
  });
  const google = {
    GOOGLE_SCOPES,
    googleAccess: async (secret: calendarModel.GoogleCredentials) => secret.refreshToken!,
    googleBusy: async () => [], googleOutputBusy: async () => [],
    restoreMovedGoogleMetadata: async () => {}, reconcileGoogle: async () => 0,
    ...providers.google,
  };
  const sync = load<typeof import('../lib/calendar-sync')>('../lib/calendar-sync.ts', {
    './calendar-model': calendarModel, './calendar-security': security, './google-calendar': google,
    './calendar-store': calendar, './store': workspace, './validation': validation,
    './openai-connection': { openAIConnection: async () => ({ key: '' }) },
    './icloud-calendar': { icloudBusy: async () => [], reconcileIcloud: async () => 0 },
    './zoho-calendar': { zohoBusy: async () => [] },
  });
  const dependencies = {
    '@/lib/http': { requireOwner: async () => owner, jsonBody: (request: Request) => request.json(), fail: (error: unknown) => {
      if (!(error instanceof validation.InputError)) throw error;
      return Response.json({ error: error.message }, { status: error.status });
    } },
    '@/lib/validation': validation, '@/lib/calendar-store': calendar, '@/lib/calendar-model': calendarModel,
    '@/lib/calendar-security': security, '@/lib/store': workspace, '@/lib/suggestion-store': suggestions,
    '@/lib/google-calendar': google, '@/lib/icloud-calendar': {}, '@/lib/zoho-calendar': {}, '@/lib/calendar-sync': sync,
  };
  type Route = { POST: (request: Request) => Promise<Response> };
  const route = load<Route>('../app/api/calendars/route.ts', dependencies);
  const nativeRoute = load<Route>('../app/api/native/calendars/route.ts', { '@/lib/native-store': nativeStore, '../../calendars/route': route });
  const suggestionRoute = load<Route>('../app/api/suggestions/route.ts', dependencies);
  const callback = load<{ GET: (request: Request) => Promise<Response> }>('../app/api/calendars/google/callback/route.ts', dependencies);
  return { database, owner, retained, calendar, workspace, suggestions, route, nativeRoute, suggestionRoute, sync, callback, config: workers.env,
    observeSuggestionLeaseAttempt: (observe: () => void) => { onSuggestionLeaseAttempt = observe; } };
}

for (const path of ['/api/calendars', '/api/native/calendars', '/api/suggestions']) {
  void test(`${path} waits for a suggestion refresh before stopping Gmail review`, async () => {
    const f = fixture();
    const provider = deferred();
    const acquired = deferred();
    const attempt = deferred();
    let refresh: Promise<unknown> | undefined;
    let decision: Promise<Response> | undefined;
    try {
      const connection = { ...calendarModel.emptyCalendarConnection(), syncEnabled: true,
        googleCalendars: [{ id: 'owner@example.test', name: 'Primary', primary: true }], selectedGoogle: ['owner@example.test'],
        icloudCalendars: [{ id: 'apple', name: 'Apple', writable: true }], selectedIcloud: ['apple'] };
      const credentials: calendarModel.CalendarCredentials = {
        google: { clientId: 'test-client', clientSecret: 'test-secret', refreshToken: 'test-refresh' },
        oauth: { stateHash: 'test-state', verifier: 'test-proof', expiresAt: Date.now() + 60_000 },
        icloud: { username: 'owner@example.test', password: 'test-apple-password' },
      };
      await f.calendar.saveCalendar(f.owner, connection, credentials);
      const w = model.newAccountWorkspace();
      for (const source of ['google', 'icloud', 'manual'] as const) w.busy.push({ id: source, source, title: source, start: '2026-10-20T15:00:00Z', end: '2026-10-20T16:00:00Z' });
      f.database.prepare('INSERT INTO workspaces VALUES (?,?,?,?)').run(f.owner, 1, JSON.stringify(w), new Date().toISOString());
      refresh = f.suggestions.withSuggestionLock(f.owner, async (lease) => {
        acquired.resolve();
        await provider.promise;
        const state = await f.suggestions.readSuggestions(f.owner);
        state.gmail.enabled = true;
        state.gmail.queue = ['recent-thread'];
        state.feedback.pattern = { vote: 'less', label: 'Saved pattern', at: new Date().toISOString() };
        for (const [kind, id] of [['gmail', 'a'], ['workflow', 'b']] as const) state.items.push({
          id: id.repeat(64), patternId: id.repeat(64), version: 1, state: 'pending', createdAt: new Date().toISOString(),
          acceptedTaskIds: [], kind, reason: 'Synthetic', source: { kind: kind === 'gmail' ? 'gmail' : 'followthrough', label: kind }, drafts: [], score: 1,
        });
        await f.suggestions.saveSuggestions(f.owner, state, lease);
      });
      await acquired.promise;
      const originalLease = f.database.prepare('SELECT token FROM task_suggestion_locks WHERE owner_id = ?').get(f.owner)?.token;
      f.observeSuggestionLeaseAttempt(attempt.resolve);
      const disablingGmail = path === '/api/suggestions';
      const post = disablingGmail ? f.suggestionRoute.POST : path.includes('/native/') ? f.nativeRoute.POST : f.route.POST;
      let finished = false;
      decision = post(new Request(`http://localhost${path}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ action: disablingGmail ? 'disable_gmail' : 'disconnect_google' }) })).then((response) => { finished = true; return response; });
      await attempt.promise;
      await setImmediate();
      assert.equal(finished, false, 'An explicit stop action should wait for the refresh instead of immediately returning 409.');
      assert.equal(f.database.prepare('SELECT token FROM task_suggestion_locks WHERE owner_id = ?').get(f.owner)?.token, originalLease);
      assert.deepEqual((await f.calendar.readCalendar(f.owner)).credentials, credentials);
      provider.resolve();
      await refresh;
      const response = await decision;
      assert.equal(response.status, 200, JSON.stringify(await response.json()));
      const saved = await f.calendar.readCalendar(f.owner);
      if (disablingGmail) {
        assert.deepEqual(saved.credentials, credentials);
        assert.deepEqual(saved.connection, connection);
      } else {
        assert.equal(saved.credentials.google, undefined);
        assert.equal(saved.credentials.oauth, undefined);
        assert.deepEqual(saved.credentials.icloud, credentials.icloud);
        assert.equal(saved.connection.syncEnabled, false);
        assert.deepEqual(saved.connection.googleCalendars, []);
        assert.deepEqual(saved.connection.selectedGoogle, []);
        assert.deepEqual(saved.connection.selectedIcloud, ['apple']);
      }
      const state = await f.suggestions.readSuggestions(f.owner);
      assert.equal(state.gmail.enabled, false);
      assert.deepEqual(state.gmail.queue, []);
      assert.deepEqual(state.items.map((item) => item.kind), ['workflow']);
      assert.equal(state.feedback.pattern.label, 'Saved pattern');
      const savedWorkspace = (await f.workspace.readWorkspace(f.owner)).workspace;
      assert.deepEqual(savedWorkspace.busy.map((busy) => busy.source).sort(), disablingGmail ? ['google', 'icloud', 'manual'] : ['icloud', 'manual']);
      assert.equal(f.database.prepare('SELECT token FROM task_suggestion_locks WHERE owner_id = ?').get(f.owner), undefined);
    } finally {
      provider.resolve();
      await Promise.allSettled([...(refresh ? [refresh] : []), ...(decision ? [decision] : []), ...f.retained]);
      f.database.close();
    }
  });
}

async function seedPreview(f: ReturnType<typeof fixture>) {
  const connection = { ...calendarModel.emptyCalendarConnection(), googleCalendars: [{ id: 'owner@example.test', name: 'Primary', primary: true }] };
  await f.calendar.saveCalendar(f.owner, connection, {
    google: { clientId: 'synthetic-client', clientSecret: 'synthetic-secret', refreshToken: 'synthetic-refresh', scopes: ['https://www.googleapis.com/auth/gmail.readonly'] },
  });
  const w = model.newAccountWorkspace();
  w.projects.push({ id: 'client', name: 'Client', aliases: [], description: 'Video work', color: '#4465ff' });
  const task = validation.taskInput({ title: 'Send video quote', projectId: 'client', provenance: { suggestionId: 'a'.repeat(64), kind: 'gmail', url: 'https://mail.google.com/mail/u/0/#all/abcdef' } }, w);
  w.tasks.push(task);
  f.database.prepare('INSERT INTO workspaces VALUES (?,?,?,?)').run(f.owner, 1, JSON.stringify(w), new Date().toISOString());
  await f.suggestions.withSuggestionLock(f.owner, async (lease) => {
    const state = await f.suggestions.readSuggestions(f.owner);
    state.gmail.enabled = true;
    await f.suggestions.saveSuggestions(f.owner, state, lease);
  });
  return task;
}
function followupCandidate(): SuggestionCandidate {
  return {
    key: 'synthetic-followup', pattern: 'synthetic-followup', kind: 'gmail', reason: 'Explicit second project',
    source: { kind: 'gmail', label: 'Gmail', threadId: 'abcdef' }, score: 10,
    drafts: [{ title: 'Follow up about second project', projectId: 'client', estimateMinutes: 10, priority: 'medium', dueDate: null,
      notBefore: null, notes: '', steps: ['Ask about the next project'], blockedByTaskIndexes: [], waitingFor: 'The first video project is completed' }],
  };
}
void test('stale encrypted Gmail proposals cannot be accepted and refresh preserves accepted tasks', async (t) => {
  const f = fixture();
  const requests = t.mock.method(globalThis, 'fetch', async () => { throw new Error('No provider calls expected'); });
  try {
    const accepted = await seedPreview(f);
    const state = await f.suggestions.readSuggestions(f.owner);
    state.gmail.enabled = true;
    state.gmail.queue = ['legacy-thread'];
    await f.suggestions.mergeCandidates(f.owner, state, [followupCandidate()]);
    const [stale] = state.items;
    const key = f.config.CALENDAR_ENCRYPTION_KEY;
    const context = `suggestions:${f.owner}`;
    // Seed the old payload directly. Normal writes strip email proposals.
    f.database.prepare('UPDATE task_suggestion_states SET payload=? WHERE owner_id=?')
      .run(await security.seal(state, key, context), f.owner);
    const current = await f.suggestions.suggestionResponse(f.owner);
    assert.deepEqual(current.suggestions, []);
    assert.equal(current.status.gmailEnabled, false);
    const result = await f.suggestionRoute.POST(postInput('/api/native/suggestions', {
      action: 'accept', id: stale.id, version: stale.version, drafts: stale.drafts,
    }));
    assert.equal(result.status, 400);
    const refresh = await f.suggestionRoute.POST(postInput('/api/suggestions', { action: 'refresh', force: true }));
    assert.equal(refresh.status, 200);
    assert.deepEqual((await f.workspace.readWorkspace(f.owner)).workspace.tasks, [accepted]);
    const row = f.database.prepare('SELECT payload FROM task_suggestion_states WHERE owner_id=?').get(f.owner)!;
    const saved = await security.unseal<SuggestionStore.SuggestionState>(String(row.payload), key, context);
    assert.deepEqual(saved.gmail.queue, []);
    assert.ok(saved.items.every(item => item.kind !== 'gmail'));
    assert.equal(requests.mock.callCount(), 0);
  } finally { f.database.close(); }
});

for (const action of ['preview_gmail_task', 'queue_gmail_followups', 'connect_gmail', 'replay_gmail_task']) {
  void test(action + ' is retired even for the original pilot and an accepted email task', async () => {
    const f = fixture();
    try {
      const task = await seedPreview(f);
      for (const path of ['/api/suggestions', '/api/native/suggestions']) {
        const response = await f.suggestionRoute.POST(postInput(path, { action, taskId: task.id, confirmAI: true, confirmReadOnly: true }));
        assert.equal(response.status, 410);
        assert.equal((await response.json() as { authorizationUrl?: string }).authorizationUrl, undefined);
      }
      assert.equal((await f.calendar.readCalendar(f.owner)).credentials.oauth, undefined);
      assert.equal((await f.workspace.readWorkspace(f.owner)).workspace.tasks[0].id, task.id);
    } finally { f.database.close(); }
  });
}

const mailScope = 'https://www.googleapis.com/auth/gmail.readonly';
const multiEmails = ['work@example.test', 'personal@example.test'];
async function seedMultipleAccounts(f: ReturnType<typeof fixture>, count = 2) {
  const connection = calendarModel.emptyCalendarConnection();
  connection.googleAccounts = multiEmails.slice(0, count).map((email) => ({ id: email, email,
    calendars: [{ id: email, name: 'Primary', primary: true }, { id: 'shared', name: 'Shared calendar' }],
    selected: [email, 'shared'], ignoreAllDay: [],
  }));
  connection.outputGoogleAccountId = multiEmails[0];
  connection.outputCalendarId = multiEmails[0];
  connection.outputOnPrimary = true;
  connection.syncEnabled = true;
  connection.lastSync = new Date().toISOString();
  connection.primaryMetadataRestored = true;
  const credentials: calendarModel.CalendarCredentials = {
    googleAccounts: Object.fromEntries(multiEmails.slice(0, count).map((email) => [email, {
      clientId: 'test-client', clientSecret: 'test-secret', refreshToken: `refresh:${email}`, scopes: [...GOOGLE_SCOPES],
    }])),
  };
  await f.calendar.saveCalendar(f.owner, connection, credentials);
  const w = model.newAccountWorkspace();
  w.projects.push({ id: 'client', name: 'Client', aliases: [], description: 'Video work', color: '#4465ff' });
  for (const email of multiEmails.slice(0, count)) w.busy.push({ id: `busy:${email}`, source: 'google', accountId: email, title: 'Google busy', start: '2026-10-20T15:00:00Z', end: '2026-10-20T16:00:00Z' });
  f.database.prepare('INSERT INTO workspaces VALUES (?,?,?,?)').run(f.owner, 1, JSON.stringify(w), new Date().toISOString());
  await f.suggestions.withSuggestionLock(f.owner, async (lease) => {
    const state = await f.suggestions.readSuggestions(f.owner);
    for (const email of multiEmails.slice(0, count)) f.suggestions.gmailReviewFor(state, email, multiEmails[0]).enabled = true;
    await f.suggestions.saveSuggestions(f.owner, state, lease);
  });
  return { connection, credentials, w };
}
function postInput(path: string, fields: Record<string, unknown>) {
  return new Request(`http://localhost${path}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(fields) });
}
function accountCandidate(email: string): SuggestionCandidate {
  const candidate = followupCandidate();
  return { ...candidate, key: `gmail:${email}:abcdef`, pattern: `pattern:${email}`,
    source: { ...candidate.source, account: email, url: `https://mail.google.com/mail/u/?authuser=${email}#all/abcdef`, subject: 'Product video', messageId: 'message' },
    drafts: [{ ...candidate.drafts[0], title: `Review the video for ${email}`, waitingFor: null }],
  };
}
async function queueForBoth(f: ReturnType<typeof fixture>) {
  await f.suggestions.withSuggestionLock(f.owner, async (lease) => {
    const state = await f.suggestions.readSuggestions(f.owner);
    await f.suggestions.mergeCandidates(f.owner, state, multiEmails.map(accountCandidate));
    await f.suggestions.saveSuggestions(f.owner, state, lease);
  });
}
async function addLegacyGoogleBusy(f: ReturnType<typeof fixture>) {
  const { workspace } = await f.workspace.readWorkspace(f.owner);
  workspace.busy.push({ id: 'legacy-google-busy', source: 'google', title: 'Old Google busy', start: '2026-10-20T17:00:00Z', end: '2026-10-20T18:00:00Z' });
  f.database.prepare('UPDATE workspaces SET document = ? WHERE owner_id = ?').run(JSON.stringify(workspace), f.owner);
}
function oauthProvider(email: string) {
  return {
    googleToken: async () => ({ access_token: 'new-access', refresh_token: 'new-refresh', scope: GOOGLE_SCOPES.join(' ') }),
    googleCalendars: async () => [{ id: email, summary: 'Primary', primary: true, accessRole: 'owner' }],
    calendarChoices: () => [{ id: email, name: 'Primary', primary: true }],
  };
}
async function finishOAuth(f: ReturnType<typeof fixture>, authorizationUrl: string) {
  const state = new URL(authorizationUrl).searchParams.get('state')!;
  return f.callback.GET(new Request(`http://localhost/api/calendars/google/callback?state=${state}&code=test-code`));
}

void test('multiple Google connections migrate and persist without exposing credentials in status', async () => {
  const f = fixture();
  try {
    await seedMultipleAccounts(f);
    const status = await f.calendar.calendarStatus(f.owner);
    assert.deepEqual(status.googleAccounts?.map((account) => account.email), multiEmails);
    assert.equal(status.outputGoogleAccountId, multiEmails[0]);
    assert.ok(!JSON.stringify(status).includes('refresh:'));
    assert.ok(!JSON.stringify(status).includes('test-secret'));
    const raw = f.database.prepare('SELECT credentials FROM calendar_connections WHERE owner_id = ?').get(f.owner)!;
    assert.ok(!String(raw.credentials).includes(multiEmails[0]));
    assert.deepEqual((await f.calendar.calendarStatus('another-owner')).googleAccounts, []);
  } finally { f.database.close(); }
});

for (const email of [multiEmails[0], 'additional@example.test']) {
  void test(`Google consent for ${email} retains the original output and other accounts`, async () => {
    const f = fixture({ google: oauthProvider(email) });
    try {
      await seedMultipleAccounts(f);
      const before = await f.calendar.readCalendar(f.owner);
      const connect = await f.route.POST(postInput('/api/calendars', { action: 'connect_google' }));
      assert.equal(connect.status, 200);
      const { authorizationUrl } = await connect.json() as { authorizationUrl: string };
      assert.equal(new URL(authorizationUrl).searchParams.get('prompt'), 'select_account consent');
      assert.equal((await finishOAuth(f, authorizationUrl)).headers.get('location'), 'https://followthrough.link/?calendar=connected');
      const after = await f.calendar.readCalendar(f.owner);
      assert.equal(after.connection.googleAccounts?.length, email === multiEmails[0] ? 2 : 3);
      assert.equal(after.connection.outputCalendarId, before.connection.outputCalendarId);
      assert.equal(after.connection.outputGoogleAccountId, multiEmails[0]);
      assert.equal(after.credentials.googleAccounts?.[multiEmails[1]].refreshToken, `refresh:${multiEmails[1]}`);
      assert.equal(after.credentials.googleAccounts?.[email].refreshToken, 'new-refresh');
    } finally { f.database.close(); }
  });
}

void test('reconnecting a selected Google account rejects a different identity without replacing tokens', async () => {
  const f = fixture({ google: oauthProvider(multiEmails[1]) });
  try {
    await seedMultipleAccounts(f);
    const response = await f.route.POST(postInput('/api/calendars', { action: 'connect_google', accountId: multiEmails[0] }));
    const { authorizationUrl } = await response.json() as { authorizationUrl: string };
    assert.equal((await finishOAuth(f, authorizationUrl)).headers.get('location'), 'https://followthrough.link/?calendar=failed');
    const after = await f.calendar.readCalendar(f.owner);
    for (const email of multiEmails) assert.equal(after.credentials.googleAccounts?.[email].refreshToken, `refresh:${email}`);
  } finally { f.database.close(); }
});

for (const path of ['/api/calendars', '/api/native/calendars']) {
  void test(`${path} disconnects one account while preserving availability and task output`, async () => {
    const f = fixture();
    try {
      await seedMultipleAccounts(f);
      await addLegacyGoogleBusy(f);
      await queueForBoth(f);
      const route = path.includes('/native/') ? f.nativeRoute : f.route;
      assert.equal((await route.POST(postInput(path, { action: 'disconnect_google', accountId: multiEmails[1] }))).status, 200);
      const { connection, credentials } = await f.calendar.readCalendar(f.owner);
      assert.equal(connection.syncEnabled, true);
      assert.equal(connection.outputGoogleAccountId, multiEmails[0]);
      assert.equal(credentials.googleAccounts?.[multiEmails[1]], undefined);
      assert.ok(credentials.googleAccounts?.[multiEmails[0]]?.refreshToken);
      const response = await f.suggestions.suggestionResponse(f.owner);
      assert.deepEqual(response.suggestions, []);
      assert.deepEqual((await f.workspace.readWorkspace(f.owner)).workspace.busy.map((busy) => busy.accountId), [multiEmails[0], undefined]);
      assert.equal(response.status.gmailEnabled, false);
    } finally { f.database.close(); }
  });
}

void test('disconnecting the migrated Google account removes its untagged busy periods', async () => {
  const f = fixture();
  try {
    await seedMultipleAccounts(f);
    await addLegacyGoogleBusy(f);
    assert.equal((await f.route.POST(postInput('/api/calendars', { action: 'disconnect_google', accountId: multiEmails[0] }))).status, 200);
    const { workspace } = await f.workspace.readWorkspace(f.owner);
    assert.deepEqual(workspace.busy.map((busy) => busy.accountId), [multiEmails[1]]);
  } finally { f.database.close(); }
});

void test('account selections have independent shared-calendar settings and reject a stale edit to either account', async () => {
  const f = fixture();
  try {
    await seedMultipleAccounts(f);
    const before = (await f.calendar.readCalendar(f.owner)).connection;
    const selections = structuredClone(before.googleAccounts!);
    selections[1].ignoreAllDay = ['shared'];
    const response = await f.nativeRoute.POST(postInput('/api/native/calendars', { action: 'save_selection', ...before, googleAccounts: selections, expectedSelection: before }));
    assert.equal(response.status, 200);
    const saved = (await f.calendar.readCalendar(f.owner)).connection;
    assert.deepEqual(saved.googleAccounts?.[0].ignoreAllDay, []);
    assert.deepEqual(saved.googleAccounts?.[1].ignoreAllDay, ['shared']);
    assert.equal((await f.route.POST(postInput('/api/calendars', { action: 'save_selection', ...before, googleAccounts: selections, expectedSelection: before }))).status, 409);
    // Old clients update their first account without erasing selections made on newer clients.
    assert.equal((await f.route.POST(postInput('/api/calendars', { action: 'save_selection', selectedGoogle: [multiEmails[0]], selectedIcloud: [], selectedZoho: [] }))).status, 200);
    assert.deepEqual((await f.calendar.readCalendar(f.owner)).connection.googleAccounts?.[1].ignoreAllDay, ['shared']);
  } finally { f.database.close(); }
});

void test('moving task output uses the correct account for cleanup and publishes once on the new account', async () => {
  const writes: { token: string; calendarId: string }[] = [];
  const reads: string[] = [];
  const markerAwareReads: { token: string; calendarId: string }[] = [];
  const f = fixture({ google: {
    googleBusy: async (_token, ids) => {
      reads.push(...ids);
      return ids.includes(multiEmails[0]) ? [{ id: 'old-owned-block', title: 'Old Followthrough task block', source: 'google' as const, start: '2026-10-20T15:00:00Z', end: '2026-10-20T16:00:00Z' }] : [];
    },
    googleOutputBusy: async (token, calendarId) => {
      markerAwareReads.push({ token, calendarId });
      return calendarId === multiEmails[0] ? [{ id: 'real-meeting', title: 'Real meeting', source: 'google' as const, start: '2026-10-20T17:00:00Z', end: '2026-10-20T18:00:00Z' }] : [];
    },
    reconcileGoogle: async (token, calendarId) => { writes.push({ token, calendarId }); return 0; },
  } });
  try {
    await seedMultipleAccounts(f);
    const beforeSelection = (await f.calendar.readCalendar(f.owner)).connection;
    const changedAccounts = structuredClone(beforeSelection.googleAccounts!);
    changedAccounts[1].ignoreAllDay = ['shared'];
    assert.equal((await f.route.POST(postInput('/api/calendars', {
      action: 'save_selection',
      googleAccounts: changedAccounts,
      selectedGoogle: beforeSelection.selectedGoogle,
      selectedIcloud: beforeSelection.selectedIcloud,
      selectedZoho: beforeSelection.selectedZoho,
      ignoreAllDayGoogle: beforeSelection.ignoreAllDayGoogle,
      ignoreAllDayIcloud: beforeSelection.ignoreAllDayIcloud,
      ignoreAllDayZoho: beforeSelection.ignoreAllDayZoho,
    }))).status, 200);
    assert.equal((await f.calendar.readCalendar(f.owner)).connection.lastSync, null);
    assert.equal((await f.route.POST(postInput('/api/calendars', { action: 'pause_sync' }))).status, 200);
    assert.equal((await f.route.POST(postInput('/api/calendars', { action: 'set_output', provider: 'google', accountId: multiEmails[1] }))).status, 200);
    assert.deepEqual((await f.calendar.readCalendar(f.owner)).connection.previousOutput, { provider: 'google', id: multiEmails[0], accountId: multiEmails[0] });
    assert.equal((await f.route.POST(postInput('/api/calendars', { action: 'disconnect_google', accountId: multiEmails[0] }))).status, 400);
    assert.equal((await f.route.POST(postInput('/api/calendars', { action: 'disconnect_google', accountId: multiEmails[1] }))).status, 400);
    assert.equal((await f.nativeRoute.POST(postInput('/api/native/calendars', { action: 'disconnect_google', accountId: multiEmails[1] }))).status, 400);
    assert.equal((await f.route.POST(postInput('/api/calendars', { action: 'disconnect_google' }))).status, 400);
    const pending = await f.calendar.readCalendar(f.owner);
    assert.equal(pending.connection.outputGoogleAccountId, multiEmails[1]);
    assert.deepEqual(pending.connection.previousOutput, { provider: 'google', id: multiEmails[0], accountId: multiEmails[0] });
    assert.equal(pending.credentials.googleAccounts?.[multiEmails[1]].refreshToken, `refresh:${multiEmails[1]}`);
    assert.equal((await f.route.POST(postInput('/api/calendars', { action: 'start_sync' }))).status, 200);
    await f.sync.syncCalendars(f.owner);
    assert.deepEqual(writes, [
      { token: `refresh:${multiEmails[0]}`, calendarId: multiEmails[0] },
      { token: `refresh:${multiEmails[1]}`, calendarId: multiEmails[1] },
    ]);
    assert.deepEqual(markerAwareReads, [
      { token: `refresh:${multiEmails[1]}`, calendarId: multiEmails[1] },
      { token: `refresh:${multiEmails[0]}`, calendarId: multiEmails[0] },
    ]);
    assert.ok(!reads.includes(multiEmails[0]), 'Old task blocks must not enter availability through freeBusy.');
    assert.deepEqual((await f.workspace.readWorkspace(f.owner)).workspace.busy.map((busy) => busy.id), ['real-meeting']);
    assert.equal(reads.filter((id) => id === 'shared').length, 1);
    assert.equal((await f.calendar.readCalendar(f.owner)).connection.previousOutput, null);
    assert.equal((await f.route.POST(postInput('/api/calendars', { action: 'disconnect_google', accountId: multiEmails[0] }))).status, 200);
    const saved = await f.calendar.readCalendar(f.owner);
    assert.equal(saved.connection.syncEnabled, true);
    assert.equal(saved.connection.outputGoogleAccountId, multiEmails[1]);
    assert.ok(saved.credentials.googleAccounts?.[multiEmails[1]].refreshToken);
  } finally { f.database.close(); }
});

for (const legacyState of [false, true]) {
  void test(`Google authorization started on .site completes after cutover (${legacyState ? 'legacy' : 'stored'} callback)`, async () => {
    const provider = oauthProvider(multiEmails[0]);
    const f = fixture({ google: { ...provider, googleToken: async (input) => {
      assert.equal(input.redirect_uri, 'https://followthrough.site/api/calendars/google/callback');
      return provider.googleToken();
    } } });
    try {
      await seedMultipleAccounts(f);
      const config = f.config as unknown as Record<string, string>;
      config.CALENDAR_APP_ORIGIN = 'https://followthrough.site';
      const response = await f.route.POST(postInput('/api/calendars', { action: 'connect_google' }));
      assert.equal(response.status, 200);
      const { authorizationUrl } = await response.json() as { authorizationUrl: string };
      const state = new URL(authorizationUrl).searchParams.get('state')!;
      const saved = await f.calendar.readCalendar(f.owner);
      assert.equal(saved.credentials.oauth?.redirectUri, 'https://followthrough.site/api/calendars/google/callback');
      if (legacyState) {
        delete saved.credentials.oauth!.redirectUri;
        await f.calendar.saveCalendar(f.owner, saved.connection, saved.credentials);
      }
      config.CALENDAR_APP_ORIGIN = 'https://followthrough.link';
      const result = await f.callback.GET(new Request(`https://followthrough.site/api/calendars/google/callback?state=${state}&code=test-code`));
      assert.equal(result.headers.get('location'), 'https://followthrough.link/?calendar=connected');
      const after = await f.calendar.readCalendar(f.owner);
      assert.equal(after.credentials.googleAccounts?.[multiEmails[1]].refreshToken, `refresh:${multiEmails[1]}`);
    } finally { f.database.close(); }
  });
}

async function startCalendar(f: ReturnType<typeof fixture>, input: Record<string, unknown>, path = '/api/calendars') {
  const response = await f.route.POST(postInput(path, { action: 'connect_google', ...input }));
  assert.equal(response.status, 200);
  const { authorizationUrl } = await response.json() as { authorizationUrl: string };
  return new URL(authorizationUrl);
}

const calendarApp = { clientId: 'test-client', clientSecret: 'test-secret' };

void test('only mixed grants are revoked, failed revocations retry safely, and reconnect keeps calendar choices', async (t) => {
  const [email, other] = multiEmails;
  const f = fixture({ google: { ...oauthProvider(email), googleCalendars: async () => [
    { id: email, summary: 'Primary', primary: true, accessRole: 'owner' },
    { id: 'shared', summary: 'Shared', accessRole: 'reader' },
  ] } });
  const calls: string[] = [];
  t.mock.method(globalThis, 'fetch', async (url: string, init: RequestInit) => {
    assert.equal(init.redirect, 'manual');
    calls.push(String(url) + ' ' + init.method + ' ' + (init.body as URLSearchParams).get('token'));
    return new Response(null, { status: calls.length === 1 ? 503 : 200 });
  });
  try {
    const { connection, credentials } = await seedMultipleAccounts(f);
    credentials.googleAccounts![email].scopes!.push(mailScope);
    await f.calendar.saveCalendar(f.owner, connection, credentials);
    const run = () => f.calendar.withCalendarLock(f.owner, async () => {
      const current = await f.calendar.readCalendar(f.owner);
      return f.calendar.retireMailGrants(f.owner, current.connection, current.credentials);
    });
    await assert.rejects(googleAccess(credentials.googleAccounts![email]), /Reconnect/);
    await run();
    assert.equal((await f.calendar.calendarStatus(f.owner)).googleAccounts?.[0].needsReconnect, true);
    assert.equal((await f.sync.syncCalendars(f.owner, 'background')).skipped, true);
    await run();
    await run();
    const saved = await f.calendar.readCalendar(f.owner);
    assert.equal(saved.credentials.google?.refreshToken, undefined);
    assert.equal(saved.credentials.googleAccounts![email].refreshToken, undefined);
    assert.equal(saved.credentials.googleAccounts![other].refreshToken, 'refresh:' + other);
    assert.deepEqual(saved.connection.googleAccounts, connection.googleAccounts);
    assert.deepEqual(calls, Array(2).fill('https://oauth2.googleapis.com/revoke POST refresh:' + email));
    const url = await startCalendar(f, { accountId: email });
    assert.equal(url.searchParams.get('scope'), GOOGLE_SCOPES.join(' '));
    assert.equal(url.searchParams.has('include_granted_scopes'), false);
    await finishOAuth(f, url.href);
    const status = await f.calendar.calendarStatus(f.owner);
    assert.equal(status.googleAccounts?.[0].needsReconnect, false);
    assert.deepEqual(status.googleAccounts?.[0].selected, [email, 'shared']);
    assert.equal(status.syncEnabled, true);
  } finally { f.database.close(); }
});

void test('unexpected mail access is rejected during both consent and refresh', async (t) => {
  const scope = [...GOOGLE_SCOPES, mailScope].join(' ');
  const f = fixture({ google: { ...oauthProvider(multiEmails[0]), googleToken: async () => ({ access_token: 'x', refresh_token: 'unsafe', scope }) } });
  try {
    await seedMultipleAccounts(f);
    const url = await startCalendar(f, { accountId: multiEmails[0] });
    assert.match((await finishOAuth(f, url.href)).headers.get('location')!, /calendar=failed/);
    assert.equal((await f.calendar.readCalendar(f.owner)).credentials.google?.refreshToken, 'refresh:' + multiEmails[0]);
    t.mock.method(globalThis, 'fetch', async () => Response.json({ access_token: 'x', scope }));
    await assert.rejects(googleAccess({ ...calendarApp, refreshToken: 'clean' }), /Reconnect/);
  } finally { f.database.close(); }
});
