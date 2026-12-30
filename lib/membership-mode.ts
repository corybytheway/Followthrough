// Created by Cory McCabe
import { currentSession, sessionStore, storeAllowed } from './native-store';
// Public rollout and pre-release testing are independent. Only enroll accounts
// the server has verified. A client flag, User-Agent or receipt URL isn't proof.
export type MembershipMode = 'Production' | 'Sandbox';
export type MembershipFlags = {
  FT_MEMBERSHIP_ENABLED?: string;
  FT_APP_STORE_ENVIRONMENT?: string;
  FT_TESTFLIGHT_MEMBERSHIPS?: string;
  DB?: D1Database;
};

export function testingEnabled(env: MembershipFlags) {
  return storeAllowed(env, 'Sandbox');
}

export async function membershipMode(
  env: MembershipFlags,
  owner: string,
): Promise<MembershipMode | undefined> {
  if (env.FT_APP_STORE_ENVIRONMENT === 'Dual') {
    if (currentSession(owner)) return sessionStore(env, owner);
    // Server work and the web follow public entitlements after launch.
    // Before launch, preserve the existing verified beta on web and mail.
    if (storeAllowed(env, 'Production')) return 'Production';
  }
  if (env.FT_MEMBERSHIP_ENABLED === 'true') return 'Production';
  if (!testingEnabled(env) || !env.DB) return;
  const admitted = await env.DB.prepare(
    'SELECT 1 FROM testflight_memberships WHERE owner_id = ? AND expires_at > ? LIMIT 1',
  )
    .bind(owner, Date.now())
    .first();
  if (admitted) return 'Sandbox';
}

export async function enrollTester(
  env: MembershipFlags,
  owner: string,
  signedApp: string,
  issuedAt: number,
) {
  const now = Date.now();
  const expires = issuedAt + 90 * 86400_000;
  if (
    !testingEnabled(env) ||
    !env.DB ||
    !Number.isSafeInteger(issuedAt) ||
    issuedAt > now + 300_000 ||
    expires <= now
  )
    return false;
  const digest = await crypto.subtle.digest(
    'SHA-256',
    new TextEncoder().encode(signedApp),
  );
  const key = Array.from(new Uint8Array(digest), (b) =>
    b.toString(16).padStart(2, '0'),
  ).join('');
  // Binding is atomic and retries are idempotent. Never retain Apple's JWS.
  const result = await env.DB.prepare(
    'INSERT INTO testflight_memberships (proof_hash, owner_id, expires_at) VALUES (?, ?, ?) ON CONFLICT (proof_hash) DO UPDATE SET expires_at = excluded.expires_at WHERE owner_id = excluded.owner_id',
  )
    .bind(key, owner, expires)
    .run();
  return result.meta.changes === 1;
}
