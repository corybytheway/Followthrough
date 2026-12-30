// Created by Cory McCabe
import { membershipRPC, membershipServer } from './membership';
import { InputError } from './validation';

import {
  enrollTester,
  membershipMode,
  testingEnabled,
  type MembershipFlags,
} from './membership-mode';

type Environment = Parameters<typeof membershipServer>[0] & MembershipFlags;

function unavailable(): never {
  throw Object.assign(
    new InputError('Purchases are unavailable. Please try again later.'),
    { status: 503 },
  );
}

// ownerId is resolved by requireOwner. The app cannot choose the owner,
// Apple environment, plan, price, access dates or inventory count.
export async function purchaseRequest(
  env: Environment,
  ownerId: string,
  input: Record<string, unknown>,
  request: typeof fetch = fetch,
) {
  const store = env.FT_APP_STORE_ENVIRONMENT;
  if (store !== 'Sandbox' && store !== 'Production') unavailable();
  // A build can refuse a mismatched deployment, never select another pool.
  if (
    input.expectedEnvironment !== undefined &&
    input.expectedEnvironment !== store
  )
    unavailable();
  if (store === 'Production' && env.FT_MEMBERSHIP_ENABLED !== 'true')
    unavailable();
  const { action, attemptId, signedTransaction, signedAppTransaction } = input;
  if (action === 'testflight') {
    if (!testingEnabled(env) || input.expectedEnvironment !== 'Sandbox')
      unavailable();
    if (
      typeof signedAppTransaction !== 'string' ||
      signedAppTransaction.length > 96_000 ||
      !/^[\w-]+\.[\w-]+\.[\w-]+$/.test(signedAppTransaction)
    )
      throw new InputError('Provide a signed sandbox app transaction.');
    const { origin, headers } = membershipServer(env);
    const response = await request(
      new URL('/functions/v1/app-store/app/sandbox', origin),
      {
        method: 'POST',
        headers,
        redirect: 'error',
        signal: AbortSignal.timeout(10_000),
        body: JSON.stringify({ ownerId, signedAppTransaction }),
      },
    ).catch(unavailable);
    if (response.status === 400)
      throw new InputError('Could not verify this sandbox installation.');
    if (!response.ok) unavailable();
    const proof = (await response.json()) as {
      status?: string;
      issuedAt?: number;
    };
    if (proof.status !== 'verified' || typeof proof.issuedAt !== 'number')
      unavailable();
    if (
      !(await enrollTester(env, ownerId, signedAppTransaction, proof.issuedAt))
    )
      throw Object.assign(
        new InputError(
          'Reconnect the Followthrough account used for this test.',
        ),
        { status: 409 },
      );
    return { status: 'verified', environment: store };
  }
  if (action === 'verify') {
    if (
      typeof signedTransaction !== 'string' ||
      signedTransaction.length > 96_000 ||
      !/^[\w-]+\.[\w-]+\.[\w-]+$/.test(signedTransaction)
    )
      throw new InputError('Provide a signed Apple transaction.');
    const { origin, headers } = membershipServer(env);
    const url = new URL(
      '/functions/v1/app-store/verify/' + store.toLowerCase(),
      origin,
    );
    const result = await request(url, {
      method: 'POST',
      headers,
      redirect: 'error',
      signal: AbortSignal.timeout(10_000),
      body: JSON.stringify({ ownerId, signedTransaction }),
    }).catch(unavailable);
    if (result.status === 400)
      throw new InputError('Apple could not verify this purchase.');
    if (!result.ok && result.status !== 409) unavailable();
    const { status } = (await result.json()) as { status?: string };
    if (
      result.status === 409 &&
      (status === 'account_mismatch' || status === 'review')
    ) {
      throw Object.assign(
        new InputError(
          status === 'account_mismatch'
            ? 'Sign in to the Followthrough account used for this purchase.'
            : 'Your payment needs review. Please contact support before purchasing again.',
        ),
        { status: 409, code: status },
      );
    }
    if (
      !result.ok ||
      !['recorded', 'duplicate', 'stale'].includes(status ?? '')
    )
      unavailable();
    // This acknowledges delivery only. Refresh membership to determine access.
    return { status, environment: store };
  }
  if (
    action !== 'offer' &&
    action !== 'reserve' &&
    action !== 'begin' &&
    action !== 'cancel'
  )
    throw new InputError('Unknown purchase action.');
  if (
    action !== 'offer' &&
    (typeof attemptId !== 'string' ||
      !/^[a-f\d]{8}-[a-f\d]{4}-4[a-f\d]{3}-[89ab][a-f\d]{3}-[a-f\d]{12}$/i.test(
        attemptId,
      ))
  )
    throw new InputError('Provide a unique checkout attempt ID.');
  // A signed transaction can always be delivered. Never open a sandbox
  // payment sheet until this workspace can actually use the test purchase.
  if (
    testingEnabled(env) &&
    action !== 'cancel' &&
    (await membershipMode(env, ownerId)) !== 'Sandbox'
  )
    unavailable();
  const reply = await membershipRPC(
    env,
    'followthrough_apple_checkout',
    {
      p_owner_id: ownerId,
      p_environment: store,
      p_action: action,
      p_attempt_id: action === 'offer' ? null : (attemptId as string),
    },
    request,
  ).catch(unavailable);
  if (!reply || typeof reply !== 'object' || !('status' in reply))
    unavailable();
  return { ...reply, environment: store };
}
