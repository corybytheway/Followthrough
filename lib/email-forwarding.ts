// Created by Cory McCabe
import { env } from 'cloudflare:workers';
import { calendarConfig } from './calendar-store';
import { hmac } from './calendar-security';
import {
  emailCaptureStatus,
  forwardingProvider,
  managedEmail,
} from './email-connection';
import { allowForwarding } from './membership-policy';
import { verifiedSignInEmails } from './forwarding-senders';
import { InputError, text } from './validation';

const minute = 60_000;
const day = 24 * 60 * minute;
const maxSenders = 5;
const failure = (message: string, status = 400) =>
  Object.assign(new InputError(message), { status });

function mailbox(value: unknown) {
  const sender = text(value, 'Sender', 254, true).toLowerCase();
  if (
    !/^[a-z0-9!#$%&'*+/=?^_{}|~-]+(?:\.[a-z0-9!#$%&'*+/=?^_{}|~-]+)*@(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(
      sender,
    ) ||
    sender.split('@')[0].length > 64 ||
    /@(followthrough\.(link|site)|privaterelay\.appleid\.com)$/.test(sender)
  )
    throw failure('Enter the email address you send from.');
  return sender;
}

async function choices(owner: string) {
  const values = await verifiedSignInEmails(owner);
  const senders = new Set<string>();
  for (const email of values) {
    try {
      senders.add(mailbox(email));
    } catch {
      /* Hidden Apple addresses cannot send mail. */
    }
  }
  return [...senders];
}

function fingerprint(...values: string[]) {
  return hmac(
    JSON.stringify(['forwarding-v1', ...values]),
    calendarConfig().CALENDAR_ENCRYPTION_KEY || '',
  );
}

async function sendCode(owner: string, sender: string) {
  const { apiKey } = await forwardingProvider();
  const now = Date.now();
  const id = crypto.randomUUID();
  const code = String(
    crypto.getRandomValues(new Uint32Array(1))[0] % 1_000_000,
  ).padStart(6, '0');
  const destination = await fingerprint(sender);
  const proof = await fingerprint(owner, sender, id, code);
  // Only keyed digests are retained. A single conditional write protects both
  // the destination and the account from concurrent resend requests.
  await env.DB.prepare(
    'DELETE FROM email_sender_verifications WHERE issued_at < ?',
  )
    .bind(now - day)
    .run();
  const result = await env.DB.prepare(
    'INSERT INTO email_sender_verifications (id, owner_id, sender_hash, code_hash, issued_at) ' +
      'SELECT ?, ?, ?, ?, ? WHERE NOT EXISTS (SELECT 1 FROM email_sender_verifications ' +
      'WHERE (owner_id = ? OR sender_hash = ?) AND issued_at > ?) ' +
      'AND (SELECT count(*) FROM email_sender_verifications WHERE owner_id = ?) < 10 ' +
      'AND (SELECT count(*) FROM email_sender_verifications WHERE sender_hash = ?) < 5',
  )
    .bind(
      id,
      owner,
      destination,
      proof,
      now,
      owner,
      destination,
      now - minute,
      owner,
      destination,
    )
    .run();
  if (!result.meta.changes)
    throw failure(
      'Please wait a minute between codes. Each address can receive five codes per day.',
      429,
    );
  try {
    const sent = await fetch('https://api.resend.com/emails', {
      method: 'POST',
      headers: {
        Authorization: 'Bearer ' + apiKey,
        'Content-Type': 'application/json',
        'Idempotency-Key': 'forwarding/' + id,
      },
      body: JSON.stringify({
        from: 'Followthrough <verify@followthrough.link>',
        to: [sender],
        subject: 'Verify your email for Followthrough',
        text:
          'Your verification code is ' +
          code +
          '. It expires in 10 minutes.\n\nEnter it only in your own Followthrough settings. This allows emails you forward to become tasks in your workspace. Never share this code. If you didn’t request it, ignore this message.',
        headers: { 'Auto-Submitted': 'auto-generated' },
      }),
      signal: AbortSignal.timeout(12_000),
    });
    if (!sent.ok) throw new Error();
  } catch {
    await env.DB.prepare(
      'UPDATE email_sender_verifications SET attempts = 5 WHERE id = ?',
    )
      .bind(id)
      .run();
    throw failure(
      'We couldn’t send a verification code. Try again in a minute.',
      503,
    );
  }
}

async function redeem(owner: string, sender: string, input: unknown) {
  const code = text(input, 'Code', 6, true);
  const expired = failure(
    'That code is invalid or expired. Check the latest email or request a new code.',
  );
  if (!/^\d{6}$/.test(code)) throw expired;
  const destination = await fingerprint(sender);
  const last = await env.DB.prepare(
    'SELECT id FROM email_sender_verifications WHERE owner_id = ? AND sender_hash = ? ORDER BY issued_at DESC LIMIT 1',
  )
    .bind(owner, destination)
    .first<{ id: string }>();
  if (!last) throw expired;
  const proof = await fingerprint(owner, sender, last.id, code);
  // One successful redemption or five failed guesses consume this challenge.
  const result = await env.DB.prepare(
    'UPDATE email_sender_verifications SET attempts = CASE WHEN code_hash = ? THEN 5 ELSE attempts + 1 END ' +
      'WHERE id = ? AND attempts < 5 AND issued_at > ? AND id = ' +
      '(SELECT id FROM email_sender_verifications WHERE owner_id = ? AND sender_hash = ? ORDER BY issued_at DESC LIMIT 1) ' +
      'RETURNING code_hash = ? AS valid',
  )
    .bind(proof, last.id, Date.now() - 10 * minute, owner, destination, proof)
    .first<{ valid: number }>();
  if (result?.valid !== 1) throw expired;
}

async function enable(owner: string, sender: string) {
  // Claim and check both the per-account cap and every previous reservation
  // in the same write. Expired subscriptions retain their sender ownership.
  const result = await env.DB.prepare(
    'INSERT INTO email_forwarding_senders (sender, owner_id, approved_at) ' +
      'SELECT ?, ?, ? WHERE NOT EXISTS (' +
      'SELECT 1 FROM email_connections c, json_each(c.allowed_senders) s ' +
      'WHERE (c.credentials = ? OR c.owner_id = ?) AND lower(trim(s.value)) = ?) ' +
      'AND (SELECT count(*) FROM email_forwarding_senders WHERE owner_id = ?) + ' +
      'coalesce((SELECT json_array_length(allowed_senders) FROM email_connections WHERE owner_id = ?), 0) < ? ' +
      'ON CONFLICT(sender) DO NOTHING',
  )
    .bind(
      sender,
      owner,
      Date.now(),
      managedEmail,
      calendarConfig().CALENDAR_BACKGROUND_OWNER_ID || '',
      sender,
      owner,
      owner,
      maxSenders,
    )
    .run();
  if (!result.meta.changes) {
    const current = await emailCaptureStatus(owner);
    if (current.allowedSenders.includes(sender)) return;
    throw failure(
      current.allowedSenders.length >= maxSenders
        ? 'Remove a sender before adding another.'
        : 'This sender is already linked. Remove it from the other account first or use another email.',
      409,
    );
  }
}

async function remove(owner: string, sender: string) {
  // The service provider and existing private aliases stay intact when
  // their last sender is removed, including after a downgrade.
  await env.DB.batch([
    env.DB.prepare(
      'UPDATE email_sender_verifications SET attempts = 5 WHERE owner_id = ? AND sender_hash = ?',
    ).bind(owner, await fingerprint(sender)),
    env.DB.prepare(
      'DELETE FROM email_forwarding_senders WHERE owner_id = ? AND sender = ?',
    ).bind(owner, sender),
    env.DB.prepare(
      'UPDATE email_connections SET allowed_senders = (SELECT json_group_array(value) FROM json_each(allowed_senders) WHERE lower(trim(value)) <> ?), updated_at = ? WHERE owner_id = ? AND (credentials = ? OR owner_id = ?)',
    ).bind(
      sender,
      new Date().toISOString(),
      owner,
      managedEmail,
      calendarConfig().CALENDAR_BACKGROUND_OWNER_ID || '',
    ),
  ]);
}

export async function forwardingSettings(
  owner: string,
  body?: Record<string, unknown>,
) {
  const service = owner === calendarConfig().CALENDAR_BACKGROUND_OWNER_ID;
  const existing = await emailCaptureStatus(owner);
  const action = body && text(body.action, 'Action', 20, true);
  if (action === 'remove') {
    const sender = text(body?.sender, 'Sender', 500, true).toLowerCase();
    if (existing.allowedSenders.includes(sender)) await remove(owner, sender);
  }
  // Revocation must remain usable when the billing service is unavailable.
  const active =
    action === 'remove'
      ? await allowForwarding(owner, true).catch(() => false)
      : await allowForwarding(owner, true);
  const verified = active ? await choices(owner) : [];
  if (action && action !== 'remove') {
    if (!active)
      throw failure('Email forwarding requires Pro or an active trial.', 403);
    if (existing.allowedSenders.length >= maxSenders)
      throw failure('Remove a sender before adding another.');
    const sender = mailbox(body?.sender);
    if (existing.allowedSenders.includes(sender))
      throw failure('This sender is already approved.');
    if (action === 'enable') {
      if (!verified.includes(sender))
        throw failure('Verify this email first.', 403);
      await forwardingProvider();
      await enable(owner, sender);
    } else if (action === 'send-code') {
      await sendCode(owner, sender);
    } else if (action === 'verify') {
      await redeem(owner, sender, body?.code);
      await enable(owner, sender);
    } else throw failure('Unknown forwarding action.');
  }
  const state = action ? await emailCaptureStatus(owner) : existing;
  return {
    ...state,
    active,
    service,
    maxSenders,
    verified: verified.filter((email) => !state.allowedSenders.includes(email)),
  };
}
