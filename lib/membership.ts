// Created by Cory McCabe
// Server only. Account identity comes from the authenticated workspace, never
// from a client-supplied email, device ID, purchase record or trial date.
type Environment = {
  FT_SUPABASE_URL?: string;
  FT_SUPABASE_SECRET_KEY?: string;
};

type Status = 'eligible' | 'trial' | 'free' | 'paid' | 'grace';
type Plan = 'monthly' | 'annual' | 'lifetime';

export type Membership = {
  sandbox?: boolean;
  status: Status;
  plan: Plan | null;
  trialStartedAt: string | null;
  trialEndsAt: string | null;
  paidThrough: string | null;
  hasPro: boolean;
  features: {
    emailForwarding: boolean;
    smartSuggestions: boolean;
    lockScreenWidgets: boolean;
    controlCenterWidgets: boolean;
  };
  // Only Free has a weekly AI capture allowance.
  freeUsage: {
    aiCapturesThisWeek: { used: number; limit: number };
    handoffsToday: { used: number; limit: number };
  } | null;
};

function timestamp(value: unknown) {
  if (value === null) return null;
  if (typeof value !== 'string' || !Number.isFinite(Date.parse(value)))
    throw new Error('Invalid membership timestamp.');
  return new Date(value).toISOString();
}

function count(value: unknown, limit: unknown) {
  if (
    typeof limit !== 'number' ||
    !Number.isSafeInteger(limit) ||
    limit < 1 ||
    typeof value !== 'number' ||
    !Number.isInteger(value) ||
    value < 0 ||
    value > limit
  )
    throw new Error('Invalid membership usage.');
  return { used: value, limit };
}

function decode(value: unknown): Membership | null {
  if (value === null) return null;
  if (typeof value !== 'object') throw new Error('Invalid membership.');
  const row = value as Record<string, unknown>;
  const { status, plan } = row;
  if (
    (status !== 'eligible' &&
      status !== 'trial' &&
      status !== 'free' &&
      status !== 'paid' &&
      status !== 'grace') ||
    (plan !== null &&
      plan !== 'monthly' &&
      plan !== 'annual' &&
      plan !== 'lifetime') ||
    (status === 'paid' || status === 'grace') !== (plan !== null)
  )
    throw new Error('Invalid membership status.');
  const trialStartedAt = timestamp(row.trialStartedAt);
  const trialEndsAt = timestamp(row.trialEndsAt);
  const paidThrough = timestamp(row.paidThrough);
  if (
    (trialStartedAt === null) !== (trialEndsAt === null) ||
    (status === 'trial' && !trialEndsAt) ||
    (plan !== null && plan !== 'lifetime' && !paidThrough)
  )
    throw new Error('Incomplete membership dates.');
  const hasPro = status === 'trial' || status === 'paid' || status === 'grace';
  return {
    status,
    plan,
    trialStartedAt,
    trialEndsAt,
    paidThrough,
    hasPro,
    features: {
      emailForwarding: hasPro,
      smartSuggestions: hasPro,
      lockScreenWidgets: hasPro,
      controlCenterWidgets: hasPro,
    },
    freeUsage:
      status === 'free'
        ? {
            aiCapturesThisWeek: count(
              row.aiCapturesUsed,
              row.aiCapturesPerWeek,
            ),
            handoffsToday: count(row.handoffsUsed, 1),
          }
        : null,
  };
}

export function membershipServer(env: Environment) {
  const key = env.FT_SUPABASE_SECRET_KEY?.trim();
  const origin = new URL(env.FT_SUPABASE_URL || '');
  const loopback = ['localhost', '127.0.0.1', '[::1]'].includes(
    origin.hostname,
  );
  if (
    !key ||
    !/^(?:sb_secret_[A-Za-z0-9_-]+|eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)$/.test(
      key,
    ) ||
    (origin.protocol !== 'https:' &&
      !(loopback && origin.protocol === 'http:')) ||
    origin.pathname !== '/' ||
    origin.search ||
    origin.hash ||
    origin.username ||
    origin.password
  )
    throw new Error('Invalid membership configuration.');
  const headers = new Headers({
    apikey: key,
    'Content-Type': 'application/json',
    'Cache-Control': 'no-store',
  });
  if (key.startsWith('eyJ')) headers.set('Authorization', 'Bearer ' + key);
  return { origin, headers };
}

export async function membershipRPC(
  env: Environment,
  rpc:
    | 'followthrough_membership'
    | 'followthrough_testflight_membership'
    | 'followthrough_consume_free_use'
    | 'followthrough_apple_checkout',
  payload: Record<string, string | null>,
  request: typeof fetch,
): Promise<unknown> {
  const { origin, headers } = membershipServer(env);
  const response = await request(new URL('/rest/v1/rpc/' + rpc, origin), {
    method: 'POST',
    headers,
    redirect: 'manual',
    signal: AbortSignal.timeout(2500),
    body: JSON.stringify(payload),
  });
  if (!response.ok) throw new Error('Membership lookup failed.');
  return response.json();
}

export async function readMembership(
  env: Environment,
  ownerId: string,
  timeZone: string,
  firstCaptureAt?: string,
  request: typeof fetch = fetch,
  mode: import('./membership-mode').MembershipMode = 'Production',
): Promise<Membership | null> {
  const membership = decode(
    await membershipRPC(
      env,
      mode === 'Sandbox'
        ? 'followthrough_testflight_membership'
        : 'followthrough_membership',
      {
        p_owner_id: ownerId,
        p_time_zone: timeZone,
        p_first_capture_at: firstCaptureAt ?? null,
      },
      request,
    ),
  );
  if (membership && mode === 'Sandbox') membership.sandbox = true;
  return membership;
}

// Each request group or task uses one opaque key. Supabase serializes
// simultaneous devices and accepts retries even at the end of the allowance.
export async function consumeFreeUse(
  env: Environment,
  ownerId: string,
  timeZone: string,
  feature: 'handoff' | 'ai_capture',
  id: string,
  request: typeof fetch = fetch,
  mode: import('./membership-mode').MembershipMode = 'Production',
): Promise<boolean> {
  const digest = await crypto.subtle.digest(
    'SHA-256',
    new TextEncoder().encode(JSON.stringify([ownerId, feature, id])),
  );
  const result = await membershipRPC(
    env,
    mode === 'Sandbox'
      ? 'followthrough_testflight_membership'
      : 'followthrough_consume_free_use',
    {
      p_owner_id: ownerId,
      p_time_zone: timeZone,
      p_feature: feature,
      p_use_key: Array.from(new Uint8Array(digest), (b) =>
        b.toString(16).padStart(2, '0'),
      ).join(''),
    },
    request,
  );
  if (typeof result !== 'boolean')
    throw new Error('Invalid membership usage response.');
  return result;
}
