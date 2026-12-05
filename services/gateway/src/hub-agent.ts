import {
  buildEnrollmentRequest,
  generateHubIdentity,
  publicKeyFingerprint,
  verifyDeviceCredential,
  type Attestation,
  type DeviceCredential,
  type HubIdentity,
} from "@supreme/hub-identity";
import { createPrivateKey, createPublicKey } from "node:crypto";
import { SecretDurabilityError, assertSecretPermissions, type SecretStore, type WriteReceipt } from "./secrets.js";

/**
 * Hub Agent — the hub side of zero-touch provisioning (ADR 0008, blueprint §3). On first boot
 * the hub generates its cryptographic identity, enrolls with the cloud Hub Registry, and
 * stores the issued device credential. All of this is OPTIONAL and NON-FATAL: if the cloud is
 * unreachable, the hub keeps running fully locally (invariant I1) and retries enrollment later.
 *
 * The agent never blocks boot and never holds plaintext anywhere but the sealed secrets store.
 */

const IDENTITY_SECRET = "hub_identity";
const CREDENTIAL_SECRET = "hub_credential";

interface StoredCredential {
  credential: DeviceCredential;
  caPublicKey: string;
  brokerEndpoint: string;
  renewBeforeMs: number;
  /** Real X.509 mTLS material issued by the registry (when a PKI CA is configured). */
  deviceCert?: string;
  deviceKey?: string;
  mtlsCaCert?: string;
  mtlsEndpoint?: string;
}

/** The X.509 material the hub uses to dial the broker's mTLS listener. */
export interface MtlsMaterial {
  deviceCert: string;
  deviceKey: string;
  /** CA cert (PEM) to verify the broker's server cert. */
  caCert: string;
  /** Broker mTLS listener as host:port. */
  endpoint: string;
}

function mtlsOf(s: StoredCredential | null | undefined): MtlsMaterial | null {
  if (s?.deviceCert && s.deviceKey && s.mtlsCaCert && s.mtlsEndpoint) {
    return { deviceCert: s.deviceCert, deviceKey: s.deviceKey, caCert: s.mtlsCaCert, endpoint: s.mtlsEndpoint };
  }
  return null;
}

/**
 * The stored Hub identity exists but cannot be trusted (§ F2/F3 Phase 1). The Hub identity is the
 * root of trust: regenerating it would strand every paired Mobile and the cloud registry entry,
 * so this is fatal and the file is left exactly as found.
 */
export class HubIdentityFaultError extends Error {
  readonly code = "hub_identity_fault";
  constructor(readonly reason: string) {
    super(
      `Hub identity is present but unusable (${reason}). Refusing to start: the identity was NOT regenerated and ` +
        `the "${IDENTITY_SECRET}" secret was left untouched. Restore it from a backup, or — only if the Hub is ` +
        `meant to become a new, unrelated Hub that every phone must re-verify — move that file aside and restart.`,
    );
    this.name = "HubIdentityFaultError";
  }
}

/** Why a stored identity can't be used, or null if it is sound. Never echoes key material. */
function identityFault(parsed: unknown): string | null {
  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) return "not a JSON object";
  const p = parsed as Record<string, unknown>;
  if (typeof p.hubUuid !== "string" || p.hubUuid.length === 0 || p.hubUuid.length > 200 || /[\s]/.test(p.hubUuid)) {
    return "hubUuid is missing or malformed";
  }
  if (typeof p.publicKey !== "string" || typeof p.privateKey !== "string") return "key fields are missing";
  try {
    const priv = createPrivateKey(p.privateKey);
    if (priv.asymmetricKeyType !== "ed25519") return "private key is not Ed25519";
    const pub = createPublicKey(p.publicKey);
    if (pub.asymmetricKeyType !== "ed25519") return "public key is not Ed25519";
    const derived = createPublicKey(priv).export({ type: "spki", format: "der" });
    if (!derived.equals(pub.export({ type: "spki", format: "der" }))) return "public key does not match the private key";
  } catch {
    return "a key could not be parsed";
  }
  return null;
}

/**
 * The Hub's continuity ANCHOR: the PUBLIC facts of the identity (hubUuid + fingerprint — no key material), recorded in the
 * secrets directory the first time an identity exists and checked on every boot. It is the guard against a commissioned Hub
 * silently becoming a different Hub: a regenerated identity strands every paired phone and the cloud registry entry.
 *
 * It deliberately lives with the secrets (so it travels with backups and migration) and NOT in the database: restoring an
 * older or blank database cannot reset it. (A DB-side pin can be added as a second witness; this guard never depends on one.)
 */
const ANCHOR_SECRET = "hub_identity_anchor";
interface IdentityAnchor { v: 1; hubUuid: string; fingerprint: string; createdAt: string }

/** The Hub identity is missing, replaced, or its anchor is unreadable. Fatal at startup; nothing is generated, rewritten or deleted. */
export class IdentityContinuityError extends Error {
  readonly code = "hub_identity_continuity";
  constructor(readonly reason: "identity_missing" | "identity_changed" | "anchor_corrupt", detail: string) {
    super(
      `${detail} Refusing to start: a Hub identity is never regenerated or replaced silently, because every paired phone and the cloud registry are ` +
        `bound to it. Nothing was changed. Restore the original "${IDENTITY_SECRET}" from a backup. Only if this Hub is meant to become a NEW, unrelated Hub ` +
        `(every phone must be re-paired and re-verified): for a missing identity remove "${ANCHOR_SECRET}" too; for a replaced identity restart once with ` +
        `SUPREME_ACCEPT_IDENTITY_FINGERPRINT=<the new fingerprint shown above>.`,
    );
    this.name = "IdentityContinuityError";
  }
}

function readAnchor(store: SecretStore): IdentityAnchor | null {
  assertSecretPermissions(store, ANCHOR_SECRET, "private");
  const raw = store.get(ANCHOR_SECRET);
  if (raw === null) return null;                       // genuinely absent — NOT the same as empty or unparseable
  let v: unknown;
  try { v = JSON.parse(raw); } catch { throw new IdentityContinuityError("anchor_corrupt", `The identity continuity anchor ("${ANCHOR_SECRET}") is not valid JSON.`); }
  const a = v as Partial<IdentityAnchor> | null;
  if (!a || typeof a !== "object" || Array.isArray(a) || a.v !== 1 || typeof a.hubUuid !== "string" || typeof a.fingerprint !== "string" || typeof a.createdAt !== "string") {
    throw new IdentityContinuityError("anchor_corrupt", `The identity continuity anchor ("${ANCHOR_SECRET}") has an unexpected shape.`);
  }
  return a as IdentityAnchor;
}

function writeAnchor(store: SecretStore, identity: HubIdentity, nowMs: number): void {
  const anchor: IdentityAnchor = { v: 1, hubUuid: identity.hubUuid, fingerprint: publicKeyFingerprint(identity.publicKey), createdAt: new Date(nowMs).toISOString() };
  store.set(ANCHOR_SECRET, JSON.stringify(anchor));
}

/** How a Hub identity came to be, and — only when it was just created — whether its creation is known to be durable. */
export interface LoadedHubIdentity {
  identity: HubIdentity;
  origin: "created" | "existing";
  /**
   * created: `durable` (file + directory fsynced), `unconfirmed` (stored, but the filesystem cannot confirm the directory
   * sync — a crash could still lose it), `volatile` (an in-memory store: dev/tests only). existing: `not-applicable`.
   */
  durability: "durable" | "unconfirmed" | "volatile" | "not-applicable";
  /** created: anchor written with the new identity. verified: matched. recorded: an identity that pre-dates the guard got its anchor. accepted-change: an explicit, fingerprint-confirmed change. */
  anchor: "created" | "verified" | "recorded" | "accepted-change";
}

/**
 * Load the Hub identity from the secrets store. A genuinely ABSENT secret is a first boot: generate and persist one —
 * but ONLY if no continuity anchor says a commissioned identity already existed (then {@link IdentityContinuityError}).
 * A secret that is present but unusable throws {@link HubIdentityFaultError}; one that is valid but is not the anchored
 * identity throws {@link IdentityContinuityError}. Neither is ever overwritten. A first boot whose durability step REALLY
 * failed removes the file it just created and throws, so the Hub never runs on a root key that a crash could silently replace.
 */
export function loadOrCreateHubIdentityDetailed(store: SecretStore, nowMs: number = Date.now()): LoadedHubIdentity {
  // Abandoned temp files from an interrupted write hold a copy of a never-activated secret: clear them first. Never fatal.
  try {
    const swept = store.sweepStaleTemps?.();
    if (swept && swept.removed.length > 0) console.warn(`[secrets] removed ${swept.removed.length} abandoned temp file(s): ${swept.removed.join(", ")}`);
  } catch { /* cleanup must never block boot */ }
  assertSecretPermissions(store, IDENTITY_SECRET, "identity"); // fail closed on an exposed / non-regular file; migrate a legacy foreign-owned one
  const anchor = readAnchor(store);                            // throws on a corrupt anchor: never read as "absent"
  const raw = store.get(IDENTITY_SECRET);
  if (raw === null) {
    if (anchor) {
      throw new IdentityContinuityError(
        "identity_missing",
        `The Hub identity file ("${IDENTITY_SECRET}") is missing, but this Hub was commissioned with identity ${anchor.hubUuid} (fingerprint ${anchor.fingerprint}, recorded ${anchor.createdAt}).`,
      );
    }
    const identity = generateHubIdentity(nowMs);
    let receipt: WriteReceipt | void;
    try {
      receipt = store.set(IDENTITY_SECRET, JSON.stringify(identity));
    } catch (err) {
      if (err instanceof SecretDurabilityError && err.committed) {
        // The file exists but is not durable. Nothing has used this identity yet, so remove it: the next boot
        // starts clean instead of finding a possibly-vanishing root key.
        try { store.remove?.(IDENTITY_SECRET); } catch { /* the thrown error already tells the installer */ }
      }
      throw err;
    }
    const durability: LoadedHubIdentity["durability"] = receipt ? (receipt.durable ? "durable" : "unconfirmed") : "volatile";
    if (durability === "unconfirmed") {
      console.error(
        `[identity] a NEW Hub identity was created but is NOT confirmed durable (this filesystem cannot confirm the ` +
          `directory sync). It is stored, but a power loss in the next moments could lose it before any phone has paired.`,
      );
    }
    writeAnchor(store, identity, nowMs); // an unanchored NEW identity must not run: if this throws the boot fails, and the next boot records it
    return { identity, origin: "created", durability, anchor: "created" };
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    throw new HubIdentityFaultError("not valid JSON — possibly truncated by a power loss");
  }
  const fault = identityFault(parsed);
  if (fault) throw new HubIdentityFaultError(fault);
  const id = parsed as HubIdentity;
  const identity: HubIdentity = { hubUuid: id.hubUuid, publicKey: id.publicKey, privateKey: id.privateKey };
  const fingerprint = publicKeyFingerprint(identity.publicKey);
  let anchorState: LoadedHubIdentity["anchor"];
  if (!anchor) {
    // A Hub commissioned before this guard existed: accept the identity it has, and start guarding it from now on.
    writeAnchor(store, identity, nowMs);
    console.warn(`[identity] recorded the continuity anchor for the existing Hub identity ${identity.hubUuid} (fingerprint ${fingerprint}); it is now protected against silent replacement.`);
    anchorState = "recorded";
  } else if (anchor.hubUuid === identity.hubUuid && anchor.fingerprint === fingerprint) {
    anchorState = "verified";
  } else {
    const accepted = process.env.SUPREME_ACCEPT_IDENTITY_FINGERPRINT;
    if (accepted !== undefined && accepted === fingerprint) {
      writeAnchor(store, identity, nowMs);
      console.warn(`[identity] IDENTITY CHANGE ACCEPTED by explicit instruction: ${anchor.hubUuid} (${anchor.fingerprint}) -> ${identity.hubUuid} (${fingerprint}). Every phone paired to the old identity must be re-paired.`);
      anchorState = "accepted-change";
    } else {
      throw new IdentityContinuityError(
        "identity_changed",
        `The Hub identity on disk (${identity.hubUuid}, fingerprint ${fingerprint}) is NOT the one this Hub was commissioned with (${anchor.hubUuid}, fingerprint ${anchor.fingerprint}).`,
      );
    }
  }
  return { identity, origin: "existing", durability: "not-applicable", anchor: anchorState };
}

export function loadOrCreateHubIdentity(store: SecretStore, nowMs: number = Date.now()): HubIdentity {
  return loadOrCreateHubIdentityDetailed(store, nowMs).identity;
}

/** Minimal fetch-shaped response the agent needs (so tests can inject a fake). */
export interface FetchLike {
  (url: string, init: { method: string; headers: Record<string, string>; body: string }): Promise<{
    ok: boolean;
    status: number;
    json: () => Promise<unknown>;
  }>;
}

export interface HubAgentOptions {
  store: SecretStore;
  registryUrl: string;
  model: string;
  fwVersion: string;
  /** Attestation evidence; a factory/installer signature today, a TPM quote in Phase 4. */
  attestation?: Attestation;
  fetchImpl?: FetchLike;
  now?: () => number;
  log?: (msg: string, meta?: Record<string, unknown>) => void;
}

export interface EnrollmentState {
  identity: HubIdentity;
  credential: DeviceCredential | null;
  brokerEndpoint: string | null;
  enrolled: boolean;
  /** X.509 material for the mTLS tunnel, when the registry issued it. */
  mtls: MtlsMaterial | null;
}

export class HubAgent {
  private readonly store: SecretStore;
  private readonly registryUrl: string;
  private readonly model: string;
  private readonly fwVersion: string;
  private readonly attestation: Attestation;
  private readonly fetchImpl: FetchLike;
  private readonly now: () => number;
  private readonly log: (msg: string, meta?: Record<string, unknown>) => void;
  readonly identity: HubIdentity;

  constructor(opts: HubAgentOptions) {
    this.store = opts.store;
    this.registryUrl = opts.registryUrl.replace(/\/$/, "");
    this.model = opts.model;
    this.fwVersion = opts.fwVersion;
    this.attestation = opts.attestation ?? { kind: "dev", evidence: "dev-attestation" };
    this.fetchImpl = opts.fetchImpl ?? defaultFetch;
    this.now = opts.now ?? (() => Date.now());
    this.log = opts.log ?? (() => {});
    this.identity = loadOrCreateHubIdentity(this.store, this.now());
    assertSecretPermissions(this.store, CREDENTIAL_SECRET, "private"); // holds the mTLS device key
  }

  /** This hub's stable id, for display / mDNS TXT. */
  get hubUuid(): string {
    return this.identity.hubUuid;
  }

  /** Device public-key fingerprint clients pin during local (mDNS) discovery. */
  get fingerprint(): string {
    return publicKeyFingerprint(this.identity.publicKey);
  }

  /** The currently-stored credential, if enrolled and still valid. */
  currentCredential(): StoredCredential | null {
    const raw = this.store.get(CREDENTIAL_SECRET);
    if (!raw) return null;
    try {
      const stored = JSON.parse(raw) as StoredCredential;
      const check = verifyDeviceCredential(stored.credential, stored.caPublicKey, this.now());
      return check.valid ? stored : null;
    } catch {
      return null;
    }
  }

  /**
   * Ensure the hub is enrolled: if we hold a still-valid credential we're done; otherwise
   * enroll (or renew). Non-fatal — returns the state and logs on failure so boot proceeds.
   */
  async ensureEnrolled(): Promise<EnrollmentState> {
    const existing = this.currentCredential();
    const needsRenew =
      existing !== null && existing.credential.notAfter - this.now() < existing.renewBeforeMs;
    if (existing && !needsRenew) {
      return { identity: this.identity, credential: existing.credential, brokerEndpoint: existing.brokerEndpoint, enrolled: true, mtls: mtlsOf(existing) };
    }
    try {
      const path = existing ? "/v1/hubs/renew" : "/v1/hubs/enroll";
      const req = buildEnrollmentRequest(this.identity, { model: this.model, fwVersion: this.fwVersion }, this.attestation, this.now());
      const res = await this.fetchImpl(`${this.registryUrl}${path}`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(req),
      });
      if (!res.ok) {
        this.log("hub enrollment failed", { status: res.status });
        return { identity: this.identity, credential: existing?.credential ?? null, brokerEndpoint: existing?.brokerEndpoint ?? null, enrolled: Boolean(existing), mtls: mtlsOf(existing) };
      }
      const stored = (await res.json()) as StoredCredential;
      this.store.set(CREDENTIAL_SECRET, JSON.stringify(stored));
      this.log("hub enrolled", { hubUuid: this.hubUuid, serial: stored.credential.serial, mtls: Boolean(stored.deviceCert) });
      return { identity: this.identity, credential: stored.credential, brokerEndpoint: stored.brokerEndpoint, enrolled: true, mtls: mtlsOf(stored) };
    } catch (err) {
      // Cloud unreachable — keep running locally and retry on the next boot/heartbeat.
      this.log("hub enrollment skipped (cloud unreachable)", { error: (err as Error).message });
      return { identity: this.identity, credential: existing?.credential ?? null, brokerEndpoint: existing?.brokerEndpoint ?? null, enrolled: Boolean(existing), mtls: mtlsOf(existing) };
    }
  }

  /** Request a proximity-gated claim code to display for the owner to claim this hub. */
  async requestClaimCode(): Promise<{ code: string; expiresAt: number } | null> {
    try {
      const res = await this.fetchImpl(`${this.registryUrl}/v1/hubs/${this.hubUuid}/claim-code`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: "{}",
      });
      if (!res.ok) return null;
      const code = (await res.json()) as { code: string; expiresAt: number };
      return { code: code.code, expiresAt: code.expiresAt };
    } catch {
      return null;
    }
  }
}

const defaultFetch: FetchLike = async (url, init) => {
  const res = await fetch(url, init);
  return { ok: res.ok, status: res.status, json: () => res.json() };
};
