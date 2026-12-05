import { createPublicKey, randomBytes, verify as nodeVerify } from "node:crypto";
import { SecretDurabilityError, assertSecretPermissions, type SecretStore } from "./secrets.js";

export {
  issueMobileAuthorizationToken,
  verifyMobileAuthorizationToken,
  MOBILE_TOKEN_TTL_MS,
  type MobileAuthorizationTokenPayload,
} from "@supreme/hub-identity";

/**
 * Real, server-side implementation of the Mobile pairing/authorization protocol whose
 * client half shipped in Phase 11 (`apps/new/shared/lib/src/identity/{mobile_identity,
 * pairing}.dart`). Closes the SERVER-SIDE REQUIRED gaps that phase explicitly documented:
 * an Ed25519-verifying `/v1/pairing/*` endpoint, a Hub-side authorization registry, and a
 * token the Tunnel Broker can verify WITHOUT calling the (often CGNAT-hidden) Hub
 * synchronously per request.
 *
 * Design: the Mobile authorization token is signed with the SAME Ed25519 device key
 * (`HubIdentity`, `@supreme/hub-identity`) the Hub already uses to authenticate its own
 * tunnel to the broker (ADR 0009's mTLS/challenge handshake). The broker already ends up
 * trusting that exact public key once a Hub's tunnel is attached — see `broker.ts`'s
 * `getHubPublicKey` — so verifying a Mobile token there is "does this bear a valid signature
 * from the Hub I already know is real," never a second, separately-trusted keypair. The Hub
 * remains the sole issuer/authority; the broker only verifies a signature (§27: transport,
 * not a smart-home authority).
 */

// ── Real Ed25519 verification of the Mobile's raw (non-PEM) public key ─────────────────────

/** DER prefix for an Ed25519 SubjectPublicKeyInfo wrapping a raw 32-byte public key — the
 * Dart client (`Ed25519MobileIdentity`) exchanges raw/base64 keys, not PEM, so this is the
 * standard, well-known wrapping needed before Node's `crypto` module can consume them. */
const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");

/** Verifies a real Ed25519 signature from a Mobile device against its raw base64 public key.
 * Never throws — a malformed key/signature is simply "not valid," same as a wrong one. */
export function verifyMobileSignature(message: Buffer, signatureBase64: string, publicKeyBase64: string): boolean {
  try {
    const rawKey = Buffer.from(publicKeyBase64, "base64");
    if (rawKey.length !== 32) return false;
    const der = Buffer.concat([ED25519_SPKI_PREFIX, rawKey]);
    const keyObject = createPublicKey({ key: der, format: "der", type: "spki" });
    return nodeVerify(null, message, keyObject, Buffer.from(signatureBase64, "base64"));
  } catch {
    return false;
  }
}

// ── Pairing codes (homeowner-facing, short, out-of-band) ───────────────────────────────────

interface PairingCodeEntry {
  hubId: string;
  projectId: string;
  expiresAt: number;
}

/** Short-lived, single-use pairing codes an installer/admin action displays to the homeowner
 * (§8: never a MAC address, never a static shared secret). Generating one is an authenticated
 * admin action — this store just tracks validity, not who may request one (the route layer
 * owns that authorization check). */
export class PairingCodeStore {
  private readonly codes = new Map<string, PairingCodeEntry>();
  constructor(
    private readonly now: () => number = Date.now,
    private readonly ttlMs = 10 * 60_000,
  ) {}

  generate(hubId: string, projectId: string): string {
    const code = String(randomBytes(4).readUInt32BE(0) % 1_000_000).padStart(6, "0");
    this.codes.set(code, { hubId, projectId, expiresAt: this.now() + this.ttlMs });
    return code;
  }

  /** Single-use: removed on first lookup regardless of outcome, so a code can never be
   * replayed even by the legitimate Mobile that already used it successfully. */
  consume(code: string): PairingCodeEntry | undefined {
    const entry = this.codes.get(code);
    this.codes.delete(code);
    if (!entry || this.now() > entry.expiresAt) return undefined;
    return entry;
  }
}

// ── Pairing challenges (cryptographic proof-of-possession, §7 replay protection) ───────────

export interface PendingChallenge {
  challengeId: string;
  challengeBytes: Buffer;
  mobilePublicKeyBase64: string;
  hubId: string;
  projectId: string;
}

interface StoredChallenge extends PendingChallenge {
  expiresAt: number;
}

/** Unpredictable (32 random bytes), short-lived, and — critically — SINGLE-USE: `consume()`
 * deletes the entry unconditionally on first lookup, so a previously successful (or failed)
 * challenge can never be replayed, per §7's explicit "Challenge 1 → success, Challenge 1 →
 * second attempt = failure" requirement. */
export class PairingChallengeStore {
  private readonly pending = new Map<string, StoredChallenge>();
  constructor(
    private readonly now: () => number = Date.now,
    private readonly ttlMs = 60_000,
  ) {}

  issue(opts: { mobilePublicKeyBase64: string; hubId: string; projectId: string }): PendingChallenge {
    const challengeId = randomBytes(16).toString("base64url");
    const challenge: StoredChallenge = {
      challengeId,
      challengeBytes: randomBytes(32),
      mobilePublicKeyBase64: opts.mobilePublicKeyBase64,
      hubId: opts.hubId,
      projectId: opts.projectId,
      expiresAt: this.now() + this.ttlMs,
    };
    this.pending.set(challengeId, challenge);
    return challenge;
  }

  consume(challengeId: string): PendingChallenge | undefined {
    const c = this.pending.get(challengeId);
    this.pending.delete(challengeId); // unconditional — replay-proof even on a failed attempt
    if (!c || this.now() > c.expiresAt) return undefined;
    return c;
  }
}

// ── Authorization refresh (proof of possession of the registered Ed25519 key) ──────────────

/** Domain-separation string: a signature made for this purpose can never be mistaken for a
 * pairing-challenge signature (which signs 32 raw random bytes) or for anything else. */
export const MOBILE_REFRESH_PURPOSE = "supremeos/mobile-authorization-refresh/v1";

/** The exact bytes a Mobile signs to refresh its authorization. Binds the purpose, the Hub, the
 * Home (project), the Mobile and the server-issued nonce — none of the fields can contain a
 * newline in a value this server accepts, so the framing is unambiguous. */
export function mobileRefreshMessage(a: { hubId: string; projectId: string; mobileId: string; nonce: string }): Buffer {
  return Buffer.from([MOBILE_REFRESH_PURPOSE, a.hubId, a.projectId, a.mobileId, a.nonce].join("\n"), "utf8");
}

/** A new Mobile id. 128 bits from the OS CSPRNG: an id is a public identifier (it appears in every
 * token), but it must still be impossible to guess one. Existing ids of the older shape stay valid. */
export function newMobileId(): string {
  return `mobile-${randomBytes(16).toString("hex")}`;
}

interface RefreshNonceEntry {
  mobileId: string;
  hubId: string;
  projectId: string;
  expiresAt: number;
}

/** Server-issued, single-use, short-lived nonces for `POST /v1/pairing/refresh`. `consume()` removes
 * the entry unconditionally, so a nonce can be tried exactly once whether or not the signature
 * checks out — and, because Map access is synchronous, two concurrent requests with the same nonce
 * cannot both pass. Bounded: a flood of challenge requests evicts the oldest entries, never grows
 * without limit. */
export class MobileRefreshNonceStore {
  private readonly pending = new Map<string, RefreshNonceEntry>();
  constructor(
    private readonly now: () => number = Date.now,
    private readonly ttlMs = 60_000,
    private readonly maxTotal = 4096,
    private readonly maxPerMobile = 8,
  ) {}

  /** A fresh unpredictable nonce, remembered for `mobileId` on this Hub/project. */
  issue(opts: { mobileId: string; hubId: string; projectId: string }): string {
    this.sweep();
    let forMobile = [...this.pending].filter(([, e]) => e.mobileId === opts.mobileId);
    while (forMobile.length >= this.maxPerMobile) {
      this.pending.delete(forMobile[0]![0]);
      forMobile = forMobile.slice(1);
    }
    while (this.pending.size >= this.maxTotal) {
      const oldest = this.pending.keys().next().value as string | undefined;
      if (oldest === undefined) break;
      this.pending.delete(oldest);
    }
    const nonce = randomBytes(32).toString("base64url");
    this.pending.set(nonce, { ...opts, expiresAt: this.now() + this.ttlMs });
    return nonce;
  }

  /** A nonce that was never stored. Handed out for an unknown or revoked Mobile so the challenge
   * response cannot be used to tell which Mobile ids exist. */
  static decoy(): string {
    return randomBytes(32).toString("base64url");
  }

  consume(nonce: string): RefreshNonceEntry | undefined {
    const e = this.pending.get(nonce);
    this.pending.delete(nonce); // unconditional — single use even when the signature is wrong
    if (!e || this.now() > e.expiresAt) return undefined;
    return e;
  }

  private sweep(): void {
    const t = this.now();
    for (const [k, e] of this.pending) if (t > e.expiresAt) this.pending.delete(k);
  }
}

// ── Hub-side authorization registry (persisted, authoritative) ─────────────────────────────

export interface MobileAuthorizationRecord {
  mobileId: string;
  publicKeyBase64: string;
  hubId: string;
  projectId: string;
  label: string;
  pairedAt: string;
  lastSeenAt: string | null;
  revoked: boolean;
  revokedAt: string | null;
}

const REGISTRY_SECRET_NAME = "mobile_authorizations";

/**
 * The Hub's own authoritative record of which Mobile identities it has authorized (§4, §9,
 * §26). Persisted through the existing `SecretStore` (the same 0600-file-per-secret
 * convention `hub-agent.ts` already uses for `hub_identity`/`hub_credential`) — deliberately
 * NOT a new database layer; this is a small, home-scoped list, not a table needing SQL.
 */
/** Persist last-seen at most this often (trailing edge). A crash loses at most this much last-seen history — never an authorization. */
export const LAST_SEEN_FLUSH_MS = 60_000;

/** The registry file exists but cannot be trusted. Every Mobile is denied and nothing is overwritten until an installer restores it. */
export class MobileRegistryCorruptError extends Error {
  readonly code = "mobile_registry_corrupt";
  constructor(reason: string) {
    super(
      `The Mobile authorization registry (secret "${REGISTRY_SECRET_NAME}") is present but unusable (${reason}). All Mobile access is denied and the file was NOT ` +
        `modified or treated as empty. Restore it from a backup (restore.sh), or — only if every phone is meant to be re-paired — move the file aside and restart.`,
    );
    this.name = "MobileRegistryCorruptError";
  }
}

/** Why `value` cannot be the registry, or null. Reports shapes only — never contents. */
function registryFault(value: unknown): string | null {
  if (!Array.isArray(value)) return "not a list";
  const seen = new Set<string>();
  for (const r of value) {
    if (typeof r !== "object" || r === null) return "an entry is not an object";
    const x = r as Record<string, unknown>;
    for (const k of ["mobileId", "publicKeyBase64", "hubId", "projectId", "label", "pairedAt"]) {
      if (typeof x[k] !== "string") return `an entry has a missing or non-text '${k}'`;
    }
    if (typeof x.revoked !== "boolean") return "an entry has a non-boolean 'revoked'";
    if (x.lastSeenAt !== null && typeof x.lastSeenAt !== "string") return "an entry has an invalid 'lastSeenAt'";
    if (x.revokedAt !== null && typeof x.revokedAt !== "string") return "an entry has an invalid 'revokedAt'";
    if (seen.has(x.mobileId as string)) return "duplicate mobileId";
    seen.add(x.mobileId as string);
  }
  return null;
}

export class MobileAuthorizationRegistry {
  private cache: MobileAuthorizationRecord[] = [];
  private corrupt: MobileRegistryCorruptError | null = null;
  private dirty = false;
  private lastFlushAt: number;
  private timer: ReturnType<typeof setTimeout> | null = null;
  private disposed = false;

  constructor(private readonly store: SecretStore, private readonly flushMs: number = LAST_SEEN_FLUSH_MS) {
    assertSecretPermissions(store, REGISTRY_SECRET_NAME, "private");
    // The registry is rewritten at runtime (revocations, pairings, last-seen): refuse to START on a directory it could not persist
    // to, with a diagnosis, instead of failing every authenticated request later.
    store.assertWritable?.();
    this.lastFlushAt = Date.now();
    // ABSENT (null) is a genuine first boot. Anything else that does not parse to a well-formed registry — including an EMPTY
    // file, which the old code read as "no authorizations" — is corruption: deny everything, overwrite nothing.
    const raw = store.get(REGISTRY_SECRET_NAME);
    if (raw === null) return;
    let parsed: unknown;
    try { parsed = JSON.parse(raw); } catch { this.markCorrupt("not valid JSON — possibly truncated by a power loss"); return; }
    const fault = registryFault(parsed);
    if (fault) { this.markCorrupt(fault); return; }
    this.cache = parsed as MobileAuthorizationRecord[];
  }

  private markCorrupt(reason: string): void {
    this.corrupt = new MobileRegistryCorruptError(reason);
    console.error(`[mobile-registry] ${this.corrupt.message}`);
  }

  status(): "ok" | "corrupt" {
    return this.corrupt ? "corrupt" : "ok";
  }

  private assertUsable(): void {
    if (this.corrupt) throw this.corrupt;
  }

  /** Write `records` durably. The cache only changes once the file has (or, for committed:true, demonstrably has) the new value. */
  private persist(records: MobileAuthorizationRecord[]): void {
    try {
      this.store.set(REGISTRY_SECRET_NAME, JSON.stringify(records));
    } catch (err) {
      // committed:true — the rename happened, the file HAS the new content but durability is unconfirmed: the cache must match the file,
      // and the caller still hears about it.
      if (err instanceof SecretDurabilityError && err.committed) this.afterPersist(records);
      throw err;
    }
    this.afterPersist(records);
  }

  private afterPersist(records: MobileAuthorizationRecord[]): void {
    this.cache = records;
    this.dirty = false;
    this.lastFlushAt = Date.now();
    if (this.timer) { clearTimeout(this.timer); this.timer = null; }
  }

  list(): MobileAuthorizationRecord[] {
    this.assertUsable();
    return this.cache.map((r) => ({ ...r }));
  }

  find(mobileId: string): MobileAuthorizationRecord | undefined {
    if (this.corrupt) return undefined; // deny
    const r = this.cache.find((x) => x.mobileId === mobileId);
    return r ? { ...r } : undefined;
  }

  upsert(record: MobileAuthorizationRecord): void {
    this.assertUsable();
    this.persist([...this.cache.filter((r) => r.mobileId !== record.mobileId), { ...record }]);
  }

  /** Authoritative revocation (§9): the Hub is the one system of record — a Mobile deleting
   * its own local token is never sufficient, and this is what makes that true. Persisted IMMEDIATELY and durably. */
  revoke(mobileId: string, nowIso: string): boolean {
    this.assertUsable();
    if (!this.cache.some((r) => r.mobileId === mobileId)) return false;
    this.persist(this.cache.map((r) => (r.mobileId === mobileId ? { ...r, revoked: true, revokedAt: nowIso } : r)));
    return true;
  }

  /**
   * Last-seen is informational. It is visible to readers immediately (memory) and persisted at most once per interval
   * (trailing edge), so an authenticated request never costs a whole-registry rewrite + fsync. A crash loses at most one
   * interval of last-seen history; pairings and revocations are never delayed (see {@link persist}).
   */
  touchLastSeen(mobileId: string, nowIso: string): void {
    if (this.corrupt) return;
    const r = this.cache.find((x) => x.mobileId === mobileId);
    if (!r) return;
    r.lastSeenAt = nowIso;
    this.dirty = true;
    this.scheduleFlush();
  }

  private scheduleFlush(): void {
    if (this.timer || this.disposed) return;
    const wait = Math.max(0, this.lastFlushAt + this.flushMs - Date.now());
    this.timer = setTimeout(() => { this.timer = null; this.flush(); }, wait);
    this.timer.unref?.();
  }

  /** Persist pending last-seen now. A failure is reported and retried next interval; it never reaches a request. */
  flush(): boolean {
    if (this.corrupt || !this.dirty) return true;
    try {
      this.persist(this.cache.map((r) => ({ ...r })));
      return true;
    } catch (err) {
      console.error(`[mobile-registry] could not persist last-seen (${(err as NodeJS.ErrnoException).code ?? (err as Error).name}); will retry`);
      if (!this.disposed) { this.lastFlushAt = Date.now(); this.scheduleFlush(); }
      return false;
    }
  }

  /** Graceful shutdown: flush what is pending and stop the timer. */
  dispose(): void {
    if (this.timer) { clearTimeout(this.timer); this.timer = null; }
    this.flush();
    this.disposed = true;
  }

  /** §10 project/Hub isolation: authorization is a (mobileId, hubId, projectId) tuple, never
   * `mobileId` alone — a Mobile authorized for Hub A's project can never pass this check for
   * Hub B, even with an otherwise-valid identity. */
  isAuthorized(mobileId: string, hubId: string, projectId: string): boolean {
    const record = this.find(mobileId);
    return !!record && !record.revoked && record.hubId === hubId && record.projectId === projectId;
  }
}

// Remote-session authorization tokens (issued by the Hub, verified by the broker without a
// synchronous call back) now live in `@supreme/hub-identity` — see the re-export at the top
// of this file — because `cloud/tunnel-broker` needs the verify half and does not (and must
// not) depend on `services/gateway`.
