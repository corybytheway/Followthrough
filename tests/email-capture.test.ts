// Created by Cory McCabe
import test from 'node:test';
import assert from 'node:assert/strict';
import {
  addressFromHeader,
  authenticateEmailCapture,
  emailTaskSource,
  emailProjectContext,
  retrieveResendEmail,
  resendEmailEvent,
  verifyResendWebhook,
} from '../lib/email-capture';
import { hash } from '../lib/calendar-security';

function base64(bytes: ArrayBuffer) {
  return btoa(String.fromCharCode(...new Uint8Array(bytes)));
}

void test('email capture keeps the subject, sender, and plain-text body', () => {
  assert.equal(
    emailTaskSource({
      from: 'Cory <cory@example.com>',
      subject: 'Website updates',
      text: 'Ask Nicole for the new photos.\nThen publish Monday.',
    }),
    'Email subject: Website updates\nFrom: Cory <cory@example.com>\n\nAsk Nicole for the new photos.\nThen publish Monday.',
  );
});

void test('email capture falls back to readable text from HTML', () => {
  assert.equal(
    emailTaskSource({
      from: 'cory@example.com',
      subject: 'Two tasks',
      html: '<p>Send the invoice &amp; update Orbit.</p><p>Call Malin.</p>',
    }),
    'Email subject: Two tasks\nFrom: cory@example.com\n\nSend the invoice & update Orbit.\n\nCall Malin.',
  );
});

void test('retrieved recipients support matching while routing sees only the preserved capture content', async (t) => {
  t.mock.method(globalThis, 'fetch', async () =>
    Response.json({
      from: 'Cory <cory@metanote.pro>',
      subject: 'Meta Note build',
      text:
        'Fix the Meta Note upload.\n' + 'x'.repeat(9000) + '\nHidden project',
      to: ['tasks@followthrough.site', 123],
      cc: ['other@metanote.pro', null],
      headers: { 'Message-ID': '<message@example.com>' },
    }),
  );
  const email = await retrieveResendEmail('email-1', 'test-key');
  assert.deepEqual(email.to, ['tasks@followthrough.site']);
  assert.deepEqual(email.cc, ['other@metanote.pro']);
  const context = emailProjectContext(email, 'tasks@followthrough.site');
  assert.deepEqual(context.recipients, [
    'tasks@followthrough.site',
    'other@metanote.pro',
  ]);
  assert.ok(context.body.startsWith('Fix the Meta Note upload.'));
  assert.ok(emailTaskSource(email).endsWith(context.body));
  assert.doesNotMatch(context.body, /Hidden project/);
});

void test('Resend events expose only the fields used for capture', () => {
  assert.deepEqual(
    resendEmailEvent({
      type: 'email.received',
      data: {
        email_id: 'email_123',
        from: 'Cory <cory@example.com>',
        to: ['Tasks@abc.resend.app'],
        subject: 'Create this task',
      },
    }),
    {
      emailId: 'email_123',
      from: 'Cory <cory@example.com>',
      to: ['tasks@abc.resend.app'],
      subject: 'Create this task',
    },
  );
  assert.equal(resendEmailEvent({ type: 'email.delivered', data: {} }), null);
  assert.equal(
    addressFromHeader('Cory <CORY@example.com>'),
    'cory@example.com',
  );
});

void test('Resend webhook signatures are checked with replay protection', async () => {
  const secretBytes = new TextEncoder().encode('test signing secret');
  const secret = `whsec_${base64(secretBytes.buffer)}`;
  const payload = JSON.stringify({ type: 'email.received' });
  const timestamp = '1789992000';
  const id = 'msg_test';
  const key = await crypto.subtle.importKey(
    'raw',
    secretBytes,
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const signature = base64(
    await crypto.subtle.sign(
      'HMAC',
      key,
      new TextEncoder().encode(`${id}.${timestamp}.${payload}`),
    ),
  );
  const headers = new Headers({
    'svix-id': id,
    'svix-timestamp': timestamp,
    'svix-signature': `v1,${signature}`,
  });

  await assert.doesNotReject(
    verifyResendWebhook(payload, headers, secret, Number(timestamp) * 1000),
  );
  await assert.rejects(
    verifyResendWebhook(
      payload,
      headers,
      secret,
      Number(timestamp) * 1000 + 300_001,
    ),
  );
  await assert.rejects(
    verifyResendWebhook(
      `${payload} `,
      headers,
      secret,
      Number(timestamp) * 1000,
    ),
  );
});

void test('private-site email relay is owner-bound and requires the scheduler credential', async () => {
  const key = 'a'.repeat(64);
  const config = {
    CALENDAR_BACKGROUND_OWNER_ID: 'owner-a',
    CALENDAR_BACKGROUND_TOKEN_HASH: await hash(key),
  };
  const request = (token = key) =>
    new Request('https://example.test/api/email/capture', {
      method: 'POST',
      headers: {
        'x-followthrough-email-relay': '1',
        'x-followthrough-scheduler-key': token,
      },
    });
  const connection = { ownerId: 'owner-a', webhookSecret: 'not-used' };

  await assert.doesNotReject(
    authenticateEmailCapture(request(), '{}', connection, config),
  );
  await assert.rejects(
    authenticateEmailCapture(request('b'.repeat(64)), '{}', connection, config),
    { status: 401 },
  );
  await assert.rejects(
    authenticateEmailCapture(
      request(),
      '{}',
      { ...connection, ownerId: 'owner-b' },
      config,
    ),
    { status: 401 },
  );
});
