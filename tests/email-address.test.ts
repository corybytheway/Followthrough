// Created by Cory McCabe
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { DatabaseSync, type SQLInputValue } from 'node:sqlite';
import { compileFunction } from 'node:vm';
import ts from 'typescript';
import * as addressAliases from '../lib/email-addresses';
import * as validation from '../lib/validation';
import type * as EmailConnection from '../lib/email-connection';

function load<T>(file: string, dependencies: Record<string, unknown>): T {
  const output = ts.transpileModule(
    readFileSync(new URL(file, import.meta.url), 'utf8'),
    {
      compilerOptions: {
        module: ts.ModuleKind.CommonJS,
        target: ts.ScriptTarget.ES2022,
      },
    },
  ).outputText;
  const exports: Record<string, unknown> = {};
  compileFunction(output, ['require', 'exports'])((name: string) => {
    if (!(name in dependencies)) throw new Error(`Unexpected import: ${name}`);
    return dependencies[name];
  }, exports);
  return exports as T;
}

function fixture() {
  const database = new DatabaseSync(':memory:');
  const migrations = new URL('../drizzle/', import.meta.url);
  const schema = readdirSync(migrations).find((file) =>
    file.endsWith('_shared_inbox.sql'),
  );
  assert.ok(schema);
  database.exec(readFileSync(new URL(schema, migrations), 'utf8'));
  database.exec(
    readFileSync(
      new URL('../drizzle/0004_omniscient_thunderbird.sql', import.meta.url),
      'utf8',
    ),
  );
  database
    .prepare('INSERT INTO email_connections VALUES (?,?,?,?,?)')
    .run(
      'owner',
      'tasks@old.example',
      '["sender@example.com"]',
      'encrypted-original-credentials',
      '2026-01-01',
    );
  database
    .prepare('INSERT INTO email_connections VALUES (?,?,?,?,?)')
    .run(
      'other-owner',
      'other@example.com',
      '["other-sender@example.com"]',
      'other-encrypted-credentials',
      '2026-01-01',
    );
  class Query {
    constructor(
      readonly sql: string,
      readonly values: SQLInputValue[] = [],
    ) {}
    bind(...values: SQLInputValue[]) {
      return new Query(this.sql, values);
    }
    async run() {
      return {
        meta: {
          changes: Number(
            database.prepare(this.sql).run(...this.values).changes,
          ),
        },
      };
    }
    async first() {
      return database.prepare(this.sql).get(...this.values) ?? null;
    }
  }
  const calendar = {
    calendarConfig: () => ({ CALENDAR_BACKGROUND_OWNER_ID: 'owner' }),
  };
  const connection = load<typeof EmailConnection>(
    '../lib/email-connection.ts',
    {
      'cloudflare:workers': {
        env: { DB: { prepare: (sql: string) => new Query(sql) } },
      },
      './calendar-store': calendar,
      './calendar-security': {
        seal: async () => 'rotated',
        unseal: async (value: string) => ({
          apiKey: value,
          webhookSecret: 'original-webhook-secret',
        }),
      },
      './email-addresses': addressAliases,
      './validation': validation,
    },
  );
  let signedInOwner = 'owner';
  const route = load<{ POST(request: Request): Promise<Response> }>(
    '../app/api/email/connection/route.ts',
    {
      '@/lib/email-connection': connection,
      '@/lib/calendar-store': calendar,
      '@/lib/validation': validation,
      '@/lib/http': {
        requireOwner: async () => signedInOwner,
        jsonBody: (request: Request) => request.json(),
        fail: (error: Error & { status?: number }) =>
          Response.json(
            { error: error.message },
            { status: error.status || 500 },
          ),
      },
    },
  );
  return {
    database,
    connection,
    signInAs: (owner: string) => {
      signedInOwner = owner;
    },
    update: (body: Record<string, unknown>) =>
      route.POST(
        new Request('https://app.example/api/email/connection', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(body),
        }),
      ),
  };
}

void test('the legacy owner route cannot redirect the shared inbox, add unverified senders or disconnect everyone', async () => {
  const f = fixture();
  try {
    const before = f.database.prepare('SELECT * FROM email_connections').all();
    for (const action of [
      'update-address',
      'update-senders',
      'disconnect',
      'connect',
      'configure-provider',
    ]) {
      const response = await f.update({
        action,
        address: 'tasks@new.example',
        allowedSenders: ['other@example.com'],
      });
      assert.equal(response.status, 403);
    }
    assert.deepEqual(
      f.database.prepare('SELECT * FROM email_connections').all(),
      before,
    );
  } finally {
    f.database.close();
  }
});

void test('only the operator can rotate service credentials, preserving all sender associations', async () => {
  const f = fixture();
  try {
    const other = f.database
      .prepare("SELECT * FROM email_connections WHERE owner_id='other-owner'")
      .get();
    const credentials = {
      action: 'configure-provider',
      apiKey: 're_' + 'a'.repeat(32),
      webhookSecret: 'whsec_' + 'b'.repeat(30),
    };
    f.signInAs('other-owner');
    assert.equal((await f.update(credentials)).status, 403);
    f.signInAs('owner');
    assert.equal(
      (await f.update({ ...credentials, apiKey: 'wrong' })).status,
      400,
    );
    assert.equal(
      (await f.update({ ...credentials, webhookSecret: 'wrong' })).status,
      400,
    );
    const response = await f.update(credentials);
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), {
      connected: true,
      address: 'tasks@followthrough.link',
      allowedSenders: ['sender@example.com'],
    });
    const row = f.database
      .prepare("SELECT * FROM email_connections WHERE owner_id='owner'")
      .get();
    assert.equal(row?.credentials, 'rotated');
    assert.equal(row?.inbound_address, 'tasks@old.example');
    assert.deepEqual(
      f.database
        .prepare("SELECT * FROM email_connections WHERE owner_id='other-owner'")
        .get(),
      other,
    );
  } finally {
    f.database.close();
  }
});

void test('bootstrapping the service grants no sender access by default', async () => {
  const f = fixture();
  try {
    f.database
      .prepare("DELETE FROM email_connections WHERE owner_id='owner'")
      .run();
    const response = await f.update({
      action: 'configure-provider',
      apiKey: 're_' + 'a'.repeat(32),
      webhookSecret: 'whsec_' + 'b'.repeat(30),
    });
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), {
      connected: false,
      address: 'tasks@followthrough.link',
      allowedSenders: [],
    });
    const inbox = await f.connection.findEmailConnection([
      'tasks@followthrough.link',
    ]);
    assert.ok(inbox && 'resolveSender' in inbox);
    assert.equal(await inbox.resolveSender('sender@example.com'), null);
  } finally {
    f.database.close();
  }
});

void test('both task domains resolve a verified sender, never falling back to the credential owner', async () => {
  const f = fixture();
  try {
    for (const primary of [
      'tasks@followthrough.site',
      'tasks@followthrough.link',
    ]) {
      f.database
        .prepare(
          'UPDATE email_connections SET inbound_address = ? WHERE owner_id = ?',
        )
        .run(primary, 'owner');
      for (const address of [
        'tasks@followthrough.site',
        'Tasks@Followthrough.Link',
      ]) {
        const inbox = await f.connection.findEmailConnection([address]);
        assert.ok(inbox && 'resolveSender' in inbox);
        assert.equal(inbox.ownerId, undefined);
        assert.equal(await inbox.resolveSender('unknown@example.com'), null);
        const found = await inbox.resolveSender('sender@example.com');
        assert.equal(found?.ownerId, 'owner');
        assert.equal(found?.address, 'tasks@followthrough.link');
        assert.equal(found?.apiKey, 'encrypted-original-credentials');
        assert.deepEqual(found?.allowedSenders, ['sender@example.com']);
      }
    }
    for (const address of [
      'tasks@followthrough.link.evil.example',
      'other@followthrough.link',
      'tasks@unrelated.site',
    ]) {
      assert.equal(await f.connection.findEmailConnection([address]), null);
    }
    assert.equal(
      (await f.connection.findEmailConnection(['other@example.com']))?.ownerId,
      'other-owner',
    );
  } finally {
    f.database.close();
  }
});
