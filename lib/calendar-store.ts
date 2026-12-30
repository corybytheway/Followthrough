// Created by Cory McCabe
import { env, waitUntil } from 'cloudflare:workers';
import {
  emptyCalendarConnection,
  normalizeGoogleAccounts,
  includesMailScope,
  needsGoogleReconnect,
  connectedGoogleAccounts,
  calendarAccountIdentities,
  type CalendarConnection,
  type CalendarCredentials,
  type CalendarStatus,
} from './calendar-model';
import { seal, unseal } from './calendar-security';
import { InputError } from './validation';
import { backgroundConfigured, backgroundHealthy } from './calendar-background';
import { APP_ORIGIN } from './app-origin';
import { runCalendarOperation } from './calendar-operation';
type Row = { credentials: string; document: string };
export const calendarConfig = () => env as unknown as Record<string, string>;
const secret = () => calendarConfig().CALENDAR_ENCRYPTION_KEY || '';
export const calendarOrigin = () =>
  calendarConfig().CALENDAR_APP_ORIGIN ||
  APP_ORIGIN;
export const callbackUrl = () =>
  `${calendarOrigin()}/api/calendars/google/callback`;
// The original owner keeps their existing OAuth registration. Invitees use
// that same application registration but receive their own refresh tokens.
export async function sharedGoogleApp(owner: string) {
  const host = calendarConfig().CALENDAR_BACKGROUND_OWNER_ID;
  if (!host || host === owner) return null;
  const { credentials } = await readCalendar(host);
  const app = credentials.googleApp || credentials.google;
  return app
    ? {
        clientId: app.clientId,
        clientSecret: app.clientSecret,
      }
    : null;
}
export async function readCalendar(owner: string): Promise<{
  connection: CalendarConnection;
  credentials: CalendarCredentials;
}> {
  const row = await env.DB.prepare(
    'SELECT credentials, document FROM calendar_connections WHERE owner_id = ?',
  )
    .bind(owner)
    .first<Row>();
  const stored = row ? (JSON.parse(row.document) as CalendarConnection) : null;
  const result = row
    ? {
        connection: {
          ...stored!,
          zohoCalendars: stored!.zohoCalendars || [],
          selectedZoho: stored!.selectedZoho || [],
          ignoreAllDayZoho: stored!.ignoreAllDayZoho || [],
          ignoreAllDayGoogle: stored!.ignoreAllDayGoogle || [],
          ignoreAllDayIcloud: stored!.ignoreAllDayIcloud || [],
        },
        credentials: await unseal<CalendarCredentials>(row.credentials, secret(), owner),
      }
    : { connection: emptyCalendarConnection(), credentials: {} };
  normalizeGoogleAccounts(result.connection, result.credentials);
  return result;
}
export async function saveCalendar(
  owner: string,
  connection: CalendarConnection,
  credentials: CalendarCredentials,
) {
  normalizeGoogleAccounts(connection, credentials);
  const document = JSON.stringify(connection);
  if (document.length > 200_000)
    throw new InputError(
      'There are too many calendars to store this connection.',
    );
  await env.DB.prepare(
    'INSERT INTO calendar_connections (owner_id, credentials, document, updated_at) VALUES (?, ?, ?, ?) ON CONFLICT(owner_id) DO UPDATE SET credentials = excluded.credentials, document = excluded.document, updated_at = excluded.updated_at',
  )
    .bind(
      owner,
      await seal(credentials, secret(), owner),
      document,
      new Date().toISOString(),
    )
    .run();
}
// Called under the calendar lease. Only the original pilot owner could opt
// into mail. Keep the encrypted token for retry on a temporary Google error.
export async function retireMailGrants(owner: string, connection: CalendarConnection, credentials: CalendarCredentials) {
  if (owner !== calendarConfig().CALENDAR_BACKGROUND_OWNER_ID) return;
  normalizeGoogleAccounts(connection, credentials);
  let revoked = 0, pending = 0;
  if (credentials.oauth?.purpose === 'gmail') delete credentials.oauth;
  for (const google of Object.values(credentials.googleAccounts || {})) {
    if (!includesMailScope(google.scopes)) continue;
    if (google.refreshToken) {
      try {
        const result = await fetch('https://oauth2.googleapis.com/revoke', {
          method: 'POST',
          redirect: 'manual',
          body: new URLSearchParams({ token: google.refreshToken }),
          signal: AbortSignal.timeout(8_000),
        });
        if (result.status === 200) revoked++;
        else if (result.status !== 400 || (await result.json() as { error?: string }).error !== 'invalid_token') {
          pending++;
          continue;
        }
      } catch {
        pending++;
        continue;
      }
    }
    delete google.refreshToken;
    delete google.scopes;
    google.needsReconnect = true;
  }
  connection.mailGrantsRetired = pending === 0;
  await saveCalendar(owner, connection, credentials);
  console.info(`Calendar-only migration: revoked=${revoked} pending=${pending}`);
}

export async function calendarStatus(owner: string): Promise<CalendarStatus> {
  const { connection, credentials } = await readCalendar(owner);
  const sharedApp = await sharedGoogleApp(owner);
  return {
    ...connection,
    googleAccounts: connection.googleAccounts?.map((account) => ({
      ...account,
      needsReconnect: needsGoogleReconnect(credentials.googleAccounts?.[account.id]),
    })),
    taskOutputProviders: ['google', 'icloud'],
    backgroundConfigured: backgroundConfigured(calendarConfig(), owner),
    backgroundHealthy:
      connection.syncEnabled &&
      !Object.values(credentials.googleAccounts || {}).some(needsGoogleReconnect) &&
      backgroundConfigured(calendarConfig(), owner) &&
      backgroundHealthy(connection.lastBackgroundSync),
    available: !!secret(),
    googleConfigured: !!credentials.googleApp || !!credentials.google || !!sharedApp,
    googleAppManaged: !!sharedApp,
    googleConnected: connectedGoogleAccounts(connection, credentials).length > 0,
    icloudConnected: !!credentials.icloud,
    zohoConnected: !!credentials.zoho,
    ...calendarAccountIdentities(connection, credentials),
    callbackUrl: callbackUrl(),
  };
}
export async function calendarFlags(owner: string) {
  const row = await env.DB.prepare(
    'SELECT document FROM calendar_connections WHERE owner_id = ?',
  )
    .bind(owner)
    .first<{ document: string }>();
  const connection = row
    ? (JSON.parse(row.document) as CalendarConnection)
    : null;
  return {
    google: !!(connection?.googleAccounts?.length || connection?.googleCalendars.length),
    icloud: !!connection?.icloudCalendars.length,
    zoho: !!connection?.zohoCalendars?.length,
    calendarSyncEnabled: !!connection?.syncEnabled,
    background:
      !!connection?.syncEnabled &&
      backgroundConfigured(calendarConfig(), owner) &&
      backgroundHealthy(connection.lastBackgroundSync),
  };
}
export async function withCalendarLock<T>(
  owner: string,
  work: () => Promise<T>,
  options: { waitMs?: number } = {},
): Promise<T> {
  const token = crypto.randomUUID();
  return runCalendarOperation(
    work,
    {
      acquire: async () => {
        const now = Date.now();
        const lock = await env.DB.prepare(
          'INSERT INTO calendar_locks (owner_id, token, expires_at) VALUES (?, ?, ?) ON CONFLICT(owner_id) DO UPDATE SET token = excluded.token, expires_at = excluded.expires_at WHERE calendar_locks.expires_at < ?',
        )
          .bind(owner, token, now + 300_000, now)
          .run();
        return !!lock.meta.changes;
      },
      release: async () => {
        await env.DB.prepare(
          'DELETE FROM calendar_locks WHERE owner_id = ? AND token = ?',
        )
          .bind(owner, token)
          .run();
      },
      retain: waitUntil,
    },
    options.waitMs,
  );
}
