// Created by Cory McCabe
import test from 'node:test';
import assert from 'node:assert/strict';
import { purchaseRequest } from '../lib/apple-purchases';

const sandbox = {
  FT_SUPABASE_URL: 'https://example.supabase.co',
  FT_SUPABASE_SECRET_KEY: 'sb_secret_test',
  FT_APP_STORE_ENVIRONMENT: 'Sandbox',
};
const production = {
  ...sandbox,
  FT_APP_STORE_ENVIRONMENT: 'Production',
  FT_MEMBERSHIP_ENABLED: 'true',
};
const offer = {
  action: 'offer',
  ownerId: 'forged',
  environment: 'Production',
  appAccountToken: crypto.randomUUID(),
};
const verify = {
  ...offer,
  action: 'verify',
  signedTransaction: 'a.b.c',
  plan: 'lifetime',
};

void test('no checkout by default and production requires membership rollout', async () => {
  for (const env of [
    {},
    { ...production, FT_MEMBERSHIP_ENABLED: 'false' },
    { ...sandbox, FT_APP_STORE_ENVIRONMENT: 'Xcode' },
  ]) {
    await assert.rejects(purchaseRequest(env, 'real', offer), { status: 503 });
  }
  await assert.rejects(
    purchaseRequest(sandbox, 'real', { action: 'begin', attemptId: 'invalid' }),
    { status: 400 },
  );
  await assert.rejects(purchaseRequest(sandbox, 'real', { action: 'grant' }), {
    status: 400,
  });
  await assert.rejects(
    purchaseRequest(sandbox, 'real', { action: 'verify', plan: 'lifetime' }),
    { status: 400 },
  );
});

void test('reservations always use the authenticated owner and server environment', async () => {
  for (const action of ['offer', 'reserve', 'begin', 'cancel']) {
    const attemptId = crypto.randomUUID();
    const reply = await purchaseRequest(
      sandbox,
      'real',
      { ...offer, action, attemptId },
      async (url, init) => {
        assert.ok(url instanceof URL && typeof init?.body === 'string');
        assert.equal(
          url.href,
          'https://example.supabase.co/rest/v1/rpc/followthrough_apple_checkout',
        );
        assert.equal(init?.redirect, 'manual');
        assert.deepEqual(JSON.parse(init.body), {
          p_owner_id: 'real',
          p_environment: 'Sandbox',
          p_action: action,
          p_attempt_id: action === 'offer' ? null : attemptId,
        });
        return Response.json({ status: 'reserved' });
      },
    );
    assert.equal(reply.environment, 'Sandbox');
  }
});

void test('send the signed transaction to the verifier without client claims or native credentials', async () => {
  const result = await purchaseRequest(
    production,
    'real',
    verify,
    async (url, init) => {
      assert.ok(url instanceof URL && typeof init?.body === 'string');
      assert.equal(
        url.href,
        'https://example.supabase.co/functions/v1/app-store/verify/production',
      );
      assert.equal(
        new Headers(init?.headers).get('apikey'),
        sandbox.FT_SUPABASE_SECRET_KEY,
      );
      assert.equal(new Headers(init?.headers).get('authorization'), null);
      assert.equal(init?.redirect, 'error');
      assert.deepEqual(JSON.parse(init.body), {
        ownerId: 'real',
        signedTransaction: 'a.b.c',
      });
      return Response.json({ status: 'duplicate' });
    },
  );
  assert.deepEqual(result, { status: 'duplicate', environment: 'Production' });
});

void test('mismatched, unknown and unconfirmed payments never report success', async () => {
  for (const status of ['review', 'account_mismatch']) {
    await assert.rejects(
      purchaseRequest(sandbox, 'real', verify, async () =>
        Response.json({ status }, { status: 409 }),
      ),
      { status: 409, code: status },
    );
  }
  for (const status of [401, 500, 503, 200]) {
    await assert.rejects(
      purchaseRequest(sandbox, 'real', verify, async () =>
        Response.json({ status: 'unrecognized' }, { status }),
      ),
      { status: 503 },
    );
  }
  await assert.rejects(
    purchaseRequest(sandbox, 'real', verify, async () =>
      Response.json({}, { status: 400 }),
    ),
    { status: 400 },
  );
  await assert.rejects(
    purchaseRequest(sandbox, 'real', verify, async () => {
      throw Error('network');
    }),
    { status: 503 },
  );
});

void test('a sandbox build cannot reserve production inventory during a rollout', async () => {
  for (const action of ['offer', 'reserve', 'begin', 'cancel', 'verify']) {
    let calls = 0;
    await assert.rejects(
      purchaseRequest(
        production,
        'member',
        {
          action,
          expectedEnvironment: 'Sandbox',
          attemptId: crypto.randomUUID(),
          signedTransaction: 'a.b.c',
        },
        async () => {
          calls++;
          return Response.json({ status: 'ready' });
        },
      ),
      { status: 503 },
    );
    assert.equal(calls, 0);
  }
});
