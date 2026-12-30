// Created by Cory McCabe
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync, type SQLInputValue } from 'node:sqlite';
import test from 'node:test';
import { purchaseRequest } from '../lib/apple-purchases';
import { membershipMode } from '../lib/membership-mode';
import { authenticateStore, nativeStoreRoute, type StoreSession } from '../lib/native-store';

function fixture() {
  const db = new DatabaseSync(':memory:');
  const dir = new URL('../drizzle/', import.meta.url);
  const journal = JSON.parse(readFileSync(new URL('meta/_journal.json', dir), 'utf8'));
  for (const { tag } of journal.entries)
    db.exec(readFileSync(new URL(tag + '.sql', dir), 'utf8'));
  const DB = {
    prepare: (sql: string) => ({
      bind: (...params: SQLInputValue[]) => ({
        run: async () => ({ meta: db.prepare(sql).run(...params) }),
        first: async () => db.prepare(sql).get(...params),
      }),
    }),
  } as unknown as D1Database;
  const env = {
    DB, FT_APP_STORE_ENVIRONMENT: 'Dual', FT_MEMBERSHIP_ENABLED: 'true',
    FT_TESTFLIGHT_MEMBERSHIPS: 'true', FT_SUPABASE_URL: 'https://example.supabase.co',
    FT_SUPABASE_SECRET_KEY: 'sb_secret_test',
  };
  for (const session of ['iphone', 'mac']) {
    db.prepare('INSERT INTO native_sessions (id, owner_id, device_name, access_hash, refresh_hash, access_expires, refresh_expires, created_at) VALUES (?,?,?,?,?,?,?,?)')
      .run(session, 'member', session, session, session, Date.now()+900000, Date.now()+80000000, Date.now());
  }
  const run = async (id: string, store: string, fn: () => Promise<void>, api = 'purchases') => {
    const request = new Request('https://example.com/api/native/' + api,
      { headers: { 'X-Followthrough-Store': store } });
    await nativeStoreRoute(async (req) => {
      const session = db.prepare('SELECT * FROM native_sessions WHERE id = ?').get(id);
      authenticateStore(env, req, session as unknown as StoreSession);
      await fn();
      return new Response();
    })(request);
  };
  const enroll = (id: string, store: 'Sandbox' | 'Production') => run(id, store, async () => {
    const action = store === 'Sandbox' ? 'testflight' : 'installation';
    const reply = await purchaseRequest(env, 'member', {
      action, expectedEnvironment: store, signedAppTransaction: 'a.b.c',
    }, async (url) => {
      assert.equal(String(url), 'https://example.supabase.co/functions/v1/app-store/app/' + store.toLowerCase());
      return Response.json({ status: 'verified', issuedAt: Date.now() });
    });
    assert.equal(reply.environment, store);
  });
  return { db, DB, env, enroll, run };
}

void test('two signed installations for one account use separate offers, slots, receipts and meters', async (t) => {
  const { db, env, enroll, run } = fixture();
  t.after(() => db.close());
  for (const [phone, mac] of [['Sandbox', 'Production'], ['Production', 'Sandbox']] as const) {
    await enroll('iphone', phone);
    await enroll('mac', mac);
    await Promise.all([['iphone', phone], ['mac', mac]].map(async ([id, store]) => {
      const wrong = store === 'Production' ? 'Sandbox' : 'Production';
      await assert.rejects(run(id, wrong, async () => assert.fail(), 'workspace'), { status: 503 });
      await run(id, store, async () => {
        await new Promise<void>((done) => setImmediate(done));
        assert.equal(await membershipMode(env, 'member'), store);
      }, 'workspace');
      await run(id, store, async () => {
        for (const action of ['offer', 'reserve', 'begin', 'cancel']) {
          const input = { action, expectedEnvironment: store, attemptId: crypto.randomUUID() };
          await assert.rejects(purchaseRequest(env, 'member', { ...input, expectedEnvironment: wrong },
            async () => assert.fail()), { status: 503 });
          const result = await purchaseRequest(env, 'member', input, async (url, init) => {
            assert.match(String(url), /followthrough_apple_checkout$/);
            const data = JSON.parse(String(init?.body));
            assert.equal(data.p_environment, store);
            assert.equal(data.p_owner_id, 'member');
            return Response.json({ status: 'ready' });
          });
          assert.equal(result.environment, store);
        }
        await purchaseRequest(env, 'member', {
          action: 'restoreLifetime', expectedEnvironment: store, signedTransaction: 'x.y.z', signedAppTransaction: 'a.b.c',
        }, async (url, init) => {
          assert.ok(String(url).endsWith('/verify/' + store.toLowerCase()));
          const proof = JSON.parse(String(init?.body));
          assert.deepEqual(proof, { ownerId: 'member', signedTransaction: 'x.y.z', signedAppTransaction: 'a.b.c', restoreLifetime: true });
          return Response.json({ status: 'recorded' });
        });
        await assert.rejects(purchaseRequest(env, 'member', {
          action: 'restoreLifetime', expectedEnvironment: store, signedTransaction: 'x.y.z',
        }, async () => assert.fail('missing app proof')), /signed Apple app transaction/);
        await purchaseRequest(env, 'member', {
          action: 'verify', expectedEnvironment: store, signedTransaction: 'x.y.z',
        }, async (url) => {
          assert.ok(String(url).endsWith('/verify/' + store.toLowerCase()));
          return Response.json({ status: 'recorded' });
        });
      });
    }));
    assert.equal(await membershipMode(env, 'member'), 'Production');
  }
  db.exec('UPDATE native_sessions SET store_expires=0');
  await assert.rejects(run('iphone','Production',async () => assert.fail(),'workspace'), { status: 503, code: 'store_required' });
});

void test('public switch blocks production even with a session, while verified beta still works', async t => {
  const { db, env, run, enroll } = fixture();
  t.after(() => db.close());
  await enroll('mac', 'Production');
  env.FT_MEMBERSHIP_ENABLED = 'false';
  assert.equal(await membershipMode(env, 'outsider'), undefined);
  await run('mac', 'Production', async () => {
    for (const action of ['installation','verify','restoreLifetime','reserve','begin','cancel','offer'])
      await assert.rejects(purchaseRequest(env,'member',{action,expectedEnvironment:'Production'},
        async () => assert.fail('production request escaped the switch')), {status:503});
  });
  await assert.rejects(run('iphone','Sandbox',async () => assert.fail(),'capture'), {status:503});
  await enroll('iphone','Sandbox');
  await run('iphone','Sandbox',async () => {
    assert.equal(await membershipMode(env,'member'),'Sandbox');
  },'capture');
  env.FT_TESTFLIGHT_MEMBERSHIPS = 'false';
  await assert.rejects(run('iphone','Sandbox',async () => assert.fail(),'capture'), {status:503});
});
