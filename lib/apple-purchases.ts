// Created by Cory McCabe
import { bindInstallation, currentSession, sessionStore, storeAllowed } from './native-store';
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
  const { action, attemptId, signedTransaction, signedAppTransaction } = input;
  const dual = env.FT_APP_STORE_ENVIRONMENT === 'Dual';
  const installation = action === 'testflight' || action === 'installation';
  // A signed installation selects the pool for this native session. Pending
  // payments can be delivered independently, but the matching Apple verifier
  // has to validate every transaction before it can change either projection.
  const signedProof = installation || action === 'verify';
  const store = dual
    ? (signedProof ? input.expectedEnvironment : sessionStore(env, ownerId))
    : env.FT_APP_STORE_ENVIRONMENT;
  if (store !== 'Sandbox' && store !== 'Production') unavailable();
  if (dual && !currentSession(ownerId)) unavailable();
  if ((dual || store === 'Production') && !storeAllowed(env, store)) unavailable();
  if ((dual || input.expectedEnvironment !== undefined) && input.expectedEnvironment !== store)
    unavailable();
  if (installation) {
    if ((action === 'testflight' ? 'Sandbox' : 'Production') !== store ||
        input.expectedEnvironment !== store || !storeAllowed(env, store)) unavailable();
    if (
      typeof signedAppTransaction !== 'string' ||
      signedAppTransaction.length > 96_000 ||
      !/^[\w-]+\.[\w-]+\.[\w-]+$/.test(signedAppTransaction)
    )
      throw new InputError('Provide a signed Apple app transaction.');
    const { origin, headers } = membershipServer(env);
    const response = await request(
      new URL('/functions/v1/app-store/app/' + store.toLowerCase(), origin),
      {
        method: 'POST',
        headers,
        redirect: 'error',
        signal: AbortSignal.timeout(10_000),
        body: JSON.stringify({ ownerId, signedAppTransaction }),
      },
    ).catch(unavailable);
    if (response.status === 400)
      throw new InputError('Could not verify this installation.');
    if (!response.ok) unavailable();
    const proof = (await response.json()) as {
      status?: string;
      issuedAt?: number;
    };
    if (proof.status !== 'verified' || typeof proof.issuedAt !== 'number')
      unavailable();
    if (
      store === 'Sandbox' &&
      !(await enrollTester(env, ownerId, signedAppTransaction, proof.issuedAt))
    )
      throw Object.assign(
        new InputError(
          'Reconnect the Followthrough account used for this test.',
        ),
        { status: 409 },
      );
    if ((dual || currentSession(ownerId)) &&
        !(await bindInstallation(env, ownerId, store, proof.issuedAt))) unavailable();
    return { status: 'verified', environment: store };
  }
  const restoring = action === 'restoreLifetime';
  if (restoring || action === 'verify') {
    if (restoring) {
      if (sessionStore(env, ownerId) !== store) unavailable();
      if (typeof signedAppTransaction !== 'string' || signedAppTransaction.length > 96_000 ||
          !/^[\w-]+\.[\w-]+\.[\w-]+$/.test(signedAppTransaction))
        throw new InputError('Provide a signed Apple app transaction.');
    }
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
      body: JSON.stringify({ ownerId, signedTransaction,
        ...(restoring ? { restoreLifetime: true, signedAppTransaction } : {}),
      }),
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
    store === 'Sandbox' && testingEnabled(env) &&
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
