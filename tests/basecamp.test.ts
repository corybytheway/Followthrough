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
    fail: '',
    httpCode: 500,
    unchanged: false,
    expires: 3600,
    redirect: false,
    keysHonored: false,
    failOnce: false,
    onRead: () => {},
  };
  const base = 'https://3.basecampapi.com/12/';
  const original = globalThis.fetch;
  t.after(() => {
    globalThis.fetch = original;
  });
  globalThis.fetch = async (raw, options = {}) => {
    const url =
      typeof raw === 'string' ? raw : 'url' in raw ? raw.url : raw.href;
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
        identity: { id: 900 },
        accounts: [
          { id: 12, product: 'bc3', name: 'Team', href: base.slice(0, -1) },
          { id: 25, product: 'hey', name: 'Mail' },
        ],
      });
    assert.ok(url.startsWith(base));
    const path = url.slice(base.length);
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
      return Response.json(board, {
        headers: controls.keysHonored
          ? { 'Idempotency-Key-Honored': '?1' }
          : {},
      });
    if (path === 'card_tables/cards/5.json' && method === 'GET') {
      controls.onRead();
      if (controls.unchanged && headers.get('If-None-Match') === '"open"')
        return new Response(null, { status: 304 });
      return Response.json(card, { headers: { ETag: '"open"' } });
    }
    if (
      path === 'card_tables/lists/3/cards.json' ||
      path === 'card_tables/lists/2/cards.json' ||
      (path === 'card_tables/cards/5.json' && method === 'PUT')
    ) {
      Object.assign(card, payload);
      return Response.json(card, { status: method === 'PUT' ? 200 : 201 });
    }
    if (path === 'recordings/5/subtasks.json' && method === 'GET')
      return Response.json(card.steps);
    if (path === 'recordings/5/subtasks.json' && method === 'POST') {
      const step = {
        id: card.steps.length + 30,
        title: payload.title,
        completed: false,
      };
      card.steps.push(step);
      card.subtasks_count++;
      return Response.json(step, { status: 201 });
    }
    if (path === 'subtasks/30/completion.json' && method === 'POST') {
      card.steps[0].completed = true;
      return new Response(null, { status: 204 });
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

void test('Done from a teammate completes exactly one linked task without calendars. Checks, renamed columns and manual reopening stay independent', async (t) => {
  const f = fixture(t);
  await f.connect();
  await f.send();
  f.card.steps.forEach((s) => (s.completed = true));
  f.card.parent.title = 'Done';
  await f.sync.checkBasecampLinks();
  assert.equal(
    (await f.store.readWorkspace(owner)).workspace.tasks[0].status,
    'ready',
  );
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
  assert.equal(state.revision, 2);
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
  f.task.blockers = ['unfinished'];
  f.save(f.workspace);
  await f.sync.checkBasecampLinks();
  assert.match((await f.call('status')).link?.problem ?? '', /blocking/);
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
