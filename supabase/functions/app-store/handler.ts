// Created by Cory McCabe
import { timingSafeEqual } from "node:crypto";
import { InvalidPurchase, verifyApple, verifyInstallation } from "./apple.ts";

type Settings = {
  url: string;
  keys: string[];
};
function response(status: number, result: string) {
  return Response.json({ status: result }, {
    status,
    headers: { "Cache-Control": "no-store" },
  });
}
function serverKey(request: Request, keys: string[]) {
  const encoder = new TextEncoder();
  const provided = encoder.encode(request.headers.get("apikey") ?? "");
  return keys.some((key) => {
    const expected = encoder.encode(key);
    return expected.length > 0 && expected.length === provided.length &&
      timingSafeEqual(expected, provided);
  });
}

// Limit chunked requests too. A server notification contains nested JWSs.
async function body(request: Request) {
  if (!request.body) throw new InvalidPurchase();
  const reader = request.body.getReader();
  const decoder = new TextDecoder();
  let bytes = 0, text = "";
  for (;;) {
    const { value, done } = await reader.read();
    if (done) break;
    bytes += value.length;
    if (bytes > 100000) {
      await reader.cancel();
      throw new InvalidPurchase();
    }
    text += decoder.decode(value, { stream: true });
  }
  try {
    const data = JSON.parse(text + decoder.decode());
    if (!data || typeof data !== "object" || Array.isArray(data)) {
      throw new InvalidPurchase();
    }
    return data as Record<string, unknown>;
  } catch {
    throw new InvalidPurchase();
  }
}

export async function handle(
  request: Request,
  settings: Settings,
  call: typeof fetch = fetch,
  verify = verifyApple,
) {
  if (request.method !== "POST") return response(405, "method_not_allowed");
  const route = new URL(request.url).pathname.match(
    /\/app-store\/(verify|notifications|app)\/(production|sandbox)$/,
  );
  if (!route) return response(404, "unknown_route");
  const service = route[1] !== "notifications";
  if (service && !serverKey(request, settings.keys)) {
    return response(401, "unauthorized");
  }
  if (
    !request.headers.get("content-type")?.toLowerCase().includes(
      "application/json",
    )
  ) {
    return response(415, "invalid_format");
  }
  try {
    const data = await body(request);
    const owner = service ? data.ownerId : null;
    if (
      service && (typeof owner !== "string" || !owner || owner.length > 512)
    ) {
      throw new InvalidPurchase();
    }
    if (route[1] === "app") {
      const issuedAt = await verifyInstallation(
        route[2] === "production" ? "Production" : "Sandbox",
        data.signedAppTransaction,
      );
      return Response.json({ status: "verified", issuedAt }, {
        headers: { "Cache-Control": "no-store" },
      });
    }
    const event = await verify(
      route[2] === "production" ? "Production" : "Sandbox",
      service ? "verify" : "notifications",
      service ? data.signedTransaction : data.signedPayload,
      undefined,
      service && data.restoreLifetime === true
        ? data.signedAppTransaction ?? null
        : undefined,
    );
    if (!event) return response(200, "acknowledged");
    const key = settings.keys[0];
    if (!key || !settings.url) return response(503, "unavailable");
    const headers = new Headers({
      apikey: key,
      "content-type": "application/json",
    });
    if (key.startsWith("eyJ")) headers.set("authorization", "Bearer " + key);
    const result = await call(
      new URL("/rest/v1/rpc/followthrough_apply_apple", settings.url),
      {
        method: "POST",
        headers,
        body: JSON.stringify({ p_owner_id: owner, p_event: event }),
        redirect: "error",
        signal: AbortSignal.timeout(5000),
      },
    );
    if (!result.ok) return response(503, "retry");
    const { status } = await result.json();
    if (
      !["account_mismatch", "review", "duplicate", "stale", "recorded"]
        .includes(status)
    ) return response(503, "retry");
    if (status === "review") {
      console.warn("Apple purchase needs reconciliation", event.environment);
    }
    // Acknowledge only after a verified event is committed or queued. Never
    // expose account status to public callers or tell a device to finish early.
    if (!service) return response(200, "acknowledged");
    return response(
      status === "account_mismatch" || status === "review" ? 409 : 200,
      status,
    );
  } catch (error) {
    if (error instanceof InvalidPurchase) {
      return response(400, "invalid_purchase");
    }
    console.error("Apple purchase verification unavailable");
    return response(503, "retry");
  }
}
