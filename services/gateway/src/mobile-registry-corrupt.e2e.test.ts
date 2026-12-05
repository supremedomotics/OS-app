import { generateKeyPairSync, sign as nodeSign } from "node:crypto";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";
import type { FastifyInstance } from "fastify";
import { loadConfig } from "./config.js";
import { AppContext } from "./context.js";
import { buildServer } from "./server.js";
import { MobileAuthorizationRegistry } from "./mobile-pairing.js";
import { createSecretStore } from "./secrets.js";

/**
 * (§ F2/F3 Phase 1, iteration 4) A corrupt Mobile registry, through a REAL server: every Mobile is denied, the file is never
 * overwritten, and the failure reaches clients as a generic 503 — never the internal message (secret names, restore
 * advice), which the default Fastify error handler would otherwise put in the response body.
 */
const CORRUPT = '[{"mobileId":"m-authorized-before","publicKeyBase64":"PK","hubId":"h","projectId":"p","label":"x","pairedAt":"t","lastSeen';
describe("corrupt Mobile registry — end to end", () => {
  let app: FastifyInstance; let ctx: AppContext; let base: string; let ownerToken: string;
  const store = createSecretStore(undefined);

  beforeAll(async () => {
    vi.spyOn(console, "error").mockImplementation(() => {});
    store.set("mobile_authorizations", CORRUPT);
    const registry = new MobileAuthorizationRegistry(store);
    expect(registry.status()).toBe("corrupt");
    ctx = await AppContext.create(loadConfig({ SUPREME_LOG_LEVEL: "silent", SUPREME_AUTH_RATE_MAX: "100000", SUPREME_RATE_MAX: "100000" }), { mobileAuthorizationStore: registry });
    app = await buildServer(ctx);
    await app.listen({ host: "127.0.0.1", port: 0 });
    const addr = app.server.address();
    base = `http://127.0.0.1:${typeof addr === "object" && addr ? addr.port : 0}`;
    const login = await fetch(`${base}/v1/auth/login`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "owner@supreme.local", password: "supreme-owner-demo-pass" }) });
    ownerToken = ((await login.json()) as { accessToken: string }).accessToken;
  });
  afterAll(async () => { await app.close(); await ctx.shutdown(); vi.restoreAllMocks(); });

  const post = (path: string, body: unknown, headers: Record<string, string> = {}) =>
    fetch(`${base}${path}`, { method: "POST", headers: { "content-type": "application/json", ...headers }, body: JSON.stringify(body) });
  const noLeak = (text: string) => {
    expect(text).not.toMatch(/mobile_authorizations/); expect(text).not.toMatch(/restore\.sh/i); expect(text).not.toMatch(/registry/i);
    expect(text).not.toContain("m-authorized-before"); expect(text).not.toMatch(/SecretStore|\.ts:|at \w+ \(/);
  };

  it("pairing a new phone fails with a generic 503 and does NOT overwrite the corrupt file", async () => {
    const { publicKey, privateKey } = generateKeyPairSync("ed25519");
    const pk = (publicKey.export({ type: "spki", format: "der" }) as Buffer).subarray(-32).toString("base64");
    const code = ((await (await post("/v1/pairing/codes", undefined, { authorization: `Bearer ${ownerToken}` })).json()) as { code: string }).code;
    const ch = (await (await post("/v1/pairing/challenge", { pairingCode: code, mobilePublicKeyBase64: pk })).json()) as { challengeId: string; challengeBytes: string };
    const res = await post("/v1/pairing/verify", { challengeId: ch.challengeId, signatureBase64: nodeSign(null, Buffer.from(ch.challengeBytes, "base64"), privateKey).toString("base64") });
    const text = await res.text();
    expect(res.status).toBe(503);
    noLeak(text);
    expect(store.get("mobile_authorizations")).toBe(CORRUPT);       // evidence preserved: nothing was written
  });

  it("listing paired phones fails generically (admin route), and leaks nothing", async () => {
    const res = await fetch(`${base}/v1/pairing/mobiles`, { headers: { authorization: `Bearer ${ownerToken}` } });
    expect(res.status).toBeGreaterThanOrEqual(500);
    noLeak(await res.text());
  });

  it("revoking fails generically and does not write", async () => {
    const res = await post("/v1/pairing/mobiles/m-authorized-before/revoke", {}, { authorization: `Bearer ${ownerToken}` });
    expect(res.status).toBeGreaterThanOrEqual(500);
    noLeak(await res.text());
    expect(store.get("mobile_authorizations")).toBe(CORRUPT);
  });

  it("a phone that WAS authorized before the corruption is DENIED (refresh is refused like any unknown phone)", async () => {
    const ch = await post("/v1/pairing/refresh/challenge", { mobileId: "m-authorized-before" });
    expect(ch.status).toBe(200);                                    // decoy nonce: the route is not an oracle for which ids exist
    const res = await post("/v1/pairing/refresh", { mobileId: "m-authorized-before", nonce: ((await ch.json()) as { nonce: string }).nonce, signatureBase64: "AAAA" });
    expect(res.status).toBe(401);
    noLeak(await res.text());
  });

  it("the gateway itself keeps serving (a corrupt phone registry must not brick the Hub)", async () => {
    expect((await fetch(`${base}/healthz`)).status).toBe(200);
  });
});
