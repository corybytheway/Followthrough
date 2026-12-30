// Created by Cory McCabe
import { EdgeSignedDataVerifier } from "./verifier.ts";
import { Buffer } from "node:buffer";
import {
  Environment,
  type JWSRenewalInfoDecodedPayload,
  type JWSTransactionDecodedPayload,
  SignedDataVerifier,
  VerificationException,
  VerificationStatus,
} from "npm:@apple/app-store-server-library@4.0.0";
import { roots } from "./roots.ts";

export const bundle = "com.ethos.followthrough";
export const appId = 6823012880;
export type Store = "Sandbox" | "Production";
const subscriptions = new Set([
  bundle + ".pro.monthly",
  bundle + ".pro.annual",
]);
const verifiers = new Map<Store, SignedDataVerifier>();

export class InvalidPurchase extends Error {}

export function appleVerifier(store: Store) {
  let verifier = verifiers.get(store);
  if (!verifier) {
    // Use signed-date validation for historical restores and delayed delivery.
    // Only Apple trust anchors, never a root from the request. No Xcode mode.
    verifier = new EdgeSignedDataVerifier(
      roots.map((root) => Buffer.from(root, "base64")),
      false,
      store === "Production" ? Environment.PRODUCTION : Environment.SANDBOX,
      bundle,
      appId,
    );
    verifiers.set(store, verifier);
  }
  return verifier;
}

function requireValid(ok: unknown): asserts ok {
  if (!ok) throw new InvalidPurchase();
}

function date(ms: number | undefined) {
  requireValid(
    typeof ms === "number" && Number.isSafeInteger(ms) && ms > 0 &&
      ms < 8640000000000000,
  );
  return new Date(ms).toISOString();
}

function transactionId(id?: string) {
  requireValid(typeof id === "string" && /^\d{1,40}$/.test(id));
  return id;
}

export function purchaseEvent(
  store: Store,
  tx: JWSTransactionDecodedPayload,
  notification?: {
    type: string;
    signedAt: number;
    status?: number;
    renewal?: JWSRenewalInfoDecodedPayload;
  },
) {
  requireValid(tx.bundleId === bundle && tx.environment === store);
  requireValid(tx.inAppOwnershipType === "PURCHASED" && tx.quantity === 1);
  const lifetime = tx.productId === bundle + ".pro.lifetime";
  requireValid(
    lifetime ||
      (typeof tx.productId === "string" && subscriptions.has(tx.productId)),
  );
  requireValid(
    lifetime
      ? tx.type === "Non-Consumable" && tx.expiresDate == null
      : tx.type === "Auto-Renewable Subscription" &&
        tx.subscriptionGroupIdentifier === "22780819" &&
        tx.expiresDate != null && tx.purchaseDate != null &&
        tx.expiresDate > tx.purchaseDate,
  );
  requireValid(
    tx.appAccountToken == null ||
      /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(tx.appAccountToken),
  );
  const renewal = notification?.renewal;
  if (renewal) {
    requireValid(
      !lifetime && renewal.environment === store &&
        renewal.originalTransactionId === tx.originalTransactionId,
    );
    if (renewal.appAccountToken && tx.appAccountToken) {
      requireValid(
        renewal.appAccountToken.toLowerCase() ===
          tx.appAccountToken.toLowerCase(),
      );
    }
  }
  const event = notification?.type ?? "transaction";
  const signed = notification?.signedAt ?? tx.signedDate;
  requireValid(
    signed != null && signed <= Date.now() + 300_000 && tx.signedDate != null &&
      tx.signedDate <= signed + 300_000 && tx.purchaseDate != null &&
      tx.purchaseDate <= signed + 300_000,
  );
  const revokedAt = tx.revocationDate ??
    (tx.isUpgraded || event === "REFUND" || event === "REVOKE" ||
        notification?.status === 5
      ? signed
      : null);
  const grace = !revokedAt && notification?.status === 4
    ? renewal?.gracePeriodExpiresDate
    : null;
  if (notification?.status === 4 && !revokedAt) {
    requireValid(
      grace != null && tx.expiresDate != null && grace > tx.expiresDate,
    );
  }
  return {
    environment: store,
    event,
    originalId: transactionId(tx.originalTransactionId),
    transactionId: transactionId(tx.transactionId),
    productId: tx.productId,
    appAccountToken: tx.appAccountToken ?? null,
    purchasedAt: date(tx.purchaseDate),
    signedAt: date(signed),
    expiresAt: lifetime ? null : date(tx.expiresDate),
    graceUntil: grace == null ? null : date(grace),
    revokedAt: revokedAt == null ? null : date(revokedAt),
  };
}

function jws(s: unknown): string {
  requireValid(
    typeof s === "string" && s.length <= 96000 &&
      /^[\w-]+\.[\w-]+\.[\w-]+$/.test(s),
  );
  return s;
}

export async function verifyApple(
  store: Store,
  type: "verify" | "notifications",
  signed: unknown,
  verifier = appleVerifier(store),
  restoreProof?: unknown,
) {
  try {
    if (type === "verify") {
      const tx = await verifier.verifyAndDecodeTransaction(jws(signed));
      const event = purchaseEvent(store, tx);
      if (restoreProof !== undefined) {
        requireValid(
          event.productId === bundle + ".pro.lifetime" &&
            event.revokedAt === null && !!tx.appTransactionId,
        );
        await verifyInstallation(
          store,
          restoreProof,
          verifier,
          tx.appTransactionId,
        );
        return { ...event, event: "RESTORE_LIFETIME" };
      }
      return event;
    }
    const envelope = await verifier.verifyAndDecodeNotification(jws(signed));
    const data = envelope.data;
    requireValid(
      envelope.version === "2.0" && envelope.notificationType &&
        envelope.signedDate,
    );
    // TEST and summary events have no transaction or entitlement to apply.
    if (envelope.notificationType === "TEST" || !data?.signedTransactionInfo) {
      return null;
    }
    // Apple omits appAppleId in Sandbox. Production always requires it.
    requireValid(
      data.bundleId === bundle && data.environment === store &&
        (data.appAppleId === appId ||
          (store === "Sandbox" && data.appAppleId == null)),
    );
    const tx = await verifier.verifyAndDecodeTransaction(
      jws(data.signedTransactionInfo),
    );
    const renewal = data.signedRenewalInfo
      ? await verifier.verifyAndDecodeRenewalInfo(jws(data.signedRenewalInfo))
      : undefined;
    return purchaseEvent(store, tx, {
      type: envelope.notificationType,
      signedAt: envelope.signedDate,
      status: data.status,
      renewal,
    });
  } catch (error) {
    if (
      error instanceof VerificationException &&
      error.status !== VerificationStatus.RETRYABLE_VERIFICATION_FAILURE
    ) {
      throw new InvalidPurchase();
    }
    throw error;
  }
}

// A verified app download admits a workspace to the sandbox experience only.
// It is never evidence of a subscription or a Lifetime purchase.
function verifierFailure(error: VerificationException) {
  const cause = error.cause;
  const status = VerificationStatus[error.status] ?? "verification failure";
  const stages = [
    "verifyCertificateChainWithoutCaching",
    "checkDates",
    "verifyCertificateChain",
    "verifyJWT",
  ];
  const stage = stages.find((s) => error.stack?.includes(s)) ?? "application";
  if (!cause) return status + " " + stage;
  // Never log exception text. The runtime may include input in that text.
  const label = [
    "Not implemented",
    "not implemented",
    "Unsupported",
    "invalid signature",
    "invalid algorithm",
    "invalid token",
    "invalid key",
    "not a function",
    "publicKey",
    "X509",
    "is not defined",
    "not supported",
    "invalid certificate",
    "crypto",
    "Cannot read properties",
  ].find((s) => cause.message?.includes(s));
  const known = [
    "TypeError",
    "Error",
    "JsonWebTokenError",
    "DOMException",
    "ReferenceError",
    "RangeError",
    "NotSupportedError",
    "SyntaxError",
    "NotImplemented",
    "NotImplementedError",
  ];
  const location = stages.find((s) => cause.stack?.includes(s)) ?? stage;
  return [
    status,
    location,
    known.includes(cause.name) ? cause.name : "other",
    label ?? "unclassified",
  ].join(" ");
}

function rejectInstallation(reason: string): never {
  // Authentication has already run. Log only fixed failure classes so support
  // can diagnose rejected installations without receipts or account data.
  console.warn("FT store admission: " + reason);
  throw new InvalidPurchase();
}

export async function verifyInstallation(
  store: Store,
  signed: unknown,
  verifier = appleVerifier(store),
  expectedAppTransaction?: string,
) {
  try {
    const app = await verifier.verifyAndDecodeAppTransaction(jws(signed));
    const now = Date.now();
    if (
      expectedAppTransaction !== undefined &&
      app.appTransactionId !== expectedAppTransaction
    ) {
      rejectInstallation("different Apple account");
    }
    if (app.bundleId !== bundle || app.receiptType !== store) {
      rejectInstallation("wrong app or environment");
    }
    if (
      (store === "Production" || app.appAppleId != null) &&
      app.appAppleId !== appId
    ) {
      rejectInstallation("wrong Apple app ID");
    }
    if (
      app.receiptCreationDate == null ||
      app.receiptCreationDate <= 0 ||
      !Number.isSafeInteger(app.receiptCreationDate)
    ) rejectInstallation("missing receipt date");
    if (app.receiptCreationDate > now + 300_000) {
      rejectInstallation("future receipt");
    }
    if (
      store === "Sandbox" && app.receiptCreationDate <= now - 90 * 86400_000
    ) {
      rejectInstallation("expired receipt");
    }
    return app.receiptCreationDate;
  } catch (error) {
    if (
      error instanceof VerificationException &&
      error.status !== VerificationStatus.RETRYABLE_VERIFICATION_FAILURE
    ) rejectInstallation(verifierFailure(error));
    throw error;
  }
}
