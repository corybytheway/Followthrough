// Created by Cory McCabe
import { env, waitUntil } from 'cloudflare:workers';
import { APP_ORIGIN } from './app-origin';
import {
  authorize,
  authorizeUrl,
  Basecamp,
  getTokens,
  isIOSApp,
  type App,
  type Credentials,
  type PreferredBoard,
} from './basecamp-api';
import { hash, randomToken, seal, unseal } from './calendar-security';
import { InputError, text } from './validation';

const config = () => env as unknown as Record<string, string>;
const secret = () => config().CALENDAR_ENCRYPTION_KEY;
const serverApp = () => ({
  clientId: config().BASECAMP_CLIENT_ID,
  clientSecret: config().BASECAMP_CLIENT_SECRET,
  callback:
    (config().CALENDAR_APP_ORIGIN || APP_ORIGIN) + '/api/basecamp/callback',
});
export const usesIOSTriage = (owner: string) =>
  !!owner && config().CALENDAR_BACKGROUND_OWNER_ID === owner;
export const callbackURL = () => serverApp().callback;
const serverConfigured = () =>
  Boolean(serverApp().clientId && serverApp().clientSecret);
export const ownerSetupAllowed = (owner: string) =>
  usesIOSTriage(owner) && !!secret() && !serverConfigured();

async function registration(owner: string): Promise<App | null> {
  if (!secret()) return null;
  if (usesIOSTriage(owner)) {
    const row = await env.DB.prepare(
      'SELECT registration FROM basecamp_connections WHERE owner_id=?',
    )
      .bind(owner)
      .first<{ registration: string | null }>();
    if (row?.registration) {
      const local = await unseal<Pick<App, 'clientId' | 'clientSecret'>>(
        row.registration,
        secret(),
        'basecamp-client:' + owner,
      );
      return { ...local, callback: callbackURL() };
    }
  }
  return serverConfigured() ? serverApp() : null;
}

export async function configured(owner: string) {
  return !!(await registration(owner));
}

// Only the original workspace can register its own client. The registration
// never becomes a shared fallback for other Followthrough users.
export async function registerClient(
  owner: string,
  raw: Record<string, unknown>,
) {
  if (!ownerSetupAllowed(owner))
    throw Object.assign(
      new InputError('Only the original workspace can set up Basecamp.'),
      { status: 403 },
    );
  if (await storedCredentials(owner))
    throw conflict('Disconnect Basecamp before changing its registration.');
  const clientId = text(raw.clientId, 'Client ID', 256, true);
  const clientSecret = text(raw.clientSecret, 'Client secret', 512, true);
  if (
    ![clientId, clientSecret].every(
      (value) => value.length >= 12 && !/\s/.test(value),
    )
  )
    throw new InputError(
      'Enter the client ID and secret from your 37signals integration.',
    );
  const sealed = await seal(
    { clientId, clientSecret },
    secret(),
    'basecamp-client:' + owner,
  );
  await env.DB.prepare(
    'INSERT INTO basecamp_connections (owner_id,registration) VALUES (?,?) ON CONFLICT(owner_id) DO UPDATE SET registration=excluded.registration,state_hash=NULL,state_expires=NULL',
  )
    .bind(owner, sealed)
    .run();
}

export function conflict(message: string) {
  return Object.assign(new InputError(message), { status: 409 });
}

const leaseDuration = 120_000;
export type BasecampLease = {
  token: string;
  renew: () => Promise<void>;
};

// Serialize token rotation, link creation, disconnect and completion per owner.
// Keep cleanup alive if a native sheet or browser tab closes during a write.
export function withBasecampLock<T>(
  owner: string,
  work: (lease: BasecampLease) => Promise<T>,
  waitMs = 2500,
) {
  const operation = (async () => {
    const token = crypto.randomUUID();
    const deadline = Date.now() + waitMs;
    let expiresAt: number;
    for (;;) {
      const now = Date.now();
      expiresAt = now + leaseDuration;
      const result = await env.DB.prepare(
        'INSERT INTO basecamp_locks (owner_id,token,expires_at) VALUES (?,?,?) ON CONFLICT(owner_id) DO UPDATE SET token=excluded.token,expires_at=excluded.expires_at WHERE basecamp_locks.expires_at < ?',
      )
        .bind(owner, token, expiresAt, now)
        .run();
      if (result.meta.changes) break;
      if (now >= deadline)
        throw conflict('Basecamp is still syncing. Try again in a moment.');
      await new Promise((resolve) => setTimeout(resolve, 200));
    }
    try {
      return await work({
        token,
        // Renew between requests so a long checklist still has one writer.
        // An expired lease or a replacement token must stop this writer.
        async renew() {
          const now = Date.now();
          if (now < expiresAt - leaseDuration / 2) return;
          const renewed = await env.DB.prepare(
            'UPDATE basecamp_locks SET expires_at=? WHERE owner_id=? AND token=? AND expires_at>?',
          )
            .bind(now + leaseDuration, owner, token, now)
            .run();
          if (!renewed.meta.changes)
            throw conflict('Basecamp sync was interrupted. Refresh the task.');
          expiresAt = now + leaseDuration;
        },
      });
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
  const app = await registration(owner);
  if (!app)
    throw new InputError(
      'Basecamp needs to be configured on the Followthrough server.',
    );
  const state = randomToken();
  await env.DB.prepare(
    'INSERT INTO basecamp_connections (owner_id,state_hash,state_expires) VALUES (?,?,?) ON CONFLICT(owner_id) DO UPDATE SET state_hash=excluded.state_hash,state_expires=excluded.state_expires',
  )
    .bind(owner, await hash(state), Date.now() + 600000)
    .run();
  return authorizeUrl(app, state);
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
    const app = await registration(owner);
    if (!app || !state || !code)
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
    const credentials = await authorize(app, code);
    if (old && old.identity !== credentials.identity)
      throw new InputError(
        'Disconnect the current Basecamp account before switching identities.',
      );
    await saveCredentials(owner, credentials);
    await restartPausedChecks(owner);
    if (usesIOSTriage(owner)) {
      // Keep the authorized connection even when the board is temporarily
      // unavailable. The signed-in setup screen can repeat this read-only check.
      try {
        await findPreferredBoard(owner, credentials);
      } catch {
        /* retry from settings */
      }
    }
  });
}

export const pausedCheck = Number.MAX_SAFE_INTEGER;

// Resume only access failures. Preserve rate limits and finished links.
async function restartPausedChecks(owner: string, board?: PreferredBoard) {
  await env.DB.prepare(
    "UPDATE basecamp_links SET next_check=0,problem=NULL,etag=NULL WHERE owner_id=? AND phase IN ('linked','sending') AND next_check=?" +
      (board ? ' AND account_id=? AND project_id=? AND board_id=?' : ''),
  )
    .bind(
      owner,
      pausedCheck,
      ...(board ? [board.accountId, board.projectId, board.boardId] : []),
    )
    .run();
  // Re-enable only rejected steps. Keep pending writes, legacy IDs and any
  // provider backoff intact, even if access was checked for just one board.
  await env.DB.prepare(
    `UPDATE basecamp_links SET step_map=(
       SELECT json_group_object(key, CASE type WHEN 'object'
         THEN json_remove(value,'$.denied') ELSE value END)
       FROM json_each(basecamp_links.step_map)
     ) WHERE owner_id=? AND phase='linked' AND instr(step_map,'"denied"')>0` +
      (board ? ' AND account_id=? AND project_id=? AND board_id=?' : ''),
  )
    .bind(
      owner,
      ...(board ? [board.accountId, board.projectId, board.boardId] : []),
    )
    .run();
}

export async function findPreferredBoard(
  owner: string,
  credentials: Credentials,
) {
  if (!usesIOSTriage(owner))
    throw new InputError('Choose a board from a saved task.');
  const matches = [];
  for (const account of credentials.accounts) {
    const client = new Basecamp(credentials, account.id);
    const boards = await client.boards();
    for (const board of boards) {
      if (isIOSApp(board.title)) matches.push({ account, board, client });
    }
  }
  if (!matches.length)
    throw new InputError(
      'No enabled iOS App Card Table was found. Check your Basecamp account and project access.',
    );
  if (matches.length !== 1)
    throw new InputError(
      'More than one iOS App table is available. Choose the project when sending a card.',
    );
  const { account, board, client } = matches[0];
  const destination = await client.destination(board.id, true);
  if (destination.projectId !== board.projectId)
    throw conflict('The board moved. Check the board again.');
  credentials.preferred = {
    accountId: account.id,
    boardId: board.id,
    projectId: board.projectId,
    name: board.name,
    column: destination.column,
  };
  await saveCredentials(owner, credentials);
  await restartPausedChecks(owner, credentials.preferred);
  return credentials.preferred;
}

// Call inside the owner lease. Refresh only on demand and persist rotated tokens.
export async function access(owner: string) {
  const credentials = await storedCredentials(owner);
  const app = await registration(owner);
  if (!credentials || !app)
    throw new InputError('Connect Basecamp to continue.');
  if (credentials.expires < Date.now() + 120000) {
    Object.assign(
      credentials,
      await getTokens(app, { refresh: credentials.refresh }),
    );
    await saveCredentials(owner, credentials);
  }
  return credentials;
}

// Transfers started before step sync have no local step ID.
export type ApprovedStep = {
  id?: string;
  title: string;
  done: boolean;
  key: string;
};

// Only the originally reviewed checklist is eligible for retries. Credentials,
// notes and original input are never part of the temporary transfer record.
export function sealSteps(
  owner: string,
  taskId: string,
  steps: ApprovedStep[],
) {
  return seal(
    steps,
    secret(),
    JSON.stringify(['basecamp-steps', owner, taskId]),
  );
}

export function approvedSteps(owner: string, link: Link) {
  if (!link.step_plan)
    throw conflict(
      'The original checklist is unavailable. Finish the subtasks in Basecamp.',
    );
  return unseal<ApprovedStep[]>(
    link.step_plan,
    secret(),
    JSON.stringify(['basecamp-steps', owner, link.task_id]),
  );
}

// Earlier links saved only the remote ID. New ones also remember the last
// checkmark both apps agreed on, so a later change can flow either way.
export type StepPair = {
  id: string;
  done: boolean;
  pending?: boolean; // Value sent when a reply might have been lost.
  denied?: boolean; // Pause this write until access is rechecked.
};
export type StepMap = Record<string, StepPair | string>;

export type Link = {
  task_id: string;
  account_id: string;
  project_id: string;
  board_id: string | null;
  card_id: string | null;
  phase: 'creating' | 'sending' | 'linked' | 'finished';
  pending_completion: string | null;
  step_map: string | null;
  step_plan: string | null;
  step_ids: string | null;
  next_check: number;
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
