import { createRequire } from "node:module";
import { generateKeyPairSync, sign as nodeSign } from "node:crypto";
import { verifyMobileAuthorizationToken } from "@supreme/hub-identity";
import { afterAll, afterEach, beforeAll, describe, expect, it } from "vitest";
import type { FastifyInstance } from "fastify";
import { loadConfig } from "./config.js";
import { AppContext } from "./context.js";
import { buildServer } from "./server.js";
import { MobileRefreshNonceStore, mobileRefreshMessage } from "./mobile-pairing.js";

/**
 * § F1 — `POST /v1/pairing/refresh` must only mint a token for the Mobile that holds the Ed25519
 * private key registered at pairing. A real gateway, real Ed25519, the real pairing ceremony; the
 * only injected thing is the clock of the nonce store in the one expiry test.
 */
function keypair() {
  const { publicKey, privateKey } = generateKeyPairSync("ed25519");
  const x = (publicKey.export({ format: "jwk" }).x as string).replace(/-/g, "+").replace(/_/g, "/");
  const publicKeyBase64 = x + "=".repeat((4 - (x.length % 4)) % 4);
  return { publicKeyBase64, sign: (m: Buffer) => nodeSign(null, m, privateKey).toString("base64") };
}
type Mobile = ReturnType<typeof keypair>;

describe("§F1 mobile authorization refresh — proof of possession over a server nonce", () => {
  let app: FastifyInstance;
  let ctx: AppContext;
  let base: string;
  let hubId: string;
  let homeId: string;
  let ownerToken: string;

  beforeAll(async () => {
    ctx = await AppContext.create(loadConfig({ SUPREME_LOG_LEVEL: "silent", SUPREME_AUTH_RATE_MAX: "100000", SUPREME_RATE_MAX: "100000" }));
    app = await buildServer(ctx);
    await app.listen({ host: "127.0.0.1", port: 0 });
    const addr = app.server.address();
    base = `http://127.0.0.1:${typeof addr === "object" && addr ? addr.port : 0}`;
    hubId = ctx.hubIdentity.hubUuid;
    homeId = ctx.homeId;
    const login = await fetch(`${base}/v1/auth/login`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ email: "owner@supreme.local", password: "supreme-owner-demo-pass" }),
    });
    ownerToken = ((await login.json()) as { accessToken: string }).accessToken;
  });

  afterAll(async () => {
    await app.close();
    await ctx.shutdown();
  });

  const post = (path: string, body: unknown, headers: Record<string, string> = {}) =>
    fetch(`${base}${path}`, { method: "POST", headers: { "content-type": "application/json", ...headers }, body: JSON.stringify(body) });

  /** The real ceremony: owner mints a code, the Mobile presents its key, signs the challenge. */
  async function pair(m: Mobile) {
    const code = ((await (await post("/v1/pairing/codes", undefined, { authorization: `Bearer ${ownerToken}` })).json()) as { code: string }).code;
    const ch = (await (await post("/v1/pairing/challenge", { pairingCode: code, mobilePublicKeyBase64: m.publicKeyBase64 })).json()) as {
      challengeId: string;
      challengeBytes: string;
    };
    const res = await post("/v1/pairing/verify", {
      challengeId: ch.challengeId,
      signatureBase64: m.sign(Buffer.from(ch.challengeBytes, "base64")),
    });
    expect(res.status).toBe(200);
    return (await res.json()) as { mobileId: string; token: string };
  }

  const challenge = async (mobileId: string) => {
    const res = await post("/v1/pairing/refresh/challenge", { mobileId });
    expect(res.status).toBe(200);
    return (await res.json()) as { nonce: string; hubId: string; projectId: string; expiresInMs: number };
  };
  const sign = (m: Mobile, mobileId: string, nonce: string, over: Partial<{ hubId: string; projectId: string }> = {}) =>
    m.sign(mobileRefreshMessage({ hubId: over.hubId ?? hubId, projectId: over.projectId ?? homeId, mobileId, nonce }));
  const refresh = (mobileId: unknown, nonce: unknown, signatureBase64: unknown) =>
    post("/v1/pairing/refresh", { mobileId, nonce, signatureBase64 });

  /** A complete, correct refresh for `m`. */
  async function fullRefresh(m: Mobile, mobileId: string) {
    const c = await challenge(mobileId);
    return refresh(mobileId, c.nonce, sign(m, mobileId, c.nonce));
  }

  it("positive: a paired Mobile that signs a fresh nonce receives a working token (compatible with pairing)", async () => {
    const m = keypair();
    const paired = await pair(m);
    const res = await fullRefresh(m, paired.mobileId);
    expect(res.status).toBe(200);
    const body = (await res.json()) as { mobileId: string; hubId: string; projectId: string; token: string };
    expect(body).toMatchObject({ mobileId: paired.mobileId, hubId, projectId: homeId });
    const payload = verifyMobileAuthorizationToken(body.token, ctx.hubIdentity.publicKey);
    expect(payload).toMatchObject({ mobileId: paired.mobileId, hubId, projectId: homeId });
    // and the renewed token really opens the homeowner API (the same bridge pairing's token uses)
    expect((await fetch(`${base}/v1/home`, { headers: { authorization: `Bearer ${body.token}` } })).status).toBe(200);
    expect(ctx.mobileAuthorizations.find(paired.mobileId)?.lastSeenAt).toBeTruthy();
  });

  it("a newly paired Mobile gets a 128-bit random id, not a time-and-Math.random one", async () => {
    const a = await pair(keypair());
    const b = await pair(keypair());
    expect(a.mobileId).toMatch(/^mobile-[0-9a-f]{32}$/);
    expect(b.mobileId).toMatch(/^mobile-[0-9a-f]{32}$/);
    expect(a.mobileId).not.toBe(b.mobileId);
  });

  it("negative: the old unauthenticated shape — mobileId alone — is refused and issues nothing", async () => {
    const m = keypair();
    const paired = await pair(m);
    const res = await post("/v1/pairing/refresh", { mobileId: paired.mobileId });
    expect(res.status).toBe(401);
    expect(JSON.stringify(await res.json())).not.toMatch(/token/i);
  });

  it("negative: knowing a mobileId (it is in every token) is not enough, even with a nonce", async () => {
    const victim = keypair();
    const paired = await pair(victim);
    const c = await challenge(paired.mobileId);
    const attacker = keypair();
    expect((await refresh(paired.mobileId, c.nonce, sign(attacker, paired.mobileId, c.nonce))).status).toBe(401);
  });

  it("negative: missing signature, missing nonce, wrong types", async () => {
    const m = keypair();
    const { mobileId } = await pair(m);
    const c = await challenge(mobileId);
    expect((await refresh(mobileId, c.nonce, undefined)).status).toBe(401);
    expect((await refresh(mobileId, c.nonce, "")).status).toBe(401);
    expect((await refresh(mobileId, undefined, sign(m, mobileId, c.nonce))).status).toBe(401);
    expect((await refresh(mobileId, 12345, "x")).status).toBe(401);
    expect((await refresh({ $ne: null }, c.nonce, sign(m, mobileId, c.nonce))).status).toBe(401);
    expect((await post("/v1/pairing/refresh", undefined)).status).toBe(401);
    // none of those consumed or damaged the legitimate nonce: the genuine call still works
    expect((await refresh(mobileId, c.nonce, sign(m, mobileId, c.nonce))).status).toBe(200);
  });

  it("negative: invalid signature (garbage, truncated, and over a different message)", async () => {
    const m = keypair();
    const { mobileId } = await pair(m);
    const c1 = await challenge(mobileId);
    expect((await refresh(mobileId, c1.nonce, "not-a-signature")).status).toBe(401);
    const c2 = await challenge(mobileId);
    expect((await refresh(mobileId, c2.nonce, sign(m, mobileId, c2.nonce).slice(0, 20))).status).toBe(401);
    const c3 = await challenge(mobileId);
    // a valid signature, but over the pairing-style raw bytes instead of the refresh message
    expect((await refresh(mobileId, c3.nonce, m.sign(Buffer.from(c3.nonce, "base64url")))).status).toBe(401);
  });

  it("negative: a failed attempt burns the nonce — the correct signature on it is then refused", async () => {
    const m = keypair();
    const { mobileId } = await pair(m);
    const c = await challenge(mobileId);
    expect((await refresh(mobileId, c.nonce, "bogus")).status).toBe(401);
    expect((await refresh(mobileId, c.nonce, sign(m, mobileId, c.nonce))).status).toBe(401);
  });

  it("negative: a replayed (already used) nonce and signature are refused", async () => {
    const m = keypair();
    const { mobileId } = await pair(m);
    const c = await challenge(mobileId);
    const sig = sign(m, mobileId, c.nonce);
    expect((await refresh(mobileId, c.nonce, sig)).status).toBe(200);
    expect((await refresh(mobileId, c.nonce, sig)).status).toBe(401);
  });

  it("negative: a nonce the Hub never issued is refused", async () => {
    const m = keypair();
    const { mobileId } = await pair(m);
    const made = MobileRefreshNonceStore.decoy();
    expect((await refresh(mobileId, made, sign(m, mobileId, made))).status).toBe(401);
  });

  it("negative: an expired nonce is refused", async () => {
    const m = keypair();
    const { mobileId } = await pair(m);
    const real = ctx.mobileRefreshNonces;
    let now = 1_000_000;
    (ctx as unknown as { mobileRefreshNonces: MobileRefreshNonceStore }).mobileRefreshNonces = new MobileRefreshNonceStore(() => now, 60_000);
    try {
      const c = await challenge(mobileId);
      now += 60_001;
      expect((await refresh(mobileId, c.nonce, sign(m, mobileId, c.nonce))).status).toBe(401);
      // a nonce inside its lifetime is fine on the same store
      const c2 = await challenge(mobileId);
      now += 59_000;
      expect((await refresh(mobileId, c2.nonce, sign(m, mobileId, c2.nonce))).status).toBe(200);
    } finally {
      (ctx as unknown as { mobileRefreshNonces: MobileRefreshNonceStore }).mobileRefreshNonces = real;
    }
  });

  it("negative: a signature bound to another Hub or another Home is refused", async () => {
    const m = keypair();
    const { mobileId } = await pair(m);
    const c1 = await challenge(mobileId);
    expect((await refresh(mobileId, c1.nonce, sign(m, mobileId, c1.nonce, { hubId: "some-other-hub" }))).status).toBe(401);
    const c2 = await challenge(mobileId);
    expect((await refresh(mobileId, c2.nonce, sign(m, mobileId, c2.nonce, { projectId: "some-other-home" }))).status).toBe(401);
  });

  it("negative: a Mobile authorized for ANOTHER Home on this Hub id cannot refresh here (multi-Home isolation)", async () => {
    const other = keypair();
    ctx.mobileAuthorizations.upsert({
      mobileId: "mobile-other-home",
      publicKeyBase64: other.publicKeyBase64,
      hubId,
      projectId: "a-different-home",
      label: "Other home's phone",
      pairedAt: new Date().toISOString(),
      lastSeenAt: null,
      revoked: false,
      revokedAt: null,
    });
    const c = await challenge("mobile-other-home"); // answered, but with a nonce the Hub did not keep
    expect(c.projectId).toBe(homeId);
    expect((await refresh("mobile-other-home", c.nonce, sign(other, "mobile-other-home", c.nonce))).status).toBe(401);
    // and a Mobile of another Hub entirely
    ctx.mobileAuthorizations.upsert({
      mobileId: "mobile-other-hub",
      publicKeyBase64: other.publicKeyBase64,
      hubId: "another-hub",
      projectId: homeId,
      label: "Other hub's phone",
      pairedAt: new Date().toISOString(),
      lastSeenAt: null,
      revoked: false,
      revokedAt: null,
    });
    const c2 = await challenge("mobile-other-hub");
    expect((await refresh("mobile-other-hub", c2.nonce, sign(other, "mobile-other-hub", c2.nonce))).status).toBe(401);
  });

  it("negative: the wrong Mobile identity — B's valid signature and nonce cannot refresh A", async () => {
    const a = keypair();
    const b = keypair();
    const pa = await pair(a);
    const pb = await pair(b);
    // B asks for a nonce under its OWN id, then tries to spend it on A's id
    const cb = await challenge(pb.mobileId);
    expect((await refresh(pa.mobileId, cb.nonce, sign(b, pa.mobileId, cb.nonce))).status).toBe(401);
    // A's nonce, signed by B, presented as B
    const ca = await challenge(pa.mobileId);
    expect((await refresh(pb.mobileId, ca.nonce, sign(b, pb.mobileId, ca.nonce))).status).toBe(401);
    // an unknown id
    const cu = await challenge("mobile-never-paired");
    expect((await refresh("mobile-never-paired", cu.nonce, sign(a, "mobile-never-paired", cu.nonce))).status).toBe(401);
  });

  it("negative: a revoked Mobile cannot refresh — before or after it asked for a nonce", async () => {
    const m = keypair();
    const { mobileId } = await pair(m);
    const early = await challenge(mobileId); // issued while still authorized
    const rev = await post(`/v1/pairing/mobiles/${mobileId}/revoke`, undefined, { authorization: `Bearer ${ownerToken}` });
    expect(rev.status).toBe(200);
    // revoked between challenge and refresh: the stored nonce must not rescue it
    expect((await refresh(mobileId, early.nonce, sign(m, mobileId, early.nonce))).status).toBe(401);
    // a fresh challenge after revocation: a decoy, and it cannot be spent either
    const late = await challenge(mobileId);
    expect((await refresh(mobileId, late.nonce, sign(m, mobileId, late.nonce))).status).toBe(401);
  });

  it("no oracle: a challenge for an unknown, revoked, and a valid Mobile all look alike", async () => {
    const m = keypair();
    const { mobileId } = await pair(m);
    const good = await challenge(mobileId);
    const unknown = await challenge("mobile-does-not-exist");
    expect(Object.keys(unknown).sort()).toEqual(Object.keys(good).sort());
    expect(unknown.nonce).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(good.nonce).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(unknown.expiresInMs).toBe(good.expiresInMs);
    // every 401 on /refresh carries the same message
    const msgs = new Set<string>();
    for (const call of [
      () => refresh("mobile-does-not-exist", unknown.nonce, "x"),
      () => refresh(mobileId, good.nonce, "bad"),
      () => refresh(mobileId, "nope", "x"),
      () => post("/v1/pairing/refresh", {}),
    ]) {
      const r = await call();
      expect(r.status).toBe(401);
      msgs.add(JSON.stringify(await r.json()));
    }
    expect(msgs.size).toBe(1);
  });

  it("concurrency: ten simultaneous presentations of one nonce yield exactly one token", async () => {
    const m = keypair();
    const { mobileId } = await pair(m);
    const c = await challenge(mobileId);
    const sig = sign(m, mobileId, c.nonce);
    const results = await Promise.all(Array.from({ length: 10 }, () => refresh(mobileId, c.nonce, sig)));
    const statuses = results.map((r) => r.status).sort();
    expect(statuses.filter((s) => s === 200)).toHaveLength(1);
    expect(statuses.filter((s) => s === 401)).toHaveLength(9);
  });

  it("concurrency: simultaneous independent refreshes each succeed once; a revoke racing them wins afterwards", async () => {
    const m = keypair();
    const { mobileId } = await pair(m);
    const challenges = await Promise.all(Array.from({ length: 6 }, () => challenge(mobileId)));
    expect(new Set(challenges.map((c) => c.nonce)).size).toBe(6);
    const ok = await Promise.all(challenges.map((c) => refresh(mobileId, c.nonce, sign(m, mobileId, c.nonce))));
    expect(ok.every((r) => r.status === 200)).toBe(true);
    const c = await challenge(mobileId);
    const [, afterRevoke] = await Promise.all([
      post(`/v1/pairing/mobiles/${mobileId}/revoke`, undefined, { authorization: `Bearer ${ownerToken}` }),
      new Promise<Response>((resolve) => setTimeout(async () => resolve(await refresh(mobileId, c.nonce, sign(m, mobileId, c.nonce))), 150)),
    ]);
    expect(afterRevoke.status).toBe(401);
  });

  it("an old-style token still works for the data API until it expires (revocation latency unchanged)", async () => {
    const m = keypair();
    const paired = await pair(m);
    expect((await fetch(`${base}/v1/home`, { headers: { authorization: `Bearer ${paired.token}` } })).status).toBe(200);
  });
});

describe("§F1 no credential reaches the logs", () => {
  let app: FastifyInstance;
  let ctx: AppContext;
  let base: string;
  const captured: string[] = [];
  const fs = createRequire(import.meta.url)("node:fs") as typeof import("node:fs");
  const realWrite = fs.writeSync;
  const realAsyncWrite = fs.write;

  beforeAll(async () => {
    // pino (sonic-boom) writes to fd 1 through fs; record exactly what the gateway logs.
    const tap = (data: unknown) => {
      captured.push(typeof data === "string" ? data : Buffer.isBuffer(data) ? data.toString("utf8") : String(data));
    };
    (fs as { writeSync: unknown }).writeSync = ((fd: number, data: unknown, ...rest: unknown[]) => {
      if (fd === 1) tap(data);
      return (realWrite as (...a: unknown[]) => number)(fd, data, ...rest);
    }) as typeof fs.writeSync;
    (fs as { write: unknown }).write = ((fd: number, data: unknown, ...rest: unknown[]) => {
      if (fd === 1) tap(data);
      return (realAsyncWrite as (...a: unknown[]) => void)(fd, data, ...rest);
    }) as typeof fs.write;

    ctx = await AppContext.create(loadConfig({ SUPREME_LOG_LEVEL: "trace" }));
    app = await buildServer(ctx);
    await app.listen({ host: "127.0.0.1", port: 0 });
    const addr = app.server.address();
    base = `http://127.0.0.1:${typeof addr === "object" && addr ? addr.port : 0}`;
  });
  afterEach(() => undefined);
  afterAll(async () => {
    await app.close();
    await ctx.shutdown();
    (fs as { writeSync: unknown }).writeSync = realWrite;
    (fs as { write: unknown }).write = realAsyncWrite;
  });

  it("neither the token, the nonce nor the signature is ever written to the log, on success or failure", async () => {
    const m = keypair();
    const login = await fetch(`${base}/v1/auth/login`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ email: "owner@supreme.local", password: "supreme-owner-demo-pass" }),
    });
    const owner = ((await login.json()) as { accessToken: string }).accessToken;
    const post = (p: string, b: unknown, h: Record<string, string> = {}) =>
      fetch(`${base}${p}`, { method: "POST", headers: { "content-type": "application/json", ...h }, body: JSON.stringify(b) });
    const code = ((await (await post("/v1/pairing/codes", undefined, { authorization: `Bearer ${owner}` })).json()) as { code: string }).code;
    const ch = (await (await post("/v1/pairing/challenge", { pairingCode: code, mobilePublicKeyBase64: m.publicKeyBase64 })).json()) as {
      challengeId: string;
      challengeBytes: string;
    };
    const verifySig = m.sign(Buffer.from(ch.challengeBytes, "base64"));
    const paired = (await (await post("/v1/pairing/verify", { challengeId: ch.challengeId, signatureBase64: verifySig })).json()) as {
      mobileId: string;
      token: string;
    };
    const c = (await (await post("/v1/pairing/refresh/challenge", { mobileId: paired.mobileId })).json()) as { nonce: string };
    const sig = m.sign(mobileRefreshMessage({ hubId: ctx.hubIdentity.hubUuid, projectId: ctx.homeId, mobileId: paired.mobileId, nonce: c.nonce }));
    const ok = await post("/v1/pairing/refresh", { mobileId: paired.mobileId, nonce: c.nonce, signatureBase64: sig });
    expect(ok.status).toBe(200);
    const renewed = ((await ok.json()) as { token: string }).token;
    const bad = await post("/v1/pairing/refresh", { mobileId: paired.mobileId, nonce: c.nonce, signatureBase64: sig }); // replay
    expect(bad.status).toBe(401);
    expect(((await bad.text()) as string).includes(renewed)).toBe(false);

    await new Promise((r) => setTimeout(r, 100)); // let sonic-boom flush
    const log = captured.join("");
    // sanity: the tap works and the refresh request really was logged ...
    expect(log).toContain("/v1/pairing/refresh");
    // ... but none of the secrets are in it
    for (const secret of [paired.token, renewed, c.nonce, sig, verifySig, owner, code]) {
      expect(log.includes(secret), `secret leaked into the log: ${secret.slice(0, 12)}…`).toBe(false);
    }
  });
});

describe("§F1 refresh routes are rate limited", () => {
  it("a burst of nonce requests and refresh attempts from one client is throttled with 429", async () => {
    const ctx = await AppContext.create(loadConfig({ SUPREME_LOG_LEVEL: "silent", SUPREME_AUTH_RATE_MAX: "4", SUPREME_RATE_MAX: "100000" }));
    const app = await buildServer(ctx);
    try {
      await app.listen({ host: "127.0.0.1", port: 0 });
      const addr = app.server.address();
      const base = `http://127.0.0.1:${typeof addr === "object" && addr ? addr.port : 0}`;
      const hit = (path: string, body: unknown) =>
        fetch(`${base}${path}`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
      const challenge = [];
      for (let i = 0; i < 8; i++) challenge.push((await hit("/v1/pairing/refresh/challenge", { mobileId: "m" })).status);
      expect(challenge.slice(0, 4).every((s) => s === 200)).toBe(true);
      expect(challenge.slice(4).every((s) => s === 429)).toBe(true);
      const refresh = [];
      for (let i = 0; i < 8; i++) refresh.push((await hit("/v1/pairing/refresh", { mobileId: "m", nonce: "n", signatureBase64: "s" })).status);
      expect(refresh.slice(0, 4).every((s) => s === 401)).toBe(true);
      expect(refresh.slice(4).every((s) => s === 429)).toBe(true);
    } finally {
      await app.close();
      await ctx.shutdown();
    }
  });
});
