// Created by Cory McCabe
import { EdgeSignedDataVerifier } from "./verifier.ts";
import { strict as assert } from "node:assert";
import { Buffer } from "node:buffer";
import { sign } from "node:crypto";
import {
  Environment,
  SignedDataVerifier,
} from "npm:@apple/app-store-server-library@4.0.0";
import {
  appId,
  bundle,
  InvalidPurchase,
  purchaseEvent,
  verifyApple,
  verifyInstallation,
} from "./apple.ts";
import { handle } from "./handler.ts";

const now = Date.now();
const monthly = {
  environment: "Sandbox",
  bundleId: bundle,
  productId: bundle + ".pro.monthly",
  type: "Auto-Renewable Subscription",
  subscriptionGroupIdentifier: "22780819",
  inAppOwnershipType: "PURCHASED",
  quantity: 1,
  transactionId: "1112",
  originalTransactionId: "1111",
  signedDate: now,
  purchaseDate: now - 30000,
  expiresDate: now + 86400000,
  appAccountToken: crypto.randomUUID(),
};
const lifetime = {
  ...monthly,
  productId: bundle + ".pro.lifetime",
  type: "Non-Consumable",
  expiresDate: undefined,
  subscriptionGroupIdentifier: undefined,
};

Deno.test("reject wrong application, platform environment, plan, group, ownership and dates", () => {
  for (
    const patch of [
      { bundleId: "another.bundle" },
      { environment: "Production" },
      { productId: "other.monthly" },
      { quantity: 2 },
      { inAppOwnershipType: "FAMILY_SHARED" },
      { subscriptionGroupIdentifier: "1234" },
      { expiresDate: undefined },
      { type: "Non-Consumable" },
      { transactionId: "" },
      { signedDate: now + 600000 },
      { appAccountToken: "not-a-token" },
      { expiresDate: now - 40000 },
      { productId: lifetime.productId },
    ]
  ) {
    assert.throws(
      () => purchaseEvent("Sandbox", { ...monthly, ...patch }),
      InvalidPurchase,
    );
  }
  assert.equal(purchaseEvent("Sandbox", lifetime).expiresAt, null);
  assert.equal(
    purchaseEvent("Sandbox", { ...monthly, productId: bundle + ".pro.annual" })
      .originalId,
    "1111",
  );
  assert.throws(
    () =>
      purchaseEvent("Sandbox", monthly, {
        type: "DID_RENEW",
        signedAt: now,
        renewal: { environment: "Sandbox", originalTransactionId: "999" },
      }),
    InvalidPurchase,
  );
  assert.equal(
    purchaseEvent("Sandbox", monthly, { type: "REFUND", signedAt: now })
      .revokedAt,
    new Date(now).toISOString(),
  );
});

// Generate a throwaway trust chain with the extensions the library checks.
// Only this test's verifier trusts it. Production cannot load test keys.
Deno.test("verify signed transactions, V2 envelope and renewal separately with Apple's library", async () => {
  const cwd = await Deno.makeTempDir();
  try {
    const ssl = async (...args: string[]) => {
      const r = await new Deno.Command("openssl", {
        cwd,
        args,
        stderr: "piped",
      }).output();
      assert.equal(r.success, true, new TextDecoder().decode(r.stderr));
      return Buffer.from(r.stdout);
    };
    const chain: string[] = [];
    let parent = "";
    for (const name of ["root", "issuer", "test"]) {
      const key = name + ".key";
      await ssl(
        "ecparam",
        "-name",
        "prime256v1",
        "-genkey",
        "-noout",
        "-out",
        key,
      );
      await ssl(
        "req",
        "-new",
        "-key",
        key,
        "-out",
        name + ".csr",
        "-subj",
        "/CN=FT Unit Test " + name,
      );
      const ext = name === "issuer"
        ? "1.2.840.113635.100.6.2.1=DER:05:00"
        : name === "test"
        ? "1.2.840.113635.100.6.11.1=DER:05:00"
        : "";
      await Deno.writeTextFile(
        cwd + "/ext",
        "basicConstraints=critical,CA:" + (name === "test" ? "FALSE" : "TRUE") +
          "\n" + ext + "\n",
      );
      await ssl(
        "x509",
        "-req",
        "-in",
        name + ".csr",
        "-days",
        "1",
        "-extfile",
        "ext",
        ...(parent
          ? [
            "-CA",
            parent + ".pem",
            "-CAkey",
            parent + ".key",
            "-CAcreateserial",
          ]
          : ["-signkey", key]),
        "-out",
        name + ".pem",
      );
      chain.unshift(
        (await ssl("x509", "-in", name + ".pem", "-outform", "DER")).toString(
          "base64",
        ),
      );
      parent = name;
    }
    const key = await Deno.readTextFile(cwd + "/test.key");
    const verifier = new EdgeSignedDataVerifier(
      [Buffer.from(chain[2], "base64")],
      false,
      Environment.SANDBOX,
      bundle,
      appId,
    );
    const signed = (
      payload: unknown,
      certs: string[] = chain,
      algorithm = "ES256",
    ) => {
      const encode = (value: unknown) =>
        Buffer.from(JSON.stringify(value)).toString("base64url");
      const msg = encode({ alg: algorithm, x5c: certs }) + "." +
        encode(payload);
      return msg + "." +
        sign("sha256", Buffer.from(msg), { key, dsaEncoding: "ieee-p1363" })
          .toString("base64url");
    };
    const t = Date.now();
    const download = {
      receiptType: "Sandbox",
      bundleId: bundle,
      receiptCreationDate: t,
    };
    assert.equal(
      await verifyInstallation("Sandbox", signed(download), verifier),
      t,
    );
    const restore = signed({ ...lifetime, appTransactionId: "100500" });
    const proof = signed({ ...download, appTransactionId: "100500" });
    assert.equal(
      (await verifyApple("Sandbox", "verify", restore, verifier, proof))?.event,
      "RESTORE_LIFETIME",
    );
    assert.equal(
      (await verifyApple("Sandbox", "verify", restore, verifier))?.event,
      "transaction",
    );
    for (
      const bad of [
        signed(download),
        signed({ ...download, appTransactionId: "222" }),
        "bad",
      ]
    ) {
      await assert.rejects(
        () => verifyApple("Sandbox", "verify", restore, verifier, bad),
        InvalidPurchase,
      );
    }
    for (
      const bad of [
        signed(lifetime),
        signed({ ...monthly, appTransactionId: "100500" }),
        signed({ ...lifetime, appTransactionId: "100500", revocationDate: t }),
      ]
    ) {
      await assert.rejects(
        () => verifyApple("Sandbox", "verify", bad, verifier, proof),
        InvalidPurchase,
      );
    }
    const publicVerifier = new EdgeSignedDataVerifier(
      [Buffer.from(chain[2], "base64")],
      false,
      Environment.PRODUCTION,
      bundle,
      appId,
    );
    const productionApp = {
      ...download,
      receiptType: "Production",
      appAppleId: appId,
    };
    assert.equal(
      await verifyInstallation(
        "Production",
        signed(productionApp),
        publicVerifier,
      ),
      t,
    );
    await assert.rejects(() =>
      verifyInstallation("Production", signed(download), publicVerifier)
    );
    await assert.rejects(() =>
      verifyInstallation("Sandbox", signed(productionApp), verifier)
    );
    for (
      const field of [{ appAppleId: undefined }, { appAppleId: appId + 1 }, {
        bundleId: "other",
      }]
    ) {
      await assert.rejects(() =>
        verifyInstallation(
          "Production",
          signed({ ...productionApp, ...field }),
          publicVerifier,
        )
      );
    }
    // Keep a parity check against the stock Node implementation in local CI.
    const stock = new SignedDataVerifier(
      [Buffer.from(chain[2], "base64")],
      false,
      Environment.SANDBOX,
      bundle,
      appId,
    );
    assert.equal(
      await verifyInstallation("Sandbox", signed(download), stock),
      t,
    );
    for (
      const invalid of [
        signed(download, chain.slice(0, 2)),
        signed(download, [chain[1], chain[0], chain[2]]),
        signed(download, [chain[0], chain[1], chain[1]]),
        signed(download, chain, "ES384"),
      ]
    ) {
      await assert.rejects(
        () => verifyInstallation("Sandbox", invalid, verifier),
        InvalidPurchase,
      );
    }
    for (
      const invalid of [
        { receiptType: "Production" },
        { receiptType: "Xcode" },
        { appAppleId: 22 },
        { bundleId: "unrelated.app" },
        { receiptCreationDate: t + 600_000 },
        { receiptCreationDate: t - 91 * 86_400_000 },
        { receiptCreationDate: undefined },
      ]
    ) {
      await assert.rejects(
        () =>
          verifyInstallation(
            "Sandbox",
            signed({ ...download, ...invalid }),
            verifier,
          ),
        InvalidPurchase,
      );
    }
    await assert.rejects(
      () => verifyInstallation("Sandbox", signed(download)),
      InvalidPurchase,
    );
    const signedTransaction = signed({
      ...monthly,
      signedDate: t,
      expiresDate: t - 5000,
    });
    assert.equal(
      (await verifyApple("Sandbox", "verify", signedTransaction, verifier))
        ?.originalId,
      "1111",
    );
    await assert.rejects(
      () => verifyApple("Sandbox", "verify", signedTransaction),
      InvalidPurchase,
    );
    const changed = signedTransaction.split(".");
    changed[1] = Buffer.from(JSON.stringify(lifetime)).toString("base64url");
    await assert.rejects(
      () => verifyApple("Sandbox", "verify", changed.join("."), verifier),
      InvalidPurchase,
    );
    const grace = t + 3600000;
    const data = {
      environment: "Sandbox",
      bundleId: bundle,
      status: 4,
      signedTransactionInfo: signedTransaction,
      signedRenewalInfo: signed({
        originalTransactionId: "1111",
        signedDate: t,
        environment: "Sandbox",
        gracePeriodExpiresDate: grace,
      }),
    };
    const envelope = {
      version: "2.0",
      notificationType: "DID_FAIL_TO_RENEW",
      signedDate: t,
      data,
    };
    const verified = await verifyApple(
      "Sandbox",
      "notifications",
      signed(envelope),
      verifier,
    );
    assert.equal(verified?.graceUntil, new Date(grace).toISOString());
    const production = new EdgeSignedDataVerifier(
      [Buffer.from(chain[2], "base64")],
      false,
      Environment.PRODUCTION,
      bundle,
      appId,
    );
    const prod = {
      bundleId: bundle,
      environment: "Production",
      signedTransactionInfo: signed({
        ...lifetime,
        environment: "Production",
        signedDate: t,
      }),
    };
    const payment = { ...envelope, notificationType: "ONE_TIME_CHARGE" };
    const charge = await verifyApple(
      "Production",
      "notifications",
      signed({ ...payment, data: { ...prod, appAppleId: appId } }),
      production,
    );
    assert.equal(charge?.productId, lifetime.productId);
    await assert.rejects(
      () =>
        verifyApple(
          "Production",
          "notifications",
          signed({ ...payment, data: prod }),
          production,
        ),
      InvalidPurchase,
    );
    await assert.rejects(
      () => verifyApple("Production", "verify", signedTransaction, production),
      InvalidPurchase,
    );
    for (
      const patch of [{ signedRenewalInfo: "x.y.z" }, {
        signedTransactionInfo: changed.join("."),
      }, { appAppleId: 1 }]
    ) {
      await assert.rejects(
        () =>
          verifyApple(
            "Sandbox",
            "notifications",
            signed({ ...envelope, data: { ...data, ...patch } }),
            verifier,
          ),
        InvalidPurchase,
      );
    }
    assert.equal(
      await verifyApple(
        "Sandbox",
        "notifications",
        signed({ ...envelope, notificationType: "TEST" }),
        verifier,
      ),
      null,
    );
  } finally {
    await Deno.remove(cwd, { recursive: true });
  }
});

Deno.test("service verification is private, public callbacks trust signed Apple data only", async () => {
  const config = { url: "https://example.supabase.co", keys: ["server-key"] };
  const req = (path: string, data: unknown, key = "") =>
    new Request("https://example.test/functions/v1/app-store/" + path, {
      method: "POST",
      headers: { "content-type": "application/json", apikey: key },
      body: JSON.stringify(data),
    });
  const verify = "verify/sandbox", notify = "notifications/sandbox";
  const body = {
    signedTransaction: "fake.jws.here",
    ownerId: "member",
    environment: "Production",
    plan: "lifetime",
  };
  assert.equal((await handle(req(verify, body), config)).status, 401);
  assert.equal((await handle(req("app/sandbox", body), config)).status, 401);
  assert.equal(
    (await handle(req("app/production", body), config)).status,
    401,
  );
  assert.equal(
    (await handle(req("app/production", body, "server-key"), config)).status,
    400,
  );
  assert.equal(
    (await handle(
      req(
        "app/sandbox",
        { ...body, signedAppTransaction: "fake.jws.here" },
        "server-key",
      ),
      config,
    )).status,
    400,
  );
  assert.equal(
    (await handle(req(verify, body, "server-key"), config)).status,
    400,
  );
  assert.equal(
    (await handle(req(notify, { signedPayload: "fake.jws.here" }), config))
      .status,
    400,
  );
  assert.equal(
    (await handle(req("verify/xcode", body, "server-key"), config)).status,
    404,
  );
  const event = purchaseEvent("Sandbox", monthly);
  let sent: unknown;
  const rpc = ((_: unknown, options: RequestInit) => {
    sent = JSON.parse(String(options.body));
    return Promise.resolve(Response.json({ status: "recorded" }));
  }) as typeof fetch;
  const mock = () => Promise.resolve(event);
  assert.equal(
    (await handle(req(notify, body), config, rpc, mock)).status,
    200,
  );
  assert.deepEqual(sent, { p_owner_id: null, p_event: event });
  assert.equal(
    (await handle(req(verify, body, "server-key"), config, rpc, mock)).status,
    200,
  );
  assert.deepEqual(sent, { p_owner_id: "member", p_event: event });
  const failed =
    (() =>
      Promise.resolve(new Response(null, { status: 500 }))) as typeof fetch;
  assert.equal(
    (await handle(req(notify, body), config, failed, mock)).status,
    503,
  );
});
