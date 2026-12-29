// Created by Cory McCabe
import { env, waitUntil } from 'cloudflare:workers';
import { APP_ORIGIN } from './app-origin';
import {
  authorize,
  authorizeUrl,
  getTokens,
  type Credentials,
} from './basecamp-api';
import { hash, randomToken, seal, unseal } from './calendar-security';
import { InputError } from './validation';

const config = () => env as unknown as Record<string, string>;
const secret = () => config().CALENDAR_ENCRYPTION_KEY;
const app = () => ({
  clientId: config().BASECAMP_CLIENT_ID,
  clientSecret: config().BASECAMP_CLIENT_SECRET,
  callback:
    (config().CALENDAR_APP_ORIGIN || APP_ORIGIN) + '/api/basecamp/callback',
});
export const configured = () =>
  Boolean(secret() && app().clientId && app().clientSecret);

export function conflict(message: string) {
  return Object.assign(new InputError(message), { status: 409 });
}

// Serialize token rotation, link creation, disconnect and completion per owner.
// Keep cleanup alive if a native sheet or browser tab closes during a write.
export function withBasecampLock<T>(
  owner: string,
  work: () => Promise<T>,
  waitMs = 2500,
) {
  const operation = (async () => {
    const token = crypto.randomUUID();
    const deadline = Date.now() + waitMs;
    for (;;) {
      const now = Date.now();
      const result = await env.DB.prepare(
        'INSERT INTO basecamp_locks (owner_id,token,expires_at) VALUES (?,?,?) ON CONFLICT(owner_id) DO UPDATE SET token=excluded.token,expires_at=excluded.expires_at WHERE basecamp_locks.expires_at < ?',
      )
        .bind(owner, token, now + 120000, now)
        .run();
      if (result.meta.changes) break;
      if (now >= deadline)
        throw conflict('Basecamp is still syncing. Try again in a moment.');
      await new Promise((resolve) => setTimeout(resolve, 200));
    }
    try {
      return await work();
    } finally {
      await env.DB.prepare(
        'DELETE FROM basecamp_locks WHERE owner_id=? AND token=?',
      )
        .bind(owner, token)
        .run();
    }
  })();
  waitUntil(operation.catch(() => {}));
  return operation;
}

export async function startBasecamp(owner: string) {
  if (!configured())
    throw new InputError(
      'Basecamp needs to be configured on the Followthrough server.',
    );
  const state = randomToken();
  await env.DB.prepare(
    'INSERT INTO basecamp_connections (owner_id,state_hash,state_expires) VALUES (?,?,?) ON CONFLICT(owner_id) DO UPDATE SET state_hash=excluded.state_hash,state_expires=excluded.state_expires',
  )
    .bind(owner, await hash(state), Date.now() + 600000)
    .run();
  return authorizeUrl(app(), state);
}

async function saveCredentials(owner: string, credentials: Credentials) {
  const encrypted = await seal(credentials, secret(), 'basecamp:' + owner);
  const updated = await env.DB.prepare(
    'UPDATE basecamp_connections SET credentials=? WHERE owner_id=?',
  )
    .bind(encrypted, owner)
    .run();
  if (!updated.meta.changes) throw conflict('Connect Basecamp again.');
}

export async function storedCredentials(owner: string) {
  const row = await env.DB.prepare(
    'SELECT credentials FROM basecamp_connections WHERE owner_id=?',
  )
    .bind(owner)
    .first<{ credentials: string | null }>();
  return row?.credentials
    ? unseal<Credentials>(row.credentials, secret(), 'basecamp:' + owner)
    : null;
}

export async function finishBasecamp(owner: string, query: URLSearchParams) {
  return withBasecampLock(owner, async () => {
    const state = query.get('state'),
      code = query.get('code');
    if (!configured() || !state || !code)
      throw new InputError('Basecamp authorization was cancelled.');
    const claimed = await env.DB.prepare(
      'UPDATE basecamp_connections SET state_hash=NULL,state_expires=NULL WHERE owner_id=? AND state_hash=? AND state_expires>?',
    )
      .bind(owner, await hash(state), Date.now())
      .run();
    if (!claimed.meta.changes)
      throw new InputError(
        'Restart the connection in the same Followthrough account.',
      );
    const old = await storedCredentials(owner);
    const credentials = await authorize(app(), code);
    if (old && old.identity !== credentials.identity)
      throw new InputError(
        'Disconnect the current Basecamp account before switching identities.',
      );
    await saveCredentials(owner, credentials);
    await env.DB.prepare(
      "UPDATE basecamp_links SET next_check=0,problem=NULL WHERE owner_id=? AND phase='linked'",
    )
      .bind(owner)
      .run();
  });
}

// Call inside the owner lease. Refresh only on demand and persist rotated tokens.
export async function access(owner: string) {
  const credentials = await storedCredentials(owner);
  if (!credentials || !configured())
    throw new InputError('Connect Basecamp to continue.');
  if (credentials.expires < Date.now() + 120000) {
    Object.assign(
      credentials,
      await getTokens(app(), { refresh: credentials.refresh }),
    );
    await saveCredentials(owner, credentials);
  }
  return credentials;
}

export type Link = {
  task_id: string;
  account_id: string;
  project_id: string;
  card_id: string | null;
  phase: 'creating' | 'sending' | 'linked' | 'finished';
  pending_completion: string | null;
  etag: string | null;
  problem: string | null;
};

export async function readLink(owner: string, taskId: string) {
  return env.DB.prepare(
    'SELECT * FROM basecamp_links WHERE owner_id=? AND task_id=?',
  )
    .bind(owner, taskId)
    .first<Link>();
}

export async function disconnectBasecamp(owner: string) {
  await env.DB.batch([
    env.DB.prepare('DELETE FROM basecamp_links WHERE owner_id=?').bind(owner),
    env.DB.prepare('DELETE FROM basecamp_connections WHERE owner_id=?').bind(
      owner,
    ),
  ]);
}
