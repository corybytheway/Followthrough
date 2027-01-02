// Created by Cory McCabe
import test, { type TestContext } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync, type SQLInputValue } from 'node:sqlite';
import ts from 'typescript';
import * as model from '../lib/model';
import * as validation from '../lib/validation';
import * as scheduler from '../lib/scheduler';
import * as actions from '../lib/actions';
import * as captureStatus from '../lib/capture-status';
import * as security from '../lib/calendar-security';
import * as origin from '../lib/app-origin';
import * as api from '../lib/basecamp-api';
import * as prerequisites from '../lib/task-prerequisites';
import * as workers from '../lib/bounded-workers';
import type * as Backend from '../lib/basecamp';
import type * as Connection from '../lib/basecamp-store';
import type * as Sync from '../lib/basecamp-sync';
import type * as Store from '../lib/store';

const cardUrl = 'https://3.basecamp.com/12/buckets/10/card_tables/cards/5';
const owner = 'alice';
const read = (file: string) =>
  readFileSync(new URL('../' + file, import.meta.url), 'utf8');

function requestUrl(input: Parameters<typeof fetch>[0]) {
  return typeof input === 'string'
    ? input
    : 'url' in input
      ? input.url
      : input.href;
}

function fixture(t: TestContext) {
  const db = new DatabaseSync(':memory:');
  t.after(() => db.close());
  const journal = JSON.parse(read('drizzle/meta/_journal.json'));
  for (const entry of journal.entries)
    db.exec(read('drizzle/' + entry.tag + '.sql'));
  class Query {
    constructor(
      readonly sql: string,
      readonly args: SQLInputValue[] = [],
    ) {}
    bind(...args: SQLInputValue[]) {
      return new Query(this.sql, args);
    }
    async run() {
      return {
        meta: {
          changes: Number(db.prepare(this.sql).run(...this.args).changes),
        },
      };
    }
    async first() {
      return db.prepare(this.sql).get(...this.args) ?? null;
    }
    async all() {
      return { results: db.prepare(this.sql).all(...this.args) };
    }
  }
  const env = {
    DB: {
      prepare: (sql: string) => new Query(sql),
      batch: (qs: Query[]) => Promise.all(qs.map((q) => q.run())),
    },
    CALENDAR_ENCRYPTION_KEY: 'ed'.repeat(32),
    BASECAMP_CLIENT_ID: 'client',
    BASECAMP_CLIENT_SECRET: 'private',
    CALENDAR_BACKGROUND_OWNER_ID: '',
  };
  const retained: Promise<unknown>[] = [];
  const deps: Record<string, unknown> = {
    'cloudflare:workers': {
      env,
      waitUntil: (p: Promise<unknown>) => retained.push(p),
    },
    './basecamp-api': api,
    './calendar-security': security,
    './app-origin': origin,
    './model': model,
    './validation': validation,
    './scheduler': scheduler,
    './actions': actions,
    './capture-status': captureStatus,
    './task-prerequisites': prerequisites,
    './bounded-workers': workers,
    './membership-mode': { membershipMode: async () => null },
    './calendar-store': {
      calendarFlags: async () => ({}),
      calendarConfig: () => env,
    },
    './openai-connection': { hasOpenAIConnection: async () => false },
    './email-connection': { emailCaptureStatus: async () => false },
  };
  function load<T>(name: string): T {
    const js = ts.transpileModule(read('lib/' + name + '.ts'), {
      compilerOptions: {
        module: ts.ModuleKind.CommonJS,
        target: ts.ScriptTarget.ES2022,
      },
    }).outputText;
    const exports = {};
    // Load only our local modules with the test D1 binding.
    // eslint-disable-next-line no-implied-eval
    new Function('require', 'exports', js)((key: string) => {
      assert.ok(key in deps, 'Unexpected import ' + key);
      return deps[key];
    }, exports);
    deps['./' + name] = exports;
    return exports as T;
  }
  const store = load<typeof Store>('store');
  const connection = load<typeof Connection>('basecamp-store');
  load('basecamp-send');
  const sync = load<typeof Sync>('basecamp-sync');
  const backend = load<typeof Backend>('basecamp');
  const workspace = actions.applyAction(model.initialWorkspace(), {
    action: 'create_task',
    task: {
      title: 'Fix map filters',
      projectId: 'project-1',
      notes: 'Persist <filters> & reports.',
      dueDate: '2030-01-16',
      source: 'Private <email> and unrelated context',
      steps: [
        { title: 'Reproduce', done: true },
        { title: 'Test cold launch', done: false },
      ],
    },
  }).workspace;
  function save(w: model.Workspace, who = owner) {
    db.prepare(
      'INSERT INTO workspaces VALUES (?,?,?,?) ON CONFLICT(owner_id) DO UPDATE SET document=excluded.document,revision=revision+1',
    ).run(who, 1, JSON.stringify(w), new Date().toISOString());
  }
  save(workspace);
  const task = workspace.tasks[0];
  const card: api.Card = {
    id: 5,
    title: 'Map',
    status: 'active',
    completed: false,
    content: '',
    due_on: null,
    steps: [],
    subtasks_count: 0,
    type: 'Kanban::Card',
    bucket: { id: 10, name: 'Demo' },
    parent: { id: 8, title: 'Doing', type: 'Kanban::Column', status: 'active' },
    updated_at: 'first',
  };
  const board = {
    id: 4,
    title: 'iOS',
    type: 'Kanban::Board',
    status: 'active',
    bucket: card.bucket,
    lists: [
      {
        id: 1,
        title: 'Upcoming',
        type: 'Kanban::DoneColumn',
        status: 'active',
      },
      { id: 2, title: 'Triage', type: 'Kanban::Triage', status: 'active' },
      { id: 3, title: 'Upcoming', type: 'Kanban::Column', status: 'active' },
    ],
  };
  const attempts: {
    path: string;
    method: string;
    key: string | null;
    payload: Record<string, string>;
  }[] = [];
  const controls = {
    identity: 900,
    fail: '',
    httpCode: 500,
    unchanged: false,
    expires: 3600,
    redirect: false,
    keysHonored: false,
    failOnce: false,
    loseCompletionReply: false,
    inlineSteps: Infinity,
    onRead: () => {},
  };
  const base = 'https://3.basecampapi.com/12/';
  const subtaskKeys = new Map<string, number>();
  const original = globalThis.fetch;
  t.after(() => {
    globalThis.fetch = original;
  });
  globalThis.fetch = async (raw, options = {}) => {
    const url = requestUrl(raw);
    assert.equal(options.redirect, 'error');
    const headers = new Headers(options.headers);
    assert.match(headers.get('User-Agent') ?? '', /Followthrough/);
    if (url === 'https://launchpad.37signals.com/authorization/token') {
      const body = options.body as URLSearchParams;
      assert.equal(body.get('client_secret'), 'private');
      if (body.has('code'))
        assert.equal(
          body.get('redirect_uri'),
          'https://followthrough.link/api/basecamp/callback',
        );
      else assert.equal(body.get('refresh_token'), 'initial-refresh');
      return Response.json({
        expires_in: controls.expires,
        access_token: 'secret-access',
        refresh_token: body.has('code') ? 'initial-refresh' : 'rotated-refresh',
      });
    }
    assert.equal(headers.get('Authorization'), 'Bearer secret-access');
    if (url === 'https://launchpad.37signals.com/authorization.json')
      return Response.json({
        identity: { id: controls.identity },
        accounts: [
          { id: 12, product: 'bc3', name: 'Team', href: base.slice(0, -1) },
          { id: 25, product: 'hey', name: 'Mail' },
        ],
      });
    assert.ok(url.startsWith(base));
    const path = url.slice(base.length);
    const responseHeaders = new Headers();
    if (controls.keysHonored)
      responseHeaders.set('Idempotency-Key-Honored', '?1');
    const method = options.method ?? 'GET';
    const payload = JSON.parse(
      typeof options.body === 'string' ? options.body : '{}',
    );
    attempts.push({
      path,
      method,
      payload,
      key: headers.get('Idempotency-Key'),
    });
    if (controls.fail === path) {
      if (controls.failOnce) controls.fail = '';
      return new Response('provider body never shared', {
        status: controls.httpCode,
        headers: controls.httpCode === 429 ? { 'Retry-After': '600' } : {},
      });
    }
    if (path === 'projects.json')
      return Response.json([], {
        headers: {
          Link:
            '<' +
            (controls.redirect ? 'https://example.invalid/' : base) +
            'projects.json?page=2>; rel="next"',
        },
      });
    if (path === 'projects.json?page=2')
      return Response.json([
        {
          id: 10,
          name: 'Demo',
          dock: [
            { id: 4, title: board.title, name: 'kanban_board', enabled: true },
            { id: 9, name: 'kanban_board', enabled: false },
          ],
        },
      ]);
    if (path === 'card_tables/4.json') controls.onRead();
    if (path === 'card_tables/4.json')
      return Response.json(board, { headers: responseHeaders });
    if (path === 'card_tables/cards/5.json' && method === 'GET') {
      controls.onRead();
      if (controls.unchanged && headers.get('If-None-Match') === '"open"')
        return new Response(null, { status: 304 });
      responseHeaders.set('ETag', '"open"');
      return Response.json(
        { ...card, steps: card.steps.slice(0, controls.inlineSteps) },
        { headers: responseHeaders },
      );
    }
    if (
      path === 'card_tables/lists/3/cards.json' ||
      path === 'card_tables/lists/2/cards.json' ||
      (path === 'card_tables/cards/5.json' && method === 'PUT')
    ) {
      Object.assign(card, payload);
      return Response.json(card, {
        status: method === 'PUT' ? 200 : 201,
        headers: responseHeaders,
      });
    }
    if (path === 'recordings/5/subtasks.json' && method === 'GET')
      return Response.json(card.steps);
    if (path === 'recordings/5/subtasks.json' && method === 'POST') {
      const key = controls.keysHonored && headers.get('Idempotency-Key');
      if (key && subtaskKeys.has(key)) {
        const prior = card.steps.find((s) => s.id === subtaskKeys.get(key));
        if (!prior) return new Response(null, { status: 404 });
        responseHeaders.set('Idempotent-Replayed', 'true');
        return Response.json(prior, { status: 201, headers: responseHeaders });
      }
      const step = {
        id: card.steps.length + 30,
        title: payload.title,
        completed: false,
      };
      card.steps.push(step);
      if (key) subtaskKeys.set(key, step.id);
      card.subtasks_count++;
      return Response.json(step, { status: 201, headers: responseHeaders });
    }
    const completion = path.match(/^subtasks\/(\d+)\/completion\.json$/);
    if (completion && (method === 'POST' || method === 'DELETE')) {
      const step = card.steps.find((s) => s.id === Number(completion[1]));
      assert.ok(step);
      step.completed = method === 'POST';
      if (controls.loseCompletionReply) throw new Error('Lost reply');
      return new Response(null, { status: 204, headers: responseHeaders });
    }
    throw new Error('Unexpected ' + path);
  };
  type Reply = {
    authorizeUrl: string;
    preview: Awaited<
      ReturnType<typeof import('../lib/basecamp-send').planCard>
    >['preview'];
    link: { phase: string; url: string; problem?: string } | null;
    accounts: api.Account[];
    boards: api.Board[];
    defaultBoard: string;
  };
  async function call(
    action: string,
    fields: Record<string, unknown> = {},
    who = owner,
  ) {
    const result = await backend.basecampResponse(who, {
      action,
      taskId: task.id,
      expectedUpdatedAt: task.updatedAt,
      accountId: '12',
      projectId: '10',
      boardId: '4',
      ...fields,
    });
    assert.equal(result.headers.get('Cache-Control'), 'no-store');
    return (await result.json()) as Reply;
  }
  async function connect() {
    const { authorizeUrl } = await call('connect');
    const query = new URLSearchParams({
      state: new URL(authorizeUrl).searchParams.get('state')!,
      code: 'one-time',
    });
    await connection.finishBasecamp(owner, query);
    return query;
  }
  async function send(fields: Record<string, unknown> = {}) {
    const { preview } = await call('preview', fields);
    return call('send', { ...fields, fingerprint: preview.fingerprint });
  }
  return {
    db,
    backend,
    workspace,
    task,
    card,
    call,
    send,
    board,
    attempts,
    controls,
    connect,
    connection,
    save,
    store,
    sync,
    env,
  };
}

void test('only the original workspace can register the encrypted Basecamp client from the signed-in website', async (t) => {
  const f = fixture(t);
  f.env.CALENDAR_BACKGROUND_OWNER_ID = owner;
  f.env.BASECAMP_CLIENT_ID = '';
  f.env.BASECAMP_CLIENT_SECRET = '';
  const input = {
    action: 'register',
    clientId: 'sample-app-registration',
    clientSecret: 'fictional-client-secret',
  };
  await assert.rejects(f.backend.basecampResponse('other', input, true), {
    status: 403,
  });
  await assert.rejects(f.backend.basecampResponse(owner, input, false));
  const reply = (await (
    await f.backend.basecampResponse(owner, input, true)
  ).json()) as { authorizeUrl: string };
  assert.equal(
    new URL(reply.authorizeUrl).searchParams.get('client_id'),
    input.clientId,
  );
  assert.equal(
    new URL(reply.authorizeUrl).searchParams.get('redirect_uri'),
    'https://followthrough.link/api/basecamp/callback',
  );
  assert.equal(await f.connection.configured('other'), false);
  assert.equal(await f.connection.configured(owner), true);
  const result = await (
    await f.backend.basecampResponse(owner, { action: 'connection' }, true)
  ).text();
  const row = f.db
    .prepare('SELECT registration FROM basecamp_connections')
    .get();
  assert.match(String(row?.registration), /^v1\./);
  assert.doesNotMatch(
    result + JSON.stringify(row),
    /sample-app-registration|fictional-client-secret/,
  );
  await f.call('disconnect');
  assert.equal(await f.connection.configured(owner), false);
});

void test('the original workspace finds iOS App on connect and sends new cards to native Triage even with Upcoming present', async (t) => {
  const f = fixture(t);
  f.env.CALENDAR_BACKGROUND_OWNER_ID = owner;
  f.board.title = 'iOS App';
  await f.connect();
  assert.equal((await f.call('status')).defaultBoard, '4');
  assert.equal((await f.call('preview')).preview.column, 'Triage');
  assert.ok(f.attempts.every((x) => x.method === 'GET'));
  await f.send();
  assert.equal(
    f.attempts.find((x) => x.method === 'POST')?.path,
    'card_tables/lists/2/cards.json',
  );
  assert.equal((await f.call('status')).link?.url, cardUrl);
});

void test('missing Triage or a different table cannot silently send a new iOS App card to Upcoming', async (t) => {
  const f = fixture(t);
  f.env.CALENDAR_BACKGROUND_OWNER_ID = owner;
  await f.connect();
  assert.deepEqual((await f.call('boards')).boards, []);
  await assert.rejects(f.call('preview'), /iOS App/);
  f.board.title = 'iOS App';
  f.board.lists[1].status = 'archived';
  await assert.rejects(f.call('preview'), /Triage/);
  assert.ok(f.attempts.every((x) => x.method === 'GET'));
  await assert.rejects(f.send({ cardUrl }), /only creates new cards/);
  assert.equal(f.card.parent.title, 'Doing');
  assert.ok(!f.attempts.some((x) => x.path.includes('/lists/')));
});

void test('OAuth is single use and owner scoped, stores encrypted refresh tokens, and limits pagination to the account', async (t) => {
  const f = fixture(t);
  const { authorizeUrl } = await f.call('connect');
  const url = new URL(authorizeUrl);
  assert.equal(url.origin, 'https://launchpad.37signals.com');
  assert.ok(!authorizeUrl.includes('private'));
  const query = new URLSearchParams({
    state: url.searchParams.get('state')!,
    code: 'one-time',
  });
  await assert.rejects(
    f.connection.finishBasecamp('someone-else', query),
    /same Followthrough/,
  );
  f.controls.expires = 60;
  await f.connection.finishBasecamp(owner, query);
  await assert.rejects(
    f.connection.finishBasecamp(owner, query),
    /same Followthrough/,
  );
  const state = await f.call('status');
  assert.deepEqual(state.accounts, [{ id: '12', name: 'Team' }]);
  assert.doesNotMatch(JSON.stringify(state), /access|refresh|private/);
  const row = f.db
    .prepare('SELECT credentials FROM basecamp_connections')
    .get()!;
  assert.doesNotMatch(String(row.credentials), /secret-access|initial-refresh/);
  f.controls.expires = 3600;
  assert.deepEqual((await f.call('boards')).boards, [
    { id: '4', name: 'Demo · iOS', projectId: '10', title: 'iOS' },
  ]);
  assert.equal(
    (await f.connection.storedCredentials(owner))?.refresh,
    'rotated-refresh',
  );
  f.controls.redirect = true;
  await assert.rejects(f.call('boards'), /page link/);
  await assert.rejects(
    f.call('boards', { accountId: '25' }),
    /connected Basecamp/,
  );
});

void test('new card uses an open column, real steps and deadline, remembers the board and excludes original input by default', async (t) => {
  const f = fixture(t);
  await f.connect();
  const { preview } = await f.call('preview');
  assert.ok(!f.attempts.some((a) => a.method !== 'GET'));
  const result = await f.call('send', { fingerprint: preview.fingerprint });
  assert.equal(result.link?.url, cardUrl);
  assert.equal(result.defaultBoard, '4');
  assert.deepEqual(f.attempts.find((a) => a.method === 'POST')?.payload, {
    title: f.task.title,
    content: '<div>Persist &lt;filters&gt; &amp; reports.</div>',
    due_on: '2030-01-16',
  });
  assert.doesNotMatch(JSON.stringify(f.attempts), /Private|webhook|email/);
  assert.deepEqual(
    f.card.steps.map((s) => s.completed),
    [true, false],
  );
  await assert.rejects(
    f.call('send', { fingerprint: preview.fingerprint }),
    /already has/,
  );
  assert.equal(
    f.attempts.filter((a) => a.path.endsWith('/cards.json')).length,
    1,
  );
  f.save(f.workspace, 'other');
  assert.equal((await f.call('status', {}, 'other')).link, null);
  assert.deepEqual((await f.call('status', {}, 'other')).accounts, []);
});

void test('an existing card URL cannot be used to preview, send or redirect a retry', async (t) => {
  const f = fixture(t);
  await f.connect();
  const { preview } = await f.call('preview');
  await assert.rejects(
    f.call('preview', { cardUrl }),
    /only creates new cards/,
  );
  await assert.rejects(
    f.call('send', { cardUrl, fingerprint: preview.fingerprint }),
    /only creates new cards/,
  );
  await assert.rejects(f.call('resume', { cardUrl }), /No interrupted/);
  assert.ok(f.attempts.every((a) => a.method === 'GET'));
  assert.equal((await f.call('status')).link, null);
});

void test('changing original input or the board invalidates the one-screen preview before any write', async (t) => {
  const f = fixture(t);
  await f.connect();
  const { preview } = await f.call('preview');
  assert.equal(preview.source, '');
  await assert.rejects(
    f.call('send', { includeSource: true, fingerprint: preview.fingerprint }),
    /changed/,
  );
  f.board.title = 'Another board';
  await assert.rejects(
    f.call('send', { fingerprint: preview.fingerprint }),
    /changed/,
  );
  assert.ok(f.attempts.every((a) => a.method === 'GET'));
  await f.send({ includeSource: true });
  const post = f.attempts.find((a) => a.path.endsWith('/cards.json'))!;
  assert.match(post.payload.content, /Private &lt;email&gt;/);
  assert.equal(f.card.steps.length, 2);
  assert.ok(!f.attempts.some((a) => a.method === 'PUT'));
});

void test('native settings can read connection status without a selected task or registration details', async (t) => {
  const f = fixture(t);
  await f.connect();
  const response = await f.backend.basecampResponse(owner, {
    action: 'connection',
  });
  const info = (await response.json()) as Record<string, unknown>;
  assert.equal(info.connected, true);
  assert.equal(info.configured, true);
  assert.equal(info.callback, undefined);
  assert.doesNotMatch(
    JSON.stringify(info),
    /secret|access|refresh|clientId|clientSecret/,
  );
});

void test('incomplete sends resume on the same card and restore checks without duplicate subtasks', async (t) => {
  const f = fixture(t);
  await f.connect();
  f.controls.fail = 'subtasks/30/completion.json';
  await assert.rejects(f.send(), /Couldn’t reach/);
  assert.equal((await f.call('status')).link?.phase, 'sending');
  f.controls.fail = '';
  await assert.rejects(
    f.call('resume', { cardUrl: cardUrl + '7' }),
    /No interrupted/,
  );
  f.card.content = '<div>Team update</div>';
  await f.call('resume', { cardUrl });
  await assert.rejects(f.call('resume', { cardUrl }), /No interrupted/);
  assert.equal(f.card.content, '<div>Team update</div>');
  assert.ok(!f.attempts.some((a) => a.method === 'PUT'));
  assert.deepEqual(
    f.card.steps.map((s) => s.completed),
    [true, false],
  );
  assert.equal(
    f.attempts.filter((a) => a.path.endsWith('/cards.json')).length,
    1,
  );
  assert.equal((await f.call('status')).link?.phase, 'linked');
  const link = await f.connection.readLink(owner, f.task.id);
  assert.deepEqual(JSON.parse(link!.step_map!), {
    [f.task.steps[0].id]: { id: '30', done: true },
    [f.task.steps[1].id]: { id: '31', done: false },
  });
});

void test('a lost create response blocks a second POST, explicit unlink leaves the card alone', async (t) => {
  const f = fixture(t);
  await f.connect();
  f.controls.fail = 'card_tables/lists/3/cards.json';
  await assert.rejects(f.send(), /Couldn’t reach/);
  assert.equal((await f.call('status')).link?.phase, 'creating');
  await assert.rejects(f.send(), /already has/);
  assert.equal(f.attempts.filter((a) => a.method === 'POST').length, 1);
  assert.equal((await f.call('unlink', { cardUrl: '' })).link, null);
  assert.ok(!f.attempts.some((a) => a.method === 'DELETE'));
});

void test('Basecamp checks only the sent step by ID, even after renames, reordering and a duplicate title', async (t) => {
  const f = fixture(t);
  f.task.steps[0].done = false;
  f.save(f.workspace);
  await f.connect();
  await f.send();
  f.attempts.length = 0;
  await f.sync.checkBasecampLinks();
  assert.deepEqual(
    f.attempts.map((a) => a.path),
    ['card_tables/cards/5.json'],
  );
  const first = await f.store.readWorkspace(owner);
  assert.equal(first.revision, 2);
  const [a, b] = first.workspace.tasks[0].steps;
  const edited = { ...b, title: 'Edited locally' };
  first.workspace.tasks[0].steps = [edited, a];
  f.save(first.workspace);
  f.card.steps[1].title = 'Renamed on the board';
  f.card.steps[1].completed = true;
  f.card.steps.unshift({ id: 99, title: a.title, completed: true });
  f.card.subtasks_count++;
  f.controls.unchanged = true;
  await f.call('check');
  const synced = await f.store.readWorkspace(owner);
  assert.deepEqual(synced.workspace.tasks[0].steps, [
    { ...edited, done: true },
    a,
  ]);
  assert.equal(synced.workspace.tasks[0].status, 'ready');
  f.card.steps[2].completed = false;
  await f.call('check');
  const reopened = await f.store.readWorkspace(owner);
  assert.deepEqual(reopened.workspace.tasks[0].steps, [edited, a]);
  assert.equal(reopened.revision, synced.revision + 1);
  await f.call('check');
  assert.equal(
    (await f.store.readWorkspace(owner)).revision,
    reopened.revision,
  );
  assert.ok(f.attempts.every((x) => x.method === 'GET'));
});

void test('local checks and unchecks change only the matching subtask completions, once', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.attempts.length = 0;
  f.task.steps[0].done = false;
  f.task.steps[1].done = true;
  f.save(f.workspace);
  f.card.steps.reverse();
  await f.sync.checkBasecampLinks();
  assert.deepEqual(
    f.card.steps.map((s) => s.completed),
    [true, false],
  );
  assert.equal(f.card.completed, false);
  await f.call('check');
  assert.deepEqual(
    f.attempts.filter((a) => a.method !== 'GET').map((a) => [a.method, a.path]),
    [
      ['DELETE', 'subtasks/30/completion.json'],
      ['POST', 'subtasks/31/completion.json'],
    ],
  );
  assert.equal((await f.store.readWorkspace(owner)).revision, 2);

  f.card.steps[0].completed = false;
  f.task.steps[0].done = true;
  f.save(f.workspace);
  await f.call('check');
  const task = (await f.store.readWorkspace(owner)).workspace.tasks[0];
  assert.deepEqual(
    task.steps.map((s) => s.done),
    [true, false],
  );
  assert.deepEqual(
    f.card.steps.map((s) => s.completed),
    [false, true],
  );
});

void test('matching changes on both sides are remembered without echoing or losing a later undo', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.attempts.length = 0;
  f.task.steps[1].done = f.card.steps[1].completed = true;
  f.save(f.workspace);
  await f.call('check');
  assert.equal((await f.store.readWorkspace(owner)).revision, 2);
  f.controls.unchanged = true;
  f.card.steps[1].completed = false;
  await f.call('check');
  assert.equal(
    (await f.store.readWorkspace(owner)).workspace.tasks[0].steps[1].done,
    false,
  );
  assert.ok(f.attempts.every((a) => a.method === 'GET'));
});

void test('completing a task locally without step edits never contacts Basecamp or reopens its checks', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.attempts.length = 0;
  await f.store.mutate(owner, {
    action: 'complete_task',
    id: f.task.id,
    requestId: crypto.randomUUID(),
  });
  await f.sync.checkBasecampLinks();
  assert.equal(
    (await f.connection.readLink(owner, f.task.id))?.phase,
    'finished',
  );
  assert.equal(f.card.completed, false);
  f.save(f.workspace);
  f.card.completed = true;
  await f.sync.checkBasecampLinks();
  assert.equal(
    (await f.store.readWorkspace(owner)).workspace.tasks[0].status,
    'ready',
  );
  assert.deepEqual(f.attempts, []);
});

void test('finishing locally sends the last explicit check without moving the card or changing other steps', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.attempts.length = 0;
  f.card.steps[0].completed = false;
  await f.store.mutate(owner, {
    action: 'update_task',
    id: f.task.id,
    task: { steps: f.task.steps.map((s) => ({ ...s, done: true })) },
    requestId: crypto.randomUUID(),
  });
  await f.store.mutate(owner, {
    action: 'complete_task',
    id: f.task.id,
    requestId: crypto.randomUUID(),
  });
  await f.sync.checkBasecampLinks();
  assert.deepEqual(
    f.attempts.filter((a) => a.method !== 'GET').map((a) => a.path),
    ['subtasks/31/completion.json'],
  );
  assert.deepEqual(
    f.card.steps.map((s) => s.completed),
    [false, true],
  );
  assert.equal(f.card.completed, false);
  const link = await f.connection.readLink(owner, f.task.id);
  assert.equal(link?.phase, 'finished');
  assert.equal(link?.step_map, null);
});

void test('a final local uncheck survives rate limiting and does not reopen or move the card', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.card.steps[1].completed = true; // A teammate edited a different step.
  f.task.steps[0].done = false;
  f.task.status = 'done';
  f.save(f.workspace);
  f.controls.fail = 'subtasks/30/completion.json';
  f.controls.httpCode = 429;
  await f.sync.checkBasecampLinks();
  assert.ok((await f.connection.readLink(owner, f.task.id))?.step_map);
  f.controls.fail = '';
  f.db.exec('UPDATE basecamp_links SET next_check=0');
  await f.sync.checkBasecampLinks();
  assert.equal(f.card.steps[0].completed, false);
  assert.equal(f.card.steps[1].completed, true);
  assert.equal(f.card.completed, false);
  assert.equal((await f.call('status')).link?.phase, 'finished');
});

void test('a denied final step waits for board verification without moving the card', async (t) => {
  const f = fixture(t);
  f.env.CALENDAR_BACKGROUND_OWNER_ID = owner;
  f.board.title = 'iOS App';
  await f.connect();
  await f.send();
  f.task.steps[1].done = true;
  f.task.status = 'done';
  f.save(f.workspace);
  f.controls.fail = 'subtasks/31/completion.json';
  f.controls.httpCode = 403;
  await f.sync.checkBasecampLinks();
  f.controls.fail = '';
  f.attempts.length = 0;
  await f.sync.checkBasecampLinks();
  assert.deepEqual(f.attempts, []);
  await f.backend.basecampResponse(owner, { action: 'verifyBoard' }, true);
  await f.sync.checkBasecampLinks();
  assert.ok(f.card.steps.every((s) => s.completed));
  assert.equal(f.card.completed, false);
  assert.equal((await f.call('status')).link?.phase, 'finished');
});

void test('a lost response with no local undo is confirmed without repeating the write', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.task.steps[1].done = true;
  f.save(f.workspace);
  f.controls.loseCompletionReply = true;
  await f.sync.checkBasecampLinks();
  f.controls.loseCompletionReply = false;
  f.attempts.length = 0;
  await f.call('check');
  assert.ok(f.attempts.every((a) => a.method === 'GET'));
  assert.equal(f.card.completed, false);
  const task = (await f.store.readWorkspace(owner)).workspace.tasks[0];
  assert.equal(task.status, 'ready');
  assert.ok(task.steps.every((s) => s.done));
});

for (const index of [0, 1]) {
  void test(
    'an undo wins after a lost ' + (index ? 'check' : 'uncheck') + ' reply',
    async (t) => {
      const f = fixture(t);
      await f.connect();
      await f.send();
      const step = f.task.steps[index];
      const original = step.done;
      step.done = !original;
      f.save(f.workspace);
      f.controls.loseCompletionReply = true;
      await f.sync.checkBasecampLinks();
      assert.equal(f.card.steps[index].completed, !original);
      f.controls.loseCompletionReply = false;
      step.done = original;
      f.save(f.workspace);
      await f.call('check');
      assert.equal(
        (await f.store.readWorkspace(owner)).workspace.tasks[0].steps[index]
          .done,
        original,
      );
      assert.equal(f.card.steps[index].completed, original);
      f.attempts.length = 0;
      f.card.steps[index].completed = !original;
      await f.call('check');
      assert.equal(
        (await f.store.readWorkspace(owner)).workspace.tasks[0].steps[index]
          .done,
        !original,
      );
      assert.ok(f.attempts.every((a) => a.method === 'GET'));
    },
  );
}

for (const code of [429, 503]) {
  void test(
    'Done waits for the final truncated checklist after HTTP ' + code,
    async (t) => {
      const f = fixture(t);
      await f.connect();
      await f.send();
      f.attempts.length = 0;
      f.card.steps[1].completed = true;
      f.card.completed = true;
      f.controls.inlineSteps = 1;
      f.controls.fail = 'recordings/5/subtasks.json';
      f.controls.httpCode = code;
      const start = Date.now();
      await f.sync.checkBasecampLinks();
      const link = await f.connection.readLink(owner, f.task.id);
      assert.equal(link?.phase, 'linked');
      assert.ok(link?.step_map);
      if (code === 429) {
        const row = f.db
          .prepare('SELECT next_check FROM basecamp_links')
          .get()!;
        assert.ok(Number(row.next_check) >= start + 600000);
      }
      f.controls.fail = '';
      f.db.exec('UPDATE basecamp_links SET next_check=0');
      await f.sync.checkBasecampLinks();
      const task = (await f.store.readWorkspace(owner)).workspace.tasks[0];
      assert.equal(task.steps[1].done, true);
      assert.equal(task.status, 'done');
      assert.equal((await f.call('status')).link?.phase, 'finished');
      assert.ok(f.attempts.every((a) => a.method === 'GET'));
    },
  );
}

for (const code of [403, 404, 422]) {
  void test(
    'HTTP ' + code + ' pauses only the rejected write until access is restored',
    async (t) => {
      const f = fixture(t);
      await f.connect();
      await f.send();
      f.attempts.length = 0;
      f.task.steps[0].done = false;
      f.task.steps[1].done = true;
      f.save(f.workspace);
      f.controls.fail = 'subtasks/30/completion.json';
      f.controls.httpCode = code;
      await f.sync.checkBasecampLinks();
      const link = await f.connection.readLink(owner, f.task.id);
      assert.ok(link && link.next_check <= Date.now() + 60_000);
      f.card.steps[1].completed = false;
      f.db.exec('UPDATE basecamp_links SET next_check=0');
      await f.sync.checkBasecampLinks();
      assert.equal(f.attempts.filter((a) => a.method === 'DELETE').length, 1);
      assert.equal(f.attempts.filter((a) => a.method === 'POST').length, 1);
      assert.match((await f.call('status')).link?.problem ?? '', /subtask/);
      const task = (await f.store.readWorkspace(owner)).workspace.tasks[0];
      assert.deepEqual(
        task.steps.map((s) => s.done),
        [false, false],
      );
      f.controls.fail = '';
      await f.connect();
      await f.call('check');
      assert.equal(f.card.steps[0].completed, false);
      assert.equal((await f.call('status')).link?.problem, null);
    },
  );
}

void test('a rate limit preserves earlier writes and retries only the outstanding check', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.attempts.length = 0;
  f.task.steps[0].done = false;
  f.task.steps[1].done = true;
  f.save(f.workspace);
  f.controls.fail = 'subtasks/31/completion.json';
  f.controls.httpCode = 429;
  const now = Date.now();
  await f.sync.checkBasecampLinks();
  const time = f.db.prepare('SELECT next_check FROM basecamp_links').get()!;
  assert.ok(Number(time.next_check) >= now + 600000);
  assert.deepEqual(
    f.card.steps.map((s) => s.completed),
    [false, false],
  );
  // A teammate rechecks the first step while the second is waiting.
  f.card.steps[0].completed = true;
  f.controls.fail = '';
  f.db.exec('UPDATE basecamp_links SET next_check=0');
  await f.sync.checkBasecampLinks();
  assert.ok(f.card.steps.every((s) => s.completed));
  assert.ok(
    (await f.store.readWorkspace(owner)).workspace.tasks[0].steps.every(
      (s) => s.done,
    ),
  );
  assert.equal(f.attempts.filter((a) => a.method === 'DELETE').length, 1);
});

void test('a denied subtask write cannot pause card completion or undo a local edit', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.task.steps[0].done = false;
  f.save(f.workspace);
  f.controls.fail = 'subtasks/30/completion.json';
  f.controls.httpCode = 403;
  await f.sync.checkBasecampLinks();
  assert.match((await f.call('status')).link?.problem ?? '', /subtask/);
  const time = f.db.prepare('SELECT next_check FROM basecamp_links').get()!;
  assert.ok(Number(time.next_check) < Number.MAX_SAFE_INTEGER);
  f.attempts.length = 0;
  f.card.completed = true;
  f.db.exec('UPDATE basecamp_links SET next_check=0');
  await f.sync.checkBasecampLinks();
  const task = (await f.store.readWorkspace(owner)).workspace.tasks[0];
  assert.equal(task.status, 'done');
  assert.equal(task.steps[0].done, false);
  assert.ok(f.attempts.every((a) => a.method === 'GET'));
});

void test('a local edit during a card read cancels stale outgoing checks', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.attempts.length = 0;
  f.task.steps[1].done = true;
  f.save(f.workspace);
  f.controls.onRead = () => {
    f.task.steps[1].done = false;
    f.save(f.workspace);
  };
  await f.call('check');
  assert.ok(f.attempts.every((a) => a.method === 'GET'));
  assert.equal(f.card.steps[1].completed, false);
});

void test('ID-only pairs first read Basecamp, then sync without guessing by name', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.db
    .prepare('UPDATE basecamp_links SET step_map=?')
    .run(JSON.stringify({ [f.task.steps[0].id]: '30' }));
  f.card.steps[0].completed = false;
  f.attempts.length = 0;
  await f.call('check');
  const task = (await f.store.readWorkspace(owner)).workspace.tasks[0];
  assert.equal(task.steps[0].done, false);
  assert.ok(f.attempts.every((a) => a.method === 'GET'));
  f.task.steps[1].done = true;
  f.save(f.workspace);
  await f.call('check');
  assert.deepEqual(
    f.card.steps.map((s) => s.completed),
    [true, false],
  );
});

void test('an archived or unavailable subtask never blocks checks for Done', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.card.steps[1].completed = true;
  f.card.steps[1].status = 'archived';
  await f.call('check');
  assert.equal((await f.store.readWorkspace(owner)).revision, 1);

  f.card.steps = [];
  f.controls.fail = 'recordings/5/subtasks.json';
  f.controls.httpCode = 403;
  f.db.exec('UPDATE basecamp_links SET next_check=0');
  await f.sync.checkBasecampLinks();
  const time = f.db.prepare('SELECT next_check FROM basecamp_links').get()!;
  assert.ok(Number(time.next_check) < Number.MAX_SAFE_INTEGER);
  f.card.completed = true;
  f.db.exec('UPDATE basecamp_links SET next_check=0');
  await f.sync.checkBasecampLinks();
  const task = (await f.store.readWorkspace(owner)).workspace.tasks[0];
  assert.equal(task.status, 'done');
  assert.equal(task.steps[1].done, false);
});

void test('an old link without step IDs never guesses by title or position', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.db.exec('UPDATE basecamp_links SET step_map=NULL');
  f.card.steps[1].completed = true;
  await f.sync.checkBasecampLinks();
  assert.equal((await f.store.readWorkspace(owner)).revision, 1);
  f.card.completed = true;
  await f.call('check');
  const task = (await f.store.readWorkspace(owner)).workspace.tasks[0];
  assert.equal(task.status, 'done');
  assert.equal(task.steps[1].done, false);
});

void test('a concurrent edit retried with Done and a new checkmark keeps the edit and saves both changes together', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.card.steps[1].completed = true;
  f.controls.onRead = () => {
    f.task.notes = 'Edited during sync';
    f.save(f.workspace);
  };
  await assert.rejects(f.call('check'), { status: 409 });
  f.controls.onRead = () => {};
  f.card.completed = true;
  await f.call('check');
  const state = await f.store.readWorkspace(owner);
  const task = state.workspace.tasks[0];
  assert.equal(state.revision, 3);
  assert.equal(task.notes, f.task.notes);
  assert.equal(task.steps[1].done, true);
  assert.equal(task.status, 'done');
  assert.equal((await f.connection.readLink(owner, task.id))?.step_map, null);
});

void test('all subtasks can finish before the card moves to Done', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.card.steps.forEach((s) => (s.completed = true));
  f.card.parent.title = 'Done';
  await f.sync.checkBasecampLinks();
  const progress = await f.store.readWorkspace(owner);
  assert.ok(progress.workspace.tasks[0].steps.every((s) => s.done));
  assert.equal(progress.workspace.tasks[0].status, 'ready');
  assert.equal(progress.revision, 2);
  f.controls.unchanged = true;
  await f.call('check');
  assert.equal(
    (await f.store.readWorkspace(owner)).workspace.tasks[0].status,
    'ready',
  );
  f.card.completed = true;
  f.card.parent.title = 'Shipped';
  f.controls.unchanged = false;
  f.db.exec('UPDATE basecamp_links SET next_check=0');
  await f.sync.checkBasecampLinks();
  const state = await f.store.readWorkspace(owner);
  assert.equal(state.workspace.tasks[0].status, 'done');
  assert.ok(state.workspace.tasks[0].completedAt);
  assert.equal(state.revision, 3);
  assert.equal((await f.call('status')).link?.phase, 'finished');
  f.save(f.workspace);
  await f.sync.checkBasecampLinks();
  assert.equal(
    (await f.store.readWorkspace(owner)).workspace.tasks[0].status,
    'ready',
  );
});

void test('Done respects blockers and concurrent changes, then succeeds on a later background check', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.card.completed = true;
  f.card.steps[1].completed = true;
  f.task.blockers = ['unfinished'];
  f.save(f.workspace);
  await f.sync.checkBasecampLinks();
  assert.match((await f.call('status')).link?.problem ?? '', /blocking/);
  assert.ok(
    (await f.store.readWorkspace(owner)).workspace.tasks[0].steps[1].done,
  );
  f.task.blockers = [];
  f.save(f.workspace);
  f.controls.onRead = () => {
    f.save(f.workspace);
  };
  await assert.rejects(f.call('check'), { status: 409 });
  assert.equal(
    (await f.store.readWorkspace(owner)).workspace.tasks[0].status,
    'ready',
  );
  f.controls.onRead = () => {};
  await f.call('check');
  assert.equal(
    (await f.store.readWorkspace(owner)).workspace.tasks[0].status,
    'done',
  );
});

void test('inaccessible cards fail closed, disconnect erases credentials and stops polling', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.controls.fail = 'card_tables/cards/5.json';
  f.controls.httpCode = 403;
  await f.sync.checkBasecampLinks();
  assert.match((await f.call('status')).link?.problem ?? '', /cannot perform/);
  assert.equal(
    (await f.store.readWorkspace(owner)).workspace.tasks[0].status,
    'ready',
  );
  await f.call('disconnect');
  assert.equal(await f.connection.storedCredentials(owner), null);
  assert.equal(await f.connection.readLink(owner, f.task.id), null);
  const count = f.attempts.length;
  await f.sync.checkBasecampLinks();
  assert.equal(f.attempts.length, count);
});

void test('retry uses the same create key only when Basecamp confirms support', async (t) => {
  const f = fixture(t);
  await f.connect();
  f.controls.keysHonored = true;
  f.controls.failOnce = true;
  f.controls.fail = 'card_tables/lists/3/cards.json';
  await f.send();
  const creates = f.attempts.filter((a) => a.path.endsWith('/cards.json'));
  assert.equal(creates.length, 2);
  assert.ok(creates[0].key);
  assert.equal(creates[0].key, creates[1].key);
  assert.deepEqual(creates[0].payload, creates[1].payload);
  const steps = f.attempts.filter((a) => a.path.endsWith('/subtasks.json'));
  assert.notEqual(steps[0].key, steps[1].key);
  assert.equal(
    f.attempts.find((a) => a.path.endsWith('completion.json'))?.key,
    null,
  );
});

void test('provider rate limits delay background work, and archived cards never complete tasks', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.controls.fail = 'card_tables/cards/5.json';
  f.controls.httpCode = 429;
  const start = Date.now();
  await f.sync.checkBasecampLinks();
  const time = f.db.prepare('SELECT next_check FROM basecamp_links').get()!;
  assert.ok(Number(time.next_check) >= start + 600000);
  f.controls.fail = '';
  f.card.status = 'archived';
  f.card.completed = true;
  await assert.rejects(f.call('check'), /no longer active/);
  assert.equal(
    (await f.store.readWorkspace(owner)).workspace.tasks[0].status,
    'ready',
  );
});

void test('a stale task cannot be sent before or during creation', async (t) => {
  const f = fixture(t);
  await f.connect();
  await assert.rejects(
    f.call('preview', { expectedUpdatedAt: 'stale' }),
    /task changed/,
  );
  const { preview } = await f.call('preview');
  f.controls.onRead = () => {
    f.task.updatedAt = 'changed';
    f.save(f.workspace);
  };
  await assert.rejects(
    f.call('send', { fingerprint: preview.fingerprint }),
    /task changed/,
  );
  assert.ok(f.attempts.every((a) => a.method === 'GET'));
});

function configureTriageWorkspace(f: ReturnType<typeof fixture>) {
  f.env.CALENDAR_BACKGROUND_OWNER_ID = owner;
  f.board.title = 'iOS App';
}

async function assertTransferCleared(f: ReturnType<typeof fixture>) {
  const link = await f.connection.readLink(owner, f.task.id);
  assert.ok(link);
  assert.equal(link.step_plan, null);
  assert.equal(link.step_ids, null);
  assert.equal(link.pending_completion, null);
}

void test('moving a created card to Done still completes the task after a subtask transfer fails', async (t) => {
  const f = fixture(t);
  configureTriageWorkspace(f);
  await f.connect();
  f.controls.fail = 'subtasks/30/completion.json';
  await assert.rejects(f.send(), /Couldn’t reach/);
  f.controls.fail = '';
  f.card.completed = true;
  await f.sync.checkBasecampLinks();
  await assertTransferCleared(f);
  assert.equal(
    (await f.store.readWorkspace(owner)).workspace.tasks[0].status,
    'done',
  );
});

void test('retry never posts a subtask added after the user approved the card', async (t) => {
  const f = fixture(t);
  configureTriageWorkspace(f);
  await f.connect();
  const original = (await f.call('preview')).preview.steps;
  f.controls.fail = 'subtasks/30/completion.json';
  await assert.rejects(f.send());
  f.controls.fail = '';
  await f.sync.checkBasecampLinks();
  const link = await f.connection.readLink(owner, f.task.id);
  assert.equal(link?.phase, 'sending');
  assert.equal(link.pending_completion, '30');
  assert.equal(link.step_ids, '{"ids":["30"]}');
  assert.match(link.step_plan ?? '', /^v1\./);
  assert.ok(!link.step_plan?.includes(original[0].title));
  const newer = actions.applyAction(
    f.workspace,
    {
      action: 'update_task',
      id: f.task.id,
      task: {
        steps: [
          { ...f.task.steps[0], done: false },
          { ...f.task.steps[1], title: 'Private edit', done: true },
          { title: 'New private item', done: false },
        ],
      },
    },
    Date.now() + 1500,
  ).workspace;
  assert.notEqual(f.task.updatedAt, newer.tasks[0].updatedAt);
  f.save(newer);
  const resumed = await f.call('resume', {
    cardUrl,
    expectedUpdatedAt: newer.tasks[0].updatedAt,
  });
  assert.equal(resumed.link?.phase, 'linked');
  assert.deepEqual(
    f.card.steps.map((s) => [s.title, s.completed]),
    original.map((s) => [s.title, s.done]),
  );
  await assertTransferCleared(f);
});

void test('successful access revalidation makes paused links eligible to sync again', async (t) => {
  const f = fixture(t);
  configureTriageWorkspace(f);
  await f.connect();
  await f.send();
  f.controls.fail = 'card_tables/cards/5.json';
  f.controls.httpCode = 403;
  await f.sync.checkBasecampLinks();
  f.controls.fail = '';
  f.card.completed = true;

  f.db
    .prepare(
      "INSERT INTO basecamp_links (owner_id,task_id,account_id,project_id,board_id,card_id,phase,linked_at,next_check) VALUES (?,?,?,?,?,?,'linked',0,?)",
    )
    .run(owner, 'other-board', '12', '10', '6', '7', f.connection.pausedCheck);
  await f.backend.basecampResponse(owner, { action: 'verifyBoard' }, true);
  assert.equal(
    (await f.connection.readLink(owner, 'other-board'))?.next_check,
    f.connection.pausedCheck,
  );

  await f.sync.checkBasecampLinks();
  assert.equal(
    (await f.store.readWorkspace(owner)).workspace.tasks[0].status,
    'done',
  );
});

void test('reconnecting with the same identity restores paused transfers and preserves the card', async (t) => {
  const f = fixture(t);
  await f.connect();
  f.controls.fail = 'subtasks/30/completion.json';
  await assert.rejects(f.send(), /Couldn’t reach/);
  f.controls.fail = 'card_tables/cards/5.json';
  f.controls.httpCode = 401;
  await f.sync.checkBasecampLinks();
  const before = await f.connection.readLink(owner, f.task.id);
  assert.equal(before?.next_check, f.connection.pausedCheck);
  assert.match(before.problem ?? '', /Reconnect Basecamp/);

  f.controls.fail = '';
  f.controls.identity++;
  await assert.rejects(f.connect(), /switching identities/);
  assert.deepEqual(await f.connection.readLink(owner, f.task.id), before);
  f.controls.identity--;
  await f.connect();
  const after = await f.connection.readLink(owner, f.task.id);
  assert.equal(after?.next_check, 0);
  assert.equal(after.problem, null);
  assert.equal(after.step_plan, before.step_plan);
  assert.equal((await f.call('status')).link?.url, cardUrl);
  f.card.completed = true;
  await f.sync.checkBasecampLinks();
  assert.equal((await f.call('status')).link?.phase, 'finished');
  assert.equal(
    (await f.store.readWorkspace(owner)).workspace.tasks[0].status,
    'done',
  );
});

void test('retrying an old transfer without its original checklist never writes to Basecamp', async (t) => {
  const f = fixture(t);
  await f.connect();
  f.controls.fail = 'recordings/5/subtasks.json';
  await assert.rejects(f.send(), /Couldn’t reach/);
  f.controls.fail = '';
  f.db
    .prepare('UPDATE basecamp_links SET step_plan=NULL WHERE owner_id=?')
    .run(owner);
  f.attempts.length = 0;
  await assert.rejects(
    f.call('resume', { cardUrl }),
    /original checklist is unavailable/,
  );
  f.card.completed = true;
  const result = await f.call('resume', { cardUrl });
  assert.equal(result.link?.phase, 'finished');
  assert.ok(f.attempts.every((attempt) => attempt.method === 'GET'));
  await assertTransferCleared(f);
});

void test('retry restores a checked subtask after its create response is lost, even with a repeated title', async (t) => {
  const f = fixture(t);
  configureTriageWorkspace(f);
  f.controls.keysHonored = true;
  await f.connect();
  const saved = actions.applyAction(f.workspace, {
    action: 'update_task',
    id: f.task.id,
    task: {
      steps: [
        { title: 'Run tests', done: false },
        { title: 'Run tests', done: true },
      ],
    },
  }).workspace;
  f.save(saved);
  const expectedUpdatedAt = saved.tasks[0].updatedAt;
  // Drop both the initial response and the automatic replay response.
  let drops = 2;
  const stub = globalThis.fetch;
  globalThis.fetch = async (input, init) => {
    const r = await stub(input, init);
    if (
      drops > 0 &&
      f.card.steps.length === 2 &&
      requestUrl(input).endsWith('recordings/5/subtasks.json') &&
      init?.method === 'POST'
    ) {
      drops--;
      throw new Error('lost response');
    }
    return r;
  };
  await assert.rejects(f.send({ expectedUpdatedAt }), /Couldn’t reach/);
  assert.equal(drops, 0);
  f.card.steps[1].title = 'Run tests (renamed in Basecamp)';
  f.card.steps.push({ id: 97, title: 'Run tests', completed: false });
  f.card.subtasks_count++;
  const recovered = await f.call('resume', { cardUrl, expectedUpdatedAt });
  assert.equal(recovered.link?.phase, 'linked');
  assert.deepEqual(
    f.card.steps.map((s) => s.completed),
    [false, true, false],
  );
});

void test('subtask retries reuse the reviewed create key and the original payload', async (t) => {
  const f = fixture(t);
  f.controls.keysHonored = true;
  await f.connect();
  f.controls.fail = 'recordings/5/subtasks.json';
  await assert.rejects(f.send(), /Couldn’t reach/);
  f.controls.fail = '';
  await f.call('resume', { cardUrl });
  const posts = f.attempts.filter(
    (a) => a.method === 'POST' && a.path.endsWith('/subtasks.json'),
  );
  assert.equal(posts.length, 4);
  assert.ok(posts[0].key);
  assert.deepEqual(posts[0], posts[1]);
  assert.deepEqual(posts[1], posts[2]);
  assert.notEqual(posts[2].key, posts[3].key);
});

void test('repeated subtask titles retain their separate positions and completion states', async (t) => {
  const f = fixture(t);
  configureTriageWorkspace(f);
  await f.connect();
  const saved = actions.applyAction(f.workspace, {
    action: 'update_task',
    id: f.task.id,
    task: {
      steps: [
        { title: 'Run tests', done: true },
        { title: 'Apply change', done: false },
        { title: 'Run tests', done: false },
      ],
    },
  }).workspace;
  f.save(saved);
  const stamp = saved.tasks[0].updatedAt;
  const { preview } = await f.call('preview', { expectedUpdatedAt: stamp });
  assert.equal(new Set(preview.steps.map((s) => s.id)).size, 3);
  await f.call('send', {
    fingerprint: preview.fingerprint,
    expectedUpdatedAt: stamp,
  });
  assert.deepEqual(
    f.card.steps.map((s) => [s.title, s.completed]),
    saved.tasks[0].steps.map((s) => [s.title, s.done]),
  );
  f.card.steps[2].completed = true;
  await f.sync.checkBasecampLinks();
  const task = (await f.store.readWorkspace(owner)).workspace.tasks[0];
  assert.deepEqual(
    task.steps.map((s) => s.done),
    [true, false, true],
  );
});

void test('a second client retry cannot duplicate steps during a send lasting over two minutes', async (t) => {
  const f = fixture(t);
  configureTriageWorkspace(f);
  await f.connect();
  const edited = actions.applyAction(
    f.workspace,
    {
      action: 'update_task',
      id: f.task.id,
      task: {
        steps: Array.from({ length: 23 }, (_, n) => ({
          title: 'Step ' + (n + 1),
          done: false,
        })),
      },
    },
    Date.now() + 1000,
  ).workspace;
  f.save(edited);
  const expectedUpdatedAt = edited.tasks[0].updatedAt;
  const stamp = Date.now;
  const start = stamp();
  let clock = start;
  Date.now = () => clock;
  t.after(() => {
    Date.now = stamp;
  });
  const stub = globalThis.fetch;
  let isRetry = false;
  globalThis.fetch = async (input, init) => {
    if (
      !isRetry &&
      requestUrl(input).endsWith('/subtasks.json') &&
      init?.method === 'POST'
    ) {
      if (f.card.steps.length === 20) {
        // Elapse 124 seconds across 20 requests, each below the per-request timeout.
        assert.equal(clock - start, 124_000);
        isRetry = true;
        await assert.rejects(
          f.call('resume', { cardUrl, expectedUpdatedAt }),
          /Basecamp is still syncing/,
        );
      } else {
        clock += 6200;
      }
    }
    return stub(input, init);
  };
  const sent = await f.send({ expectedUpdatedAt });
  assert.equal(sent.link?.phase, 'linked');
  assert.equal(isRetry, true);
  assert.equal(f.card.steps.length, edited.tasks[0].steps.length);
});

void test('a replaced lease stops the old writer before it can record or send another step', async (t) => {
  const f = fixture(t);
  await f.connect();
  const stub = globalThis.fetch;
  globalThis.fetch = async (input, init) => {
    const response = await stub(input, init);
    if (requestUrl(input).endsWith('/subtasks.json') && init?.method === 'POST')
      f.db
        .prepare(
          "UPDATE basecamp_locks SET token='replacement' WHERE owner_id=?",
        )
        .run(owner);
    return response;
  };
  await assert.rejects(f.send(), /link changed/);
  assert.equal(f.card.steps.length, 1);
  assert.equal(f.card.steps[0].completed, false);
  assert.equal(
    (await f.connection.readLink(owner, f.task.id))?.step_ids,
    '{"ids":[],"replayUntil":0}',
  );
  assert.equal(
    f.db.prepare('SELECT token FROM basecamp_locks WHERE owner_id=?').get(owner)
      ?.token,
    'replacement',
  );
});

void test('a definite rejection of the first card request still allows a corrected send', async (t) => {
  const f = fixture(t);
  configureTriageWorkspace(f);
  await f.connect();
  f.controls.fail = 'card_tables/lists/2/cards.json';
  f.controls.httpCode = 422;
  await assert.rejects(f.send(), /declined/);
  assert.equal((await f.call('status')).link, null);
  f.controls.fail = '';
  assert.equal((await f.send()).link?.phase, 'linked');
});

void test('a rejected retry cannot erase the pending card after the original response was lost', async (t) => {
  const f = fixture(t);
  configureTriageWorkspace(f);
  await f.connect();
  f.controls.keysHonored = true;
  const transport = globalThis.fetch;
  const acceptedKeys = new Set<string>();
  let sends = 0;
  globalThis.fetch = async (input, init) => {
    if (init?.method !== 'POST' || !requestUrl(input).endsWith('/cards.json'))
      return transport(input, init);
    sends++;
    if (sends === 2)
      return new Response(null, {
        status: 429,
        headers: { 'Retry-After': '60' },
      });
    const result = await transport(input, init);
    if (result.status === 201)
      acceptedKeys.add(new Headers(init.headers).get('Idempotency-Key')!);
    if (sends === 1)
      throw new Error('first card persisted before the response was lost');
    return result;
  };
  await assert.rejects(f.send(), /Basecamp is busy/);
  assert.equal(sends, 2);
  const afterTimeout = (await f.call('status')).link;
  // A later Create must be blocked until the original outcome is known.
  const next = await f.send().catch((error: unknown) => error);
  assert.deepEqual(
    [
      afterTimeout?.phase ?? null,
      next instanceof validation.InputError,
      acceptedKeys.size,
    ],
    ['creating', true, 1],
  );
});

void test('retry leaves a teammate’s same-named open subtask alone after a rejected create', async (t) => {
  const f = fixture(t);
  configureTriageWorkspace(f);
  await f.connect();
  f.controls.fail = 'recordings/5/subtasks.json';
  f.controls.httpCode = 403;
  await assert.rejects(f.send(), /cannot perform/);
  assert.equal(f.card.steps.length, 0);
  f.controls.fail = '';
  const teammateStep = {
    id: 97,
    title: f.task.steps[0].title,
    completed: false,
  };
  f.card.steps.push(teammateStep);
  f.card.subtasks_count++;
  const recovered = await f.call('resume', { cardUrl });
  assert.equal(recovered.link?.phase, 'linked');
  assert.deepEqual(
    f.card.steps.map((s) => s.completed),
    [false, true, false],
  );
  assert.equal(
    teammateStep.completed,
    false,
    'A different person’s step should stay open',
  );
});

for (const reason of ['unsupported', 'expired', 'support withdrawn']) {
  void test(
    'uncertain subtask creates stop without safe Basecamp replay: ' + reason,
    async (t) => {
      const f = fixture(t);
      await f.connect();
      f.controls.keysHonored = reason !== 'unsupported';
      f.controls.fail = 'recordings/5/subtasks.json';
      await assert.rejects(f.send(), /Couldn’t reach/);
      f.controls.fail = '';
      f.controls.keysHonored = reason !== 'support withdrawn';
      if (reason === 'expired') {
        const now = Date.now;
        t.after(() => {
          Date.now = now;
        });
        const later = now() + 60 * 60_000;
        Date.now = () => later;
      }
      f.card.steps.push({
        id: 91,
        title: f.task.steps[0].title,
        completed: false,
      });
      f.card.subtasks_count++;
      f.attempts.length = 0;
      await assert.rejects(
        f.call('resume', { cardUrl }),
        /Finish the checklist in Basecamp/,
      );
      assert.ok(f.attempts.every((a) => a.method === 'GET'));
      assert.equal(f.card.steps[0].completed, false);
      f.card.completed = true;
      await f.sync.checkBasecampLinks();
      assert.equal((await f.call('status')).link?.phase, 'finished');
      await assertTransferCleared(f);
    },
  );
}

void test('locally completing a task clears its encrypted checklist even if the card has lost access', async (t) => {
  const f = fixture(t);
  configureTriageWorkspace(f);
  await f.connect();
  f.controls.fail = 'subtasks/30/completion.json';
  await assert.rejects(f.send());
  f.controls.fail = 'card_tables/cards/5.json';
  f.controls.httpCode = 403;
  await f.sync.checkBasecampLinks();
  const paused = await f.connection.readLink(owner, f.task.id);
  assert.equal(paused?.next_check, f.connection.pausedCheck);
  assert.ok(paused.step_plan);
  await f.store.mutate(owner, {
    action: 'complete_task',
    id: f.task.id,
    requestId: crypto.randomUUID(),
  });
  assert.equal(
    (await f.store.readWorkspace(owner)).workspace.tasks[0].status,
    'done',
  );
  const count = f.attempts.length;
  await f.sync.checkBasecampLinks();
  assert.equal(
    f.attempts.length,
    count,
    'No further requests to the denied card',
  );
  assert.equal((await f.call('status')).link?.phase, 'finished');
  await assertTransferCleared(f);
});

void test('a denied transfer stays paused while active and is cleared on local deletion', async (t) => {
  const f = fixture(t);
  await f.connect();
  f.controls.fail = 'subtasks/30/completion.json';
  await assert.rejects(f.send());
  f.controls.fail = 'card_tables/cards/5.json';
  f.controls.httpCode = 404;
  await f.sync.checkBasecampLinks();
  const before = await f.connection.readLink(owner, f.task.id);
  assert.equal(before?.next_check, f.connection.pausedCheck);
  assert.ok(before.step_plan);
  const count = f.attempts.length;
  await f.sync.checkBasecampLinks();
  assert.deepEqual(await f.connection.readLink(owner, f.task.id), before);
  await f.store.mutate(owner, {
    action: 'delete_task',
    id: f.task.id,
    requestId: crypto.randomUUID(),
  });
  await f.sync.checkBasecampLinks();
  await assertTransferCleared(f);
  assert.equal(f.attempts.length, count);
});

void test('project selection is required at preview and revalidated when creating a card', async (t) => {
  const f = fixture(t);
  await f.connect();
  await assert.rejects(
    f.call('preview', { projectId: undefined }),
    /project list/,
  );
  const { preview } = await f.call('preview');
  await assert.rejects(
    f.call('send', { projectId: undefined, fingerprint: preview.fingerprint }),
    /project list/,
  );
  f.board.bucket = { id: 22, name: 'Other project' };
  await assert.rejects(
    f.call('send', { fingerprint: preview.fingerprint }),
    /moved/,
  );
  assert.ok(f.attempts.every((request) => request.method === 'GET'));
});

void test('do not send to a different project when a table moves before preview', async (t) => {
  const f = fixture(t);
  configureTriageWorkspace(f);
  // Board discovery at sign-in is optional. This connection has no saved preference.
  f.controls.fail = 'projects.json';
  await f.connect();
  f.controls.fail = '';
  assert.equal((await f.call('status')).defaultBoard, undefined);
  const [choice] = (await f.call('boards')).boards;
  assert.equal(choice.name, 'Demo · iOS App');
  assert.equal(choice.projectId, '10');
  f.board.bucket = { id: 22, name: 'Other project' };
  f.card.bucket = f.board.bucket;
  // Require the selected project to match the project that now owns the table.
  await assert.rejects(
    f.send({
      boardId: choice.id,
      projectId: choice.projectId,
      includeSource: true,
    }),
    /project|destination|moved/i,
  );
  assert.ok(f.attempts.every((request) => request.method === 'GET'));
});
