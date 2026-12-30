// Created by Cory McCabe
import test from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync, type SQLInputValue } from 'node:sqlite';
import { readdirSync, readFileSync } from 'node:fs';
import { purchaseRequest } from '../lib/apple-purchases';
import { readMembership, consumeFreeUse } from '../lib/membership';
import { membershipMode } from '../lib/membership-mode';

function setup() {
  const db = new DatabaseSync(':memory:');
  const folder = new URL('../drizzle/', import.meta.url);
  for (const migration of readdirSync(folder)
    .filter((file) => /^(0005_.*|\d+_testflight_memberships)\.sql$/.test(file))
    .sort())
    db.exec(readFileSync(new URL(migration, folder), 'utf8'));
  const DB = {
    prepare: (sql: string) => ({
      bind: (...values: SQLInputValue[]) => ({
        first: async () => db.prepare(sql).get(...values),
        run: async () => ({
          meta: { changes: db.prepare(sql).run(...values).changes },
        }),
      }),
    }),
  } as unknown as D1Database;
  return {
    db,
    config: {
      FT_TESTFLIGHT_MEMBERSHIPS: 'true',
      FT_MEMBERSHIP_ENABLED: 'false',
      FT_APP_STORE_ENVIRONMENT: 'Sandbox',
      DB,
      FT_SUPABASE_URL: 'https://example.supabase.co',
      FT_SUPABASE_SECRET_KEY: 'sb_secret_fake',
    },
  };
}
const proof = {
  action: 'testflight',
  expectedEnvironment: 'Sandbox',
  signedAppTransaction: 'a.b.c',
  ownerId: 'attacker',
  status: 'verified',
  plan: 'lifetime',
};
void test('TestFlight admission requires independent Apple verification, binds the authenticated owner and expires', async (t) => {
  const { db, config } = setup();
  t.after(() => db.close());
  const issuedAt = Date.now();
  let verifies = 0;
  const server = async (url: RequestInfo | URL, init?: RequestInit) => {
    assert.equal(
      String(url),
      'https://example.supabase.co/functions/v1/app-store/app/sandbox',
    );
    assert.equal(init?.redirect, 'error');
    assert.deepEqual(JSON.parse(String(init?.body)), {
      ownerId: 'a',
      signedAppTransaction: 'a.b.c',
    });
    verifies++;
    return Response.json({ status: 'verified', issuedAt });
  };
  const offer = { action: 'offer', expectedEnvironment: 'Sandbox' };
  await assert.rejects(purchaseRequest(config, 'a', offer, server), {
    status: 503,
  });
  assert.equal(await membershipMode(config, 'a'), undefined);
  for (const wrong of [
    { ...config, FT_TESTFLIGHT_MEMBERSHIPS: 'false' },
    { ...config, FT_MEMBERSHIP_ENABLED: 'true' },
    { ...config, FT_APP_STORE_ENVIRONMENT: 'Production' },
  ])
    await assert.rejects(purchaseRequest(wrong, 'a', proof, server), {
      status: 503,
    });
  assert.equal(verifies, 0);
  for (const result of [
    { status: 'rejected', issuedAt },
    { status: 'verified', issuedAt: 0 },
    { status: 'verified', issuedAt: issuedAt + 600000 },
  ])
    await assert.rejects(
      purchaseRequest(config, 'a', proof, async () => Response.json(result)),
    );
  assert.equal(await membershipMode(config, 'a'), undefined);
  for (let i = 0; i < 2; i++)
    assert.deepEqual(await purchaseRequest(config, 'a', proof, server), {
      status: 'verified',
      environment: 'Sandbox',
    });
  await assert.rejects(
    purchaseRequest(config, 'other', proof, async () =>
      Response.json({ status: 'verified', issuedAt }),
    ),
    { status: 409 },
  );
  assert.equal(await membershipMode(config, 'a'), 'Sandbox');
  assert.equal(await membershipMode(config, 'other'), undefined);
  const rows = db.prepare('SELECT * FROM testflight_memberships').all();
  assert.equal(rows.length, 1);
  assert.match(String(rows[0].proof_hash), /^[a-f0-9]{64}$/);
  assert.equal(JSON.stringify(rows).includes('a.b.c'), false);
  await purchaseRequest(config, 'a', offer, async (_, init) => {
    assert.equal(JSON.parse(String(init?.body)).p_environment, 'Sandbox');
    return Response.json({ status: 'available' });
  });
  await assert.rejects(
    purchaseRequest(
      config,
      'a',
      { ...offer, expectedEnvironment: 'Production' },
      server,
    ),
    { status: 503 },
  );
  assert.equal(
    await membershipMode(
      { ...config, FT_TESTFLIGHT_MEMBERSHIPS: 'false' },
      'a',
    ),
    undefined,
  );
  assert.equal(
    await membershipMode(
      {
        ...config,
        FT_APP_STORE_ENVIRONMENT: 'Production',
        FT_MEMBERSHIP_ENABLED: 'true',
      },
      'a',
    ),
    'Production',
  );
  db.exec('UPDATE testflight_memberships SET expires_at=0');
  assert.equal(await membershipMode(config, 'a'), undefined);
});
void test('TestFlight reads and meters only the private sandbox projection', async (t) => {
  const { db, config } = setup();
  t.after(() => db.close());
  const rpc = async (url: RequestInfo | URL, init?: RequestInit) => {
    assert.equal(
      String(url),
      'https://example.supabase.co/rest/v1/rpc/followthrough_testflight_membership',
    );
    const payload = JSON.parse(String(init?.body));
    assert.equal(payload.p_owner_id, 'owner');
    if (payload.p_feature) {
      assert.match(payload.p_use_key, /^[a-f0-9]{64}$/);
      return Response.json(true);
    }
    return Response.json({
      status: 'free',
      plan: null,
      trialStartedAt: null,
      trialEndsAt: null,
      paidThrough: null,
      aiCapturesUsed: 6,
      aiCapturesPerWeek: 7,
      handoffsUsed: 0,
    });
  };
  const membership = await readMembership(
    config,
    'owner',
    'UTC',
    undefined,
    rpc,
    'Sandbox',
  );
  assert.equal(membership?.sandbox, true);
  assert.equal(membership?.freeUsage?.aiCapturesThisWeek.limit, 7);
  for (const feature of ['ai_capture', 'handoff'] as const)
    assert.equal(
      await consumeFreeUse(
        config,
        'owner',
        'UTC',
        feature,
        'id',
        rpc,
        'Sandbox',
      ),
      true,
    );
});
