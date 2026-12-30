// Created by Cory McCabe
import test, { type TestContext } from 'node:test';
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { readFileSync, readdirSync } from 'node:fs';
import { DatabaseSync, type SQLInputValue } from 'node:sqlite';
import { compileFunction } from 'node:vm';
import ts from 'typescript';
import * as aliases from '../lib/email-addresses';
import * as capture from '../lib/email-capture';
import * as security from '../lib/calendar-security';
import * as validation from '../lib/validation';
import * as modes from '../lib/membership-mode';

function load<T>(file: string, dependencies: Record<string, unknown>) {
  const code = ts.transpileModule(
    readFileSync(new URL(file, import.meta.url), 'utf8'),
    {
      compilerOptions: {
        module: ts.ModuleKind.CommonJS,
        target: ts.ScriptTarget.ES2022,
      },
    },
  ).outputText;
  const exports = {} as T;
  compileFunction(code, ['require', 'exports'])((name: string) => {
    assert.ok(name in dependencies, 'Unexpected import ' + name);
    return dependencies[name];
  }, exports);
  return exports;
}

async function fixture(t: TestContext) {
  const db = new DatabaseSync(':memory:');
  t.after(() => db.close());
  const migrations = new URL('../drizzle/', import.meta.url);
  for (const file of readdirSync(migrations).filter((f) =>
    /0004_omniscient|0005_serious|_shared_inbox\.sql$|_email_forwarding\.sql$|_testflight_memberships\.sql$/.test(
      f,
    ),
  )) {
    db.exec(readFileSync(new URL(file, migrations), 'utf8'));
  }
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
          changes: Number(db.prepare(this.sql).run(...this.values).changes),
        },
      };
    }
    async first() {
      return db.prepare(this.sql).get(...this.values) ?? null;
    }
  }
  const env = {
    DB: {
      prepare: (sql: string) => new Query(sql),
      batch: (queries: Query[]) => Promise.all(queries.map((q) => q.run())),
    },
    CALENDAR_BACKGROUND_OWNER_ID: 'host',
    CALENDAR_ENCRYPTION_KEY: '2'.repeat(64),
    FT_MEMBERSHIP_ENABLED: 'true',
    FT_TESTFLIGHT_MEMBERSHIPS: 'false',
    FT_APP_STORE_ENVIRONMENT: 'Sandbox',
  };
  const key = 're_' + 'a'.repeat(28);
  const secret = 'whsec_' + btoa('placeholder-test-signing-key');
  const deps = {
    'cloudflare:workers': { env },
    './calendar-store': { calendarConfig: () => env },
    './calendar-security': security,
    './validation': validation,
    './email-addresses': aliases,
  };
  const connections = load<typeof import('../lib/email-connection')>(
    '../lib/email-connection.ts',
    deps,
  );
  await connections.configureEmailProvider('host', {
    apiKey: key,
    webhookSecret: secret,
  });
  db.prepare(
    "UPDATE email_connections SET allowed_senders = ? WHERE owner_id = 'host'",
  ).run(JSON.stringify(['owner@example.com']));
  const state = {
    plan: 'trial',
    code: '',
    mailCount: 0,
    downloads: 0,
    valid: true,
    sender: 'verified@example.com',
    to: [] as string[],
    saved: [] as string[],
    replies: [] as string[],
    replyAddresses: [] as string[],
    fromHeader: '',
    toHeader: '',
    auto: '',
    createdAt: undefined as string | null | undefined,
    emailId: '' as string,
    cc: [] as string[],
    bcc: [] as string[],
    receivedFor: [] as string[],
  };
  const policy = load<typeof import('../lib/membership-policy')>(
    '../lib/membership-policy.ts',
    {
      ...deps,
      './membership-mode': modes,
      './store': {
        readWorkspace: async () => ({
          workspace: { settings: { timeZone: 'America/Chicago' } },
        }),
      },
      './membership': {
        readMembership: async () => {
          if (state.plan === 'outage') throw new Error();
          return {
            status: state.plan,
            features: {
              emailForwarding: ['trial', 'paid', 'grace'].includes(state.plan),
            },
          };
        },
      },
    },
  );
  const { forwardingSettings: settings } = load<
    typeof import('../lib/email-forwarding')
  >('../lib/email-forwarding.ts', {
    ...deps,
    './email-connection': connections,
    './membership-policy': policy,
    './forwarding-senders': {
      verifiedSignInEmails: async (owner: string) =>
        owner === 'another'
          ? ['different@example.com']
          : owner === 'claim'
            ? ['owner@example.com']
            : ['Verified@example.com', 'hidden@privaterelay.appleid.com'],
    },
  });
  const original = globalThis.fetch;
  t.after(() => {
    globalThis.fetch = original;
  });
  globalThis.fetch = async (url, init) => {
    assert.equal(
      new Headers(init?.headers).get('Authorization'),
      'Bearer ' + key,
    );
    if (init?.method === 'POST') {
      assert.equal(
        typeof url === 'string' ? url : '',
        'https://api.resend.com/emails',
      );
      const body = JSON.parse(typeof init.body === 'string' ? init.body : '');
      state.code = body.text.match(/\d{6}/)[0];
      state.mailCount++;
      return Response.json({ id: 'sent' });
    }
    assert.match(
      typeof url === 'string' ? url : '',
      /^https:\/\/api\.resend\.com\/emails\/receiving\//,
    );
    state.downloads++;
    return Response.json({
      from: state.sender,
      headers: {
        from: state.fromHeader || state.sender,
        to: state.toHeader,
        'auto-submitted': state.auto,
      },
      created_at:
        state.createdAt === undefined
          ? new Date().toISOString()
          : (state.createdAt ?? undefined),
      cc: state.cc,
      bcc: state.bcc,
      received_for: state.receivedFor,
      to: state.to,
      text: 'Test task',
      subject: 'Test task',
      authentication: { dmarc: state.valid ? 'pass' : 'fail' },
    });
  };
  const { POST } = load<typeof import('../app/api/email/capture/route')>(
    '../app/api/email/capture/route.ts',
    {
      ...deps,
      '@/lib/email-connection': connections,
      '@/lib/membership-policy': policy,
      '@/lib/email-capture': capture,
      '@/lib/http': {
        fail: (e: { status: number }) =>
          Response.json({ error: true }, { status: e.status || 500 }),
      },
      '@/lib/shortcut-capture': { tokenHash: security.hash },
      '@/lib/save-capture': {
        saveNaturalLanguageCapture: (owner: string) => {
          state.saved.push(owner);
          return { tasks: [{ id: 'task' }], projects: [], duplicate: false };
        },
      },
      '@/lib/email-confirmation': {
        confirmEmailCapture: (value: { sender: string; address: string }) => {
          state.replyAddresses.push(value.address);
          state.replies.push(value.sender);
          return 'sent';
        },
      },
    },
  );
  async function deliver(
    to: string[],
    from = 'verified@example.com',
    valid = true,
  ) {
    const body = JSON.stringify({
      type: 'email.received',
      data: { email_id: state.emailId || crypto.randomUUID(), from, to },
    });
    const timestamp = String(Math.floor(Date.now() / 1000));
    const signature = createHmac('sha256', 'placeholder-test-signing-key')
      .update('evt.' + timestamp + '.' + body)
      .digest('base64');
    const response = await POST(
      new Request('https://example.test/api/email/capture', {
        method: 'POST',
        body,
        headers: {
          'svix-id': 'evt',
          'svix-timestamp': timestamp,
          'svix-signature': 'v1,' + (valid ? signature : 'bad'),
        },
      }),
    );
    return {
      status: response.status,
      ...((await response.json()) as { reason?: string; ok?: boolean }),
    };
  }
  const enable = (owner: string) =>
    settings(owner, { action: 'enable', sender: 'verified@example.com' });
  return { db, settings, state, env, enable, deliver, connections };
}

const address = 'tasks@followthrough.link';

void test('verified senders route the same inbox to separate workspaces with a consistent reply address', async (t) => {
  const { settings, enable, deliver, state, db } = await fixture(t);
  assert.equal((await settings('one')).address, address);
  assert.deepEqual((await settings('one')).verified, ['verified@example.com']);
  const first = await enable('one');
  state.plan = 'paid';
  const second = await settings('another', {
    action: 'enable',
    sender: 'Different@Example.com',
  });
  assert.equal(first.address, address);
  assert.equal(second.address, address);
  assert.deepEqual(second.allowedSenders, ['different@example.com']);
  assert.doesNotMatch(
    JSON.stringify(first),
    /whsec_|re_aaaa|credentials|apiKey/,
  );
  assert.equal(
    db.prepare('SELECT count(*) n FROM email_connections').get()?.n,
    1,
  );
  assert.equal(
    db.prepare('SELECT count(*) n FROM email_forwarding_senders').get()?.n,
    2,
  );
  state.to = [address];
  state.sender = 'different@example.com';
  await deliver([address], 'Other <DIFFERENT@example.com>');
  state.sender = 'verified@example.com';
  await deliver(['TASKS@FOLLOWTHROUGH.LINK']);
  assert.deepEqual(state.saved, ['another', 'one']);
  assert.deepEqual(state.replies, [
    'Other <DIFFERENT@example.com>',
    state.sender,
  ]);
  assert.deepEqual(state.replyAddresses, [address, address]);
  assert.equal(state.mailCount, 0);
});

void test('concurrent claims have one winner and a downgrade retains the reservation until explicit removal', async (t) => {
  const { settings, enable, deliver, state } = await fixture(t);
  const results = await Promise.allSettled([enable('one'), enable('two')]);
  assert.equal(results.filter((r) => r.status === 'fulfilled').length, 1);
  const [owner, other] =
    results[0].status === 'fulfilled' ? ['one', 'two'] : ['two', 'one'];
  await assert.rejects(enable(other), { status: 409 });
  assert.equal((await settings(other)).connected, false);
  state.to = [address];
  state.emailId = 'same-delivery';
  await deliver([address]);
  state.plan = 'free';
  assert.equal((await deliver([address])).reason, 'forwarding_paused');
  state.plan = 'paid';
  await assert.rejects(enable(other), { status: 409 });
  state.plan = 'free';
  const removal = { action: 'remove', sender: state.sender };
  await settings(other, removal);
  assert.equal((await settings(owner)).connected, true);
  const cleared = await settings(owner, removal);
  assert.equal(cleared.connected, false);
  assert.equal((await deliver([address])).reason, 'sender_not_allowed');
  state.plan = 'paid';
  await enable(other);
  state.createdAt = '2020-01-01T12:00:00.000Z';
  assert.equal((await deliver([address])).reason, 'sender_not_verified');
  state.emailId = 'new-delivery';
  state.createdAt = undefined;
  await deliver([address]);
  assert.deepEqual(state.saved, [owner, other]);
});

void test('a new claim requires a valid Resend receipt timestamp and accepts display names', async (t) => {
  const { state, enable, deliver } = await fixture(t);
  await enable('one');
  state.to = [address];
  state.fromHeader = 'Customer <verified@example.com>';
  for (const value of [null, 'invalid-date', '']) {
    state.createdAt = value;
    assert.equal(
      (await deliver([address], state.fromHeader)).reason,
      'sender_not_verified',
    );
  }
  assert.deepEqual(state.saved, []);
  state.createdAt = undefined;
  await deliver([address], state.fromHeader);
  assert.deepEqual(state.saved, ['one']);
});

void test('an existing collision cannot pick a workspace by order, while prior personal addresses remain scoped', async (t) => {
  const { settings, enable, deliver, state, db } = await fixture(t);
  const oldOne = 'add-oldone@followthrough.link';
  const oldTwo = 'add-oldtwo@followthrough.link';
  for (const [owner, old] of [
    ['one', oldOne],
    ['two', oldTwo],
  ]) {
    db.prepare('INSERT INTO email_connections VALUES (?, ?, ?, ?, ?)').run(
      owner,
      old,
      JSON.stringify([state.sender]),
      'managed:v1',
      'legacy',
    );
    assert.equal((await settings(owner)).address, address);
  }
  await assert.rejects(enable('third'), { status: 409 });
  state.to = [address];
  assert.equal((await deliver([address])).reason, 'sender_not_allowed');
  assert.equal((await deliver([address, oldOne])).reason, 'unknown_recipient');
  assert.equal((await deliver([oldTwo, oldOne])).reason, 'unknown_recipient');
  assert.equal(state.downloads, 0);
  state.to = [oldOne];
  await deliver([oldOne]);
  state.to = [oldTwo];
  await deliver([oldTwo]);
  await settings('one', { action: 'remove', sender: state.sender });
  state.to = [address];
  await deliver([address]);
  assert.deepEqual(state.saved, ['one', 'two', 'two']);
  assert.deepEqual(state.replyAddresses, [address, address, address]);
});

void test('invisible redirects, Bcc, auto-replies and ambiguous senders are ignored while visible Cc works', async (t) => {
  const { enable, deliver, state } = await fixture(t);
  await enable('one');
  state.to = ['other@example.org'];
  state.receivedFor = [address];
  state.bcc = [address];
  assert.equal((await deliver([address])).reason, 'sender_not_verified');
  state.cc = [address];
  state.toHeader = 'Recipient <other@example.org>';
  assert.equal((await deliver([address])).reason, 'sender_not_verified');
  state.toHeader = 'Tasks <tasks@followthrough.link>';
  state.auto = 'auto-generated';
  assert.equal((await deliver([address])).reason, 'automated_reply');
  state.auto = '';
  state.fromHeader = 'From <other@example.org>, Bob <verified@example.com>';
  assert.equal((await deliver([address])).reason, 'sender_not_verified');
  state.fromHeader = '"verified@example.com" <verified@example.com>';
  await deliver([address]);
  assert.deepEqual(state.saved, ['one']);
});

void test('a custom sender must prove ownership with an expiring single-use code, bound to the owner and mailbox', async (t) => {
  const { settings, state, db, enable } = await fixture(t);
  const sender = 'custom+tasks@example.org';
  const before = await enable('one');
  await assert.rejects(settings('one', { action: 'enable', sender }), {
    status: 403,
  });
  await assert.rejects(
    settings('one', {
      action: 'send-code',
      sender: 'a@a.net, other@example.org',
    }),
  );
  const request = { action: 'send-code', sender };
  await settings('one', request);
  assert.match(state.code, /^\d{6}$/);
  await assert.rejects(settings('two', request), { status: 429 });
  const verification = { action: 'verify', code: state.code, sender };
  await assert.rejects(settings('two', verification));
  await assert.rejects(
    settings('one', { ...verification, sender: 'other@example.org' }),
  );
  const after = await settings('one', verification);
  assert.equal(after.address, before.address);
  assert.deepEqual(after.allowedSenders, ['verified@example.com', sender]);
  state.plan = 'free';
  const removed = await settings('one', { action: 'remove', sender });
  assert.equal(removed.active, false);
  assert.deepEqual(removed.allowedSenders, before.allowedSenders);
  state.plan = 'paid';
  await assert.rejects(settings('one', verification));
  db.exec(
    'UPDATE email_sender_verifications SET issued_at = issued_at - 610000',
  );
  await settings('one', request);
  db.exec(
    'UPDATE email_sender_verifications SET issued_at = issued_at - 610000',
  );
  await assert.rejects(settings('one', { ...verification, code: state.code }));
  await settings('one', request);
  for (let i = 0; i < 5; i++)
    await assert.rejects(
      settings('one', {
        ...verification,
        code: state.code === '000000' ? '000001' : '000000',
      }),
    );
  await assert.rejects(settings('one', { ...verification, code: state.code }));
});

void test('only current trial, paid or grace access admits shared email, with no content download after expiry', async (t) => {
  const { enable, settings, deliver, state, env, db } = await fixture(t);
  const { address } = await enable('one');
  state.to = [address];
  for (const plan of ['trial', 'paid', 'grace']) {
    state.plan = plan;
    assert.equal((await deliver([address])).ok, true);
  }
  for (const plan of ['free', 'eligible']) {
    state.plan = plan;
    assert.equal((await deliver([address])).reason, 'forwarding_paused');
    await assert.rejects(enable('another'), { status: 403 });
    await assert.rejects(
      settings('one', { action: 'send-code', sender: 'extra@example.com' }),
      { status: 403 },
    );
    assert.equal((await settings('one')).address, address);
  }
  state.plan = 'outage';
  assert.equal((await deliver([address])).status, 503);
  state.plan = 'paid';
  env.FT_MEMBERSHIP_ENABLED = 'false';
  assert.equal((await deliver([address])).reason, 'forwarding_paused');
  env.FT_TESTFLIGHT_MEMBERSHIPS = 'true';
  assert.equal((await deliver([address])).reason, 'forwarding_paused');
  assert.equal(state.downloads, 3);
  assert.equal(state.mailCount, 0);
  db.prepare('INSERT INTO testflight_memberships VALUES (?,?,?)').run(
    'proof',
    'one',
    Date.now() + 60_000,
  );
  assert.equal((await deliver([address])).ok, true);
  assert.equal(state.downloads, 4);
  assert.deepEqual(state.saved, ['one', 'one', 'one', 'one']);
});

void test('blocked, spoofed and misdirected mail never creates tasks or sends a receipt', async (t) => {
  const { enable, deliver, state } = await fixture(t);
  const { address } = await enable('one');
  state.to = [address];
  assert.equal(
    (await deliver([address], 'known@example.org', false)).status,
    401,
  );
  assert.equal(
    (await deliver([address], 'unknown@example.org')).reason,
    'sender_not_allowed',
  );
  assert.equal(state.downloads, 0);
  state.valid = false;
  assert.equal((await deliver([address])).reason, 'sender_not_verified');
  state.valid = true;
  state.to = ['other@example.org'];
  assert.equal((await deliver([address])).reason, 'sender_not_verified');
  state.to = [address];
  state.sender = 'other@example.org';
  assert.equal((await deliver([address])).reason, 'sender_not_verified');
  assert.deepEqual(state.saved, []);
  assert.deepEqual(state.replies, []);
});

void test('the service mailbox retains prior senders, protects them from other owners and can be cleared without disabling forwarding', async (t) => {
  const { settings, enable, db, state, deliver } = await fixture(t);
  const host = await settings('host');
  assert.equal(host.service, true);
  assert.deepEqual(host.allowedSenders, ['owner@example.com']);
  await assert.rejects(
    settings('claim', { action: 'enable', sender: 'owner@example.com' }),
    { status: 409 },
  );
  state.sender = 'owner@example.com';
  for (const domain of ['site', 'link']) {
    state.to = ['tasks@followthrough.' + domain];
    await deliver(state.to, state.sender);
  }
  assert.deepEqual(state.saved, ['host', 'host']);
  assert.deepEqual(state.replyAddresses, [address, address]);
  const before = db
    .prepare("SELECT credentials FROM email_connections WHERE owner_id='host'")
    .get();
  await settings('host', { action: 'remove', sender: state.sender });
  assert.deepEqual((await settings('host')).allowedSenders, []);
  assert.deepEqual(
    db
      .prepare(
        "SELECT credentials FROM email_connections WHERE owner_id='host'",
      )
      .get(),
    before,
  );
  assert.equal(
    (await deliver([address], state.sender)).reason,
    'sender_not_allowed',
  );
  await enable('host');
  await settings('another', {
    action: 'enable',
    sender: 'different@example.com',
  });
  db.exec("DELETE FROM email_connections WHERE owner_id = 'host'");
  await assert.rejects(enable('one'), { status: 503 });
});
