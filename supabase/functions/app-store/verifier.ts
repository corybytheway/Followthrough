// Created by Cory McCabe
// The hosted Edge runtime lacks node:crypto X509Certificate.verify and raw.
// Keep Apple's typed validators and bundle / environment checks. Use WebCrypto
// for the certificate chain and ES256 JWS, with the same pinned Apple roots,
// App Store extensions and signed-date policy for historical transactions.
import "npm:reflect-metadata@0.2.2";
import {
  BasicConstraintsExtension,
  KeyUsageFlags,
  KeyUsagesExtension,
  X509Certificate,
} from "npm:@peculiar/x509@3.1.1";
import { decodeProtectedHeader, jwtVerify } from "npm:jose@6.3.1";
import {
  Environment,
  SignedDataVerifier,
  VerificationException,
  VerificationStatus,
} from "npm:@apple/app-store-server-library@4.0.0";
import type { Buffer } from "node:buffer";

const signingOID = "1.2.840.113635.100.6.11.1";
const intermediateOID = "1.2.840.113635.100.6.2.1";

function requireCertificate(value: unknown): asserts value {
  if (!value) {
    throw new VerificationException(VerificationStatus.INVALID_CERTIFICATE);
  }
}
function permitted(cert: X509Certificate, flag: KeyUsageFlags) {
  const keyUsage = cert.getExtension(KeyUsagesExtension);
  return !keyUsage || (keyUsage.usages & flag) === flag;
}

export class EdgeSignedDataVerifier extends SignedDataVerifier {
  private readonly anchors = new Map<string, X509Certificate>();

  constructor(
    trustedRoots: Buffer[],
    online: false,
    store: Environment,
    bundle: string,
    id: number,
  ) {
    if (store !== Environment.PRODUCTION && store !== Environment.SANDBOX) {
      throw new VerificationException(VerificationStatus.INVALID_ENVIRONMENT);
    }
    super(trustedRoots, online, store, bundle, id);
    for (const root of trustedRoots) {
      this.anchors.set(
        root.toString("base64"),
        new X509Certificate(new Uint8Array(root)),
      );
    }
  }

  protected override async verifyJWT<T>(
    jwt: string,
    validator: { validate(obj: unknown): obj is T },
    signedDateExtractor: (payload: T) => Date,
  ): Promise<T> {
    try {
      const header = decodeProtectedHeader(jwt);
      const chain = header.x5c;
      if (
        header.alg !== "ES256" || !Array.isArray(chain) || chain.length !== 3 ||
        !chain.every((c) =>
          typeof c === "string" && c.length > 0 && c.length < 16384
        )
      ) {
        throw new VerificationException(
          VerificationStatus.INVALID_CHAIN_LENGTH,
        );
      }
      // The root from the header must match a configured trust anchor exactly.
      const root = this.anchors.get(chain[2]);
      requireCertificate(root);
      const issuer = new X509Certificate(chain[1]);
      const leaf = new X509Certificate(chain[0]);
      requireCertificate(
        issuer.issuer === root.subject && leaf.issuer === issuer.subject,
      );
      requireCertificate(
        issuer.getExtension(BasicConstraintsExtension)?.ca === true,
      );
      requireCertificate(
        leaf.getExtension(BasicConstraintsExtension)?.ca !== true,
      );
      requireCertificate(
        permitted(issuer, KeyUsageFlags.keyCertSign) &&
          permitted(leaf, KeyUsageFlags.digitalSignature),
      );
      requireCertificate(
        leaf.getExtension(signingOID) && issuer.getExtension(intermediateOID),
      );

      const publicKey = await leaf.publicKey.export({
        name: "ECDSA",
        namedCurve: "P-256",
      }, ["verify"]);
      const { payload } = await jwtVerify(jwt, publicKey, {
        algorithms: ["ES256"],
      });
      if (!validator.validate(payload)) {
        throw new VerificationException(VerificationStatus.FAILURE);
      }
      const date = signedDateExtractor(payload);
      requireCertificate(
        Number.isFinite(date.getTime()) &&
          date.getTime() <= Date.now() + 300_000,
      );
      requireCertificate(date >= root.notBefore && date <= root.notAfter);
      requireCertificate(
        await issuer.verify({ publicKey: root.publicKey, date }),
      );
      requireCertificate(
        await leaf.verify({ publicKey: issuer.publicKey, date }),
      );
      return payload;
    } catch (error) {
      if (error instanceof VerificationException) throw error;
      throw new VerificationException(
        VerificationStatus.VERIFICATION_FAILURE,
        error instanceof Error ? error : undefined,
      );
    }
  }
}
