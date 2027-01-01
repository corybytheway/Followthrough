// Created by Cory McCabe
import * as nativeStore from '../lib/native-store';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { compileFunction } from 'node:vm';
import ts from 'typescript';
import * as validation from '../lib/validation';

const route = ts.transpileModule(
  readFileSync(
    new URL('../app/api/native/workspace/route.ts', import.meta.url),
    'utf8',
  ),
  {
    compilerOptions: {
      module: ts.ModuleKind.CommonJS,
      target: ts.ScriptTarget.ES2022,
    },
  },
).outputText;

function fixture() {
  // Deliberately omit the document column. Waiting must never read task contents.
  const db = new DatabaseSync(':memory:');
  db.exec(
    "CREATE TABLE workspaces (owner_id TEXT PRIMARY KEY, revision INTEGER); INSERT INTO workspaces VALUES ('mine', 5), ('other', 9)",
  );
  let reads = 0,
    writes = 0,
    sleeps = 0;
  const controller = new AbortController();
  const dependencies: Record<string, unknown> = {
    'cloudflare:workers': {
      env: {
        DB: {
          prepare: (sql: string) => ({
            bind: (owner: string) => ({
              first: async () => {
                reads++;
                return db.prepare(sql).get(owner);
              },
            }),
          }),
        },
      },
    },
    '@/lib/native-store': nativeStore,
    '@/lib/http': {
      requireOwner: async (request: Request) => {
        if (!request.headers.has('Authorization'))
          throw Object.assign(new validation.InputError('Sign in'), {
            status: 401,
          });
        return 'mine';
      },
      jsonBody: (request: Request) => request.json(),
      fail: (error: Error) => {
        if (error instanceof validation.InputError)
          return new Response(null, { status: error.status });
        throw error;
      },
    },
    '@/lib/store': {
      snapshot: async (owner: string) => ({ owner, revision: 5 }),
      mutate: async (owner: string, body: unknown) => {
        writes++;
        return { state: { revision: 6 }, result: { owner, body } };
      },
    },
    '@/lib/validation': validation,
  };
  const api = {} as typeof import('../app/api/native/workspace/route');
  let onTick = () => {};
  const sleep = (resolve: () => void) => {
    sleeps++;
    onTick();
    resolve();
  };
  compileFunction(route, ['require', 'exports', 'setTimeout'])(
    (name: string) => dependencies[name],
    api,
    sleep,
  );
  const send = (body?: unknown, authorized = true) => {
    const request = new Request('https://example.test/api/native/workspace', {
      method: body ? 'POST' : 'GET',
      headers: authorized ? { Authorization: 'Bearer fixture' } : {},
      body: JSON.stringify(body),
      signal: controller.signal,
    });
    return body ? api.POST(request) : api.GET(request);
  };
  return {
    db,
    controller,
    send,
    tick: (callback: () => void) => {
      onTick = callback;
    },
    counts: () => [reads, writes, sleeps],
    wait: (revision: unknown) =>
      send({ action: 'wait_for_change', revision, owner: 'other' }),
  };
}

test('native change waits are scoped to the device owner and only return a revision', async () => {
  const f = fixture();
  assert.deepEqual(await (await f.wait(4)).json(), { revision: 5 });
  assert.deepEqual(f.counts(), [1, 0, 0]);
  f.tick(() =>
    f.db.exec("UPDATE workspaces SET revision = 6 WHERE owner_id = 'mine'"),
  );
  const response = await f.wait(5);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.deepEqual(await response.json(), { revision: 6 });
  assert.deepEqual(f.counts(), [3, 0, 1]);
});

test('idle or cancelled waits stop reading and a new workspace begins at revision zero', async () => {
  const f = fixture();
  f.db.exec("DELETE FROM workspaces WHERE owner_id = 'mine'");
  assert.deepEqual(await (await f.wait(0)).json(), { revision: 0 });
  assert.deepEqual(f.counts(), [16, 0, 15]);
  f.tick(() => f.controller.abort());
  assert.deepEqual(await (await f.wait(0)).json(), { revision: 0 });
  assert.deepEqual(f.counts(), [17, 0, 16]);
});

test('native change waits validate authentication and revision before reading', async () => {
  const f = fixture();
  assert.equal(
    (await f.send({ action: 'wait_for_change', revision: 5 }, false)).status,
    401,
  );
  for (const revision of [undefined, -1, 1.5, '5', 2 ** 53])
    assert.equal((await f.wait(revision)).status, 400);
  assert.deepEqual(f.counts(), [0, 0, 0]);
});

test('native snapshots advertise waits and ordinary mutations retain the existing contract', async () => {
  const f = fixture();
  assert.deepEqual(await (await f.send()).json(), {
    owner: 'mine',
    revision: 5,
    supportsChangeWait: true,
  });
  const body = { action: 'update_task', id: 'fixture', requestId: 'first' };
  assert.deepEqual(await (await f.send(body)).json(), {
    state: { revision: 6, supportsChangeWait: true },
    result: { owner: 'mine', body },
  });
  assert.deepEqual(f.counts(), [0, 1, 0]);
});
