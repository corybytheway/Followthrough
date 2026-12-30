// Created by Cory McCabe
import { env } from 'cloudflare:workers';
import { calendarConfig } from './calendar-store';
import { seal, unseal } from './calendar-security';
import { InputError } from './validation';
import { emailAddressAliases } from './email-addresses';

export const sharedInbox = 'tasks@followthrough.link';
// Legacy per-account aliases are still valid for their original owners.
export const managedEmail = 'managed:v1';
type Credentials = { apiKey: string; webhookSecret: string };
type Row = {
  owner_id: string;
  inbound_address: string;
  allowed_senders: string;
  credentials: string;
};

export type EmailConnection = Credentials & {
  managed?: boolean;
  ownerId: string;
  address: string;
  allowedSenders: string[];
  // Shared inbox delivery must name this address in the visible To or Cc.
  visibleRecipient?: string;
  approvedAt?: number;
};

type SharedRecipient = Credentials & {
  ownerId?: never;
  resolveSender(sender: string): Promise<EmailConnection | null>;
};

export async function forwardingProvider(): Promise<Credentials> {
  const config = calendarConfig();
  const host = config.CALENDAR_BACKGROUND_OWNER_ID;
  const row =
    host &&
    (await env.DB.prepare(
      'SELECT credentials FROM email_connections WHERE owner_id = ?',
    )
      .bind(host)
      .first<{ credentials: string }>());
  if (!row || !host || row.credentials === managedEmail)
    throw Object.assign(
      new InputError(
        'Email forwarding is temporarily unavailable. Please try again later.',
      ),
      { status: 503 },
    );
  return unseal<Credentials>(
    row.credentials,
    config.CALENDAR_ENCRYPTION_KEY || '',
    'email:' + host,
  );
}

export async function emailCaptureStatus(ownerId: string) {
  const row = await env.DB.prepare(
    'SELECT json_group_array(sender) AS senders FROM (' +
      'SELECT lower(trim(value)) AS sender, 0 AS added FROM email_connections c, json_each(c.allowed_senders) ' +
      'WHERE c.owner_id = ? AND (c.credentials = ? OR c.owner_id = ?) ' +
      'UNION ALL SELECT sender, approved_at AS added FROM email_forwarding_senders WHERE owner_id = ? ' +
      'ORDER BY added, sender)',
  )
    .bind(
      ownerId,
      managedEmail,
      calendarConfig().CALENDAR_BACKGROUND_OWNER_ID || '',
      ownerId,
    )
    .first<{ senders: string }>();
  const allowedSenders = [
    ...new Set(JSON.parse(row?.senders || '[]') as string[]),
  ];
  return {
    connected: allowedSenders.length > 0,
    address: sharedInbox,
    allowedSenders,
  };
}

async function sharedRecipient(recipient: string): Promise<SharedRecipient> {
  const credentials = await forwardingProvider();
  return {
    ...credentials,
    // The webhook must be authenticated before consulting sender ownership.
    async resolveSender(sender: string) {
      // Include already verified legacy associations without rewriting them.
      // A prior duplicate is ambiguous, even if only one account is paid.
      const match = await env.DB.prepare(
        'SELECT min(owner_id) AS owner_id, max(approved_at) AS approved_at FROM (' +
          'SELECT owner_id, approved_at FROM email_forwarding_senders WHERE sender = ? ' +
          'UNION ALL SELECT c.owner_id, 0 FROM email_connections c, json_each(c.allowed_senders) s ' +
          'WHERE (c.credentials = ? OR c.owner_id = ?) AND lower(trim(s.value)) = ?' +
          ') HAVING count(DISTINCT owner_id) = 1',
      )
        .bind(
          sender,
          managedEmail,
          calendarConfig().CALENDAR_BACKGROUND_OWNER_ID || '',
          sender,
        )
        .first<{ owner_id: string; approved_at: number }>();
      if (!match?.owner_id) return null;
      return {
        ...credentials,
        ownerId: match.owner_id,
        managed: true,
        address: sharedInbox,
        visibleRecipient: recipient,
        allowedSenders: [sender],
        approvedAt: match.approved_at,
      };
    },
  };
}

export async function findEmailConnection(
  addresses: string[],
): Promise<SharedRecipient | EmailConnection | null> {
  const recipients = new Set(
    addresses.map((address) => address.trim().toLowerCase()),
  );
  if (recipients.size > 50) return null;
  const shared = emailAddressAliases(sharedInbox).find((address) =>
    recipients.has(address),
  );
  if (shared) {
    // Never fall back to the shared inbox when an old private alias was also
    // addressed. A single message must not create tasks in two workspaces.
    if (
      [...recipients].some((address) =>
        /^add-[^@]+@followthrough\.link$/.test(address),
      )
    )
      return null;
    return sharedRecipient(shared);
  }
  let matched: Row | undefined;
  for (const address of recipients) {
    const row = await env.DB.prepare(
      'SELECT owner_id, inbound_address, allowed_senders, credentials FROM email_connections WHERE inbound_address = ?',
    )
      .bind(address)
      .first<Row>();
    if (!row) continue;
    if (matched && matched.owner_id !== row.owner_id) return null;
    matched = row;
  }
  if (!matched) return null;
  const managed = matched.credentials === managedEmail;
  const credentials = managed
    ? await forwardingProvider()
    : await unseal<Credentials>(
        matched.credentials,
        calendarConfig().CALENDAR_ENCRYPTION_KEY || '',
        'email:' + matched.owner_id,
      );
  return {
    ...credentials,
    managed,
    ownerId: matched.owner_id,
    address: matched.inbound_address,
    allowedSenders: JSON.parse(matched.allowed_senders) as string[],
  };
}

// Rotation changes only the encrypted provider credentials. Approving a
// mailbox always goes through the same verified forwarding flow, even on the
// account carrying the service connection.
export async function configureEmailProvider(
  ownerId: string,
  input: Credentials,
) {
  const config = calendarConfig();
  if (!ownerId || ownerId !== config.CALENDAR_BACKGROUND_OWNER_ID)
    throw Object.assign(new InputError('Provider access denied.'), {
      status: 403,
    });
  if (!/^re_[A-Za-z0-9_-]{20,}$/.test(input.apiKey.trim()))
    throw new InputError('Enter a valid Resend API key.');
  if (!/^whsec_[A-Za-z0-9+/=_-]{20,}$/.test(input.webhookSecret.trim()))
    throw new InputError('Enter a valid Resend webhook signing secret.');
  const credentials = await seal(
    {
      apiKey: input.apiKey.trim(),
      webhookSecret: input.webhookSecret.trim(),
    },
    config.CALENDAR_ENCRYPTION_KEY || '',
    'email:' + ownerId,
  );
  await env.DB.prepare(
    "INSERT INTO email_connections (owner_id, inbound_address, allowed_senders, credentials, updated_at) VALUES (?, ?, '[]', ?, ?) " +
      'ON CONFLICT(owner_id) DO UPDATE SET credentials = excluded.credentials, updated_at = excluded.updated_at',
  )
    .bind(ownerId, sharedInbox, credentials, new Date().toISOString())
    .run();
  return emailCaptureStatus(ownerId);
}
