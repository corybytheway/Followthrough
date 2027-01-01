// Created by Cory McCabe
import { AsyncLocalStorage } from 'node:async_hooks';
import { InputError } from './validation';
import type { MembershipFlags, MembershipMode } from './membership-mode';

// Only a row fetched by the bearer authenticator can populate this context.
// Reuse it through nested workspace, suggestions, calendar and metering calls.
// Non-native requests (including forwarded mail) never inherit device access.
export type StoreSession = {
  id: string;
  owner_id: string;
  verified_store: string | null;
  store_expires: number | null;
};
const context = new AsyncLocalStorage<{ session?: StoreSession }>();

export function nativeStoreRoute(handle: (request: Request) => Promise<Response>) {
  return (request: Request) => context.run({}, () => handle(request));
}

export function currentSession(owner: string) {
  const session = context.getStore()?.session;
  return session?.owner_id === owner ? session : undefined;
}

export function storeAllowed(env: MembershipFlags, store: MembershipMode) {
  const dual = env.FT_APP_STORE_ENVIRONMENT === 'Dual';
  return store === 'Production'
    ? env.FT_MEMBERSHIP_ENABLED === 'true' &&
        (dual || env.FT_APP_STORE_ENVIRONMENT === 'Production')
    : env.FT_TESTFLIGHT_MEMBERSHIPS === 'true' &&
        (dual || (env.FT_APP_STORE_ENVIRONMENT === 'Sandbox' &&
          env.FT_MEMBERSHIP_ENABLED !== 'true'));
}

export function sessionStore(env: MembershipFlags, owner: string) {
  const session = currentSession(owner);
  const store = session?.verified_store;
  if ((store === 'Sandbox' || store === 'Production') &&
      (session?.store_expires ?? 0) > Date.now() && storeAllowed(env, store))
    return store;
}

export function authenticateStore(env: MembershipFlags, request: Request, row: StoreSession) {
  const scope = context.getStore();
  if (scope) scope.session = row;
  const path = new URL(request.url).pathname;
  if (env.FT_APP_STORE_ENVIRONMENT !== 'Dual' ||
      ['/api/native/session', '/api/native/purchases',
       '/api/native/delete-account'].includes(path)) return;
  const verified = sessionStore(env, row.owner_id);
  // The header is a mismatch guard when an App Store install replaces a beta
  // on the same device. It cannot enroll a session or select a billing pool.
  if (!verified || request.headers.get('X-Followthrough-Store') !== verified)
    throw Object.assign(new InputError('Reopen Followthrough to verify this installation.'), { status: 503, code: 'store_required' });
}

export async function bindInstallation(
  env: MembershipFlags, owner: string, store: MembershipMode, issuedAt: number,
) {
  const session = currentSession(owner);
  if (!env.DB || !session || !storeAllowed(env, store)) return false;
  const now = Date.now();
  const until = (store === 'Sandbox' ? issuedAt : now) + 90 * 86400_000;
  if (!Number.isSafeInteger(issuedAt) || issuedAt <= 0 || issuedAt > now + 300_000 || until <= now) return false;
  const result = await env.DB.prepare(
    'UPDATE native_sessions SET verified_store = ?, store_expires = MIN(?, refresh_expires) WHERE id = ? AND owner_id = ? AND revoked_at IS NULL AND refresh_expires > ?',
  ).bind(store, until, session.id, owner, now).run();
  return result.meta.changes === 1;
}
