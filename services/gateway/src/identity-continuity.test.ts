import { mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { generateHubIdentity, publicKeyFingerprint } from "@supreme/hub-identity";
import { HubIdentityFaultError, IdentityContinuityError, loadOrCreateHubIdentity, loadOrCreateHubIdentityDetailed } from "./hub-agent.js";
import { AppContext } from "./context.js";
import { loadConfig } from "./config.js";
import { createSecretStore, type SecretStore, type WriteReceipt } from "./secrets.js";

/**
 * (§ F2/F3 Phase 1, iteration 4) Identity CONTINUITY. A commissioned Hub must never silently become a different Hub:
 * a regenerated identity strands every paired phone and the cloud registry entry. The guard is an ANCHOR — the public
 * facts of the identity (hubUuid + fingerprint, no key material) recorded in the secrets directory the first time an
 * identity exists. It deliberately does NOT live in (or depend on) the database: restoring an older database, or a fresh
 * one, cannot reset it.
 */
let dir = "";
const ID = () => join(dir, "hub_identity");
const ANCHOR = () => join(dir, "hub_identity_anchor");
beforeEach(() => { dir = mkdtempSync(join(tmpdir(), "supreme-cont-")); delete process.env.SUPREME_ACCEPT_IDENTITY_FINGERPRINT; });
afterEach(() => { rmSync(dir, { recursive: true, force: true }); vi.restoreAllMocks(); delete process.env.SUPREME_ACCEPT_IDENTITY_FINGERPRINT; });
const store = () => createSecretStore(dir);
const put = (p: string, body: string) => writeFileSync(p, body, { mode: 0o600 });
const quiet = () => { vi.spyOn(console, "warn").mockImplementation(() => {}); vi.spyOn(console, "error").mockImplementation(() => {}); };

describe("first boot records the anchor", () => {
  it("creates the identity AND an anchor carrying only public facts", () => {
    quiet();
    const r = loadOrCreateHubIdentityDetailed(store());
    expect(r.origin).toBe("created");
    const a = JSON.parse(readFileSync(ANCHOR(), "utf8"));
    expect(a).toMatchObject({ v: 1, hubUuid: r.identity.hubUuid, fingerprint: publicKeyFingerprint(r.identity.publicKey) });
    const raw = readFileSync(ANCHOR(), "utf8");
    expect(raw).not.toContain("PRIVATE KEY"); expect(raw).not.toContain("BEGIN PUBLIC KEY");
    expect(statSync(ANCHOR()).mode & 0o777).toBe(0o600);
  });
  it("a second boot verifies against it and rewrites nothing", () => {
    quiet(); loadOrCreateHubIdentity(store());
    const inode = statSync(ANCHOR()).ino;
    const r = loadOrCreateHubIdentityDetailed(store());
    expect(r.origin).toBe("existing"); expect(r.anchor).toBe("verified");
    expect(statSync(ANCHOR()).ino).toBe(inode);
  });
});

describe("a missing identity is never silently regenerated", () => {
  it("anchor present, identity file gone -> refuses; creates nothing; the anchor is untouched", () => {
    quiet(); const first = loadOrCreateHubIdentity(store());
    const anchorBefore = readFileSync(ANCHOR(), "utf8");
    rmSync(ID());
    let err: unknown; try { loadOrCreateHubIdentity(store()); } catch (e) { err = e; }
    expect(err).toBeInstanceOf(IdentityContinuityError);
    expect((err as IdentityContinuityError).reason).toBe("identity_missing");
    expect((err as Error).message).toContain(publicKeyFingerprint(first.publicKey));   // public: tells the installer WHICH identity must be restored
    expect((err as Error).message).not.toContain("PRIVATE");
    expect(readdirSync(dir).sort()).toEqual(["hub_identity_anchor"]);                   // nothing was generated
    expect(readFileSync(ANCHOR(), "utf8")).toBe(anchorBefore);
  });
  it("repeated boots keep refusing (it is not a one-shot)", () => {
    quiet(); loadOrCreateHubIdentity(store()); rmSync(ID());
    for (let i = 0; i < 3; i++) expect(() => loadOrCreateHubIdentity(store())).toThrow(IdentityContinuityError);
    expect(readdirSync(dir)).toEqual(["hub_identity_anchor"]);
  });
  it("RESTORING AN OLDER/FRESH DATABASE cannot bypass it: at the application-context level, with a brand-new empty database, startup still refuses", async () => {
    quiet(); loadOrCreateHubIdentity(store()); rmSync(ID());       // identity lost, anchor survives
    // AppContext here has a FRESH in-memory database (nothing recorded in it about any identity) — exactly what an older/blank restore looks like.
    await expect(AppContext.create(loadConfig({ SUPREME_LOG_LEVEL: "silent" }), { secrets: store() })).rejects.toBeInstanceOf(IdentityContinuityError);
    expect(readdirSync(dir)).toEqual(["hub_identity_anchor"]);
  });
  it("the guard does not need, read, or write any database: it is decided by the secrets directory alone", () => {
    quiet(); loadOrCreateHubIdentity(store()); rmSync(ID());
    // The loader's only inputs are the store and the clock — there is no DB parameter to restore or reset.
    expect(loadOrCreateHubIdentity.length).toBeLessThanOrEqual(2);
    expect(() => loadOrCreateHubIdentity(store())).toThrow(IdentityContinuityError);
  });
});

describe("an identity that is not the commissioned one is refused", () => {
  it("a DIFFERENT valid identity in place of the original (a migration/restore that overwrote it) -> refused, both files untouched", () => {
    quiet(); const orig = loadOrCreateHubIdentity(store());
    const other = generateHubIdentity(); put(ID(), JSON.stringify(other));
    const idBefore = readFileSync(ID(), "utf8"), anchorBefore = readFileSync(ANCHOR(), "utf8");
    let err: unknown; try { loadOrCreateHubIdentity(store()); } catch (e) { err = e; }
    expect(err).toBeInstanceOf(IdentityContinuityError);
    expect((err as IdentityContinuityError).reason).toBe("identity_changed");
    expect((err as Error).message).toContain(publicKeyFingerprint(orig.publicKey));
    expect((err as Error).message).toContain(publicKeyFingerprint(other.publicKey));
    expect(readFileSync(ID(), "utf8")).toBe(idBefore); expect(readFileSync(ANCHOR(), "utf8")).toBe(anchorBefore);
  });
  it("same hubUuid but a different KEY is still refused (the fingerprint is what binds)", () => {
    quiet(); const orig = loadOrCreateHubIdentity(store());
    const forged = { ...generateHubIdentity(), hubUuid: orig.hubUuid }; put(ID(), JSON.stringify(forged));
    expect(() => loadOrCreateHubIdentity(store())).toThrow(IdentityContinuityError);
  });
  it("a corrupt identity is a FAULT, not a continuity question, and is never regenerated", () => {
    quiet(); loadOrCreateHubIdentity(store()); put(ID(), '{"hubUuid":"x","pub');
    expect(() => loadOrCreateHubIdentity(store())).toThrow(HubIdentityFaultError);
    expect(readFileSync(ID(), "utf8")).toBe('{"hubUuid":"x","pub');
  });
});

describe("a corrupt anchor fails closed", () => {
  for (const [name, body] of [["truncated JSON", '{"v":1,"hubUu'], ["empty", ""], ["wrong shape", '{"v":1}'], ["an array", "[]"], ["wrong version", '{"v":2,"hubUuid":"a","fingerprint":"b","createdAt":"c"}']] as const) {
    it(`${name}: refused (never treated as 'no anchor'), identity and anchor untouched`, () => {
      quiet(); loadOrCreateHubIdentity(store()); put(ANCHOR(), body);
      const idBefore = readFileSync(ID(), "utf8");
      let err: unknown; try { loadOrCreateHubIdentity(store()); } catch (e) { err = e; }
      expect(err).toBeInstanceOf(IdentityContinuityError);
      expect((err as IdentityContinuityError).reason).toBe("anchor_corrupt");
      expect(readFileSync(ANCHOR(), "utf8")).toBe(body); expect(readFileSync(ID(), "utf8")).toBe(idBefore);
    });
  }
  it("a corrupt anchor with the identity ALSO missing still creates no identity", () => {
    quiet(); put(ANCHOR(), '{"v":1,"hubUu');
    expect(() => loadOrCreateHubIdentity(store())).toThrow(IdentityContinuityError);
    expect(readdirSync(dir)).toEqual(["hub_identity_anchor"]);
  });
});

describe("hubs commissioned BEFORE this guard existed are not locked out", () => {
  it("an existing identity with no anchor is accepted unchanged and the anchor is recorded (once, loudly)", () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    const id = generateHubIdentity(); put(ID(), JSON.stringify(id));
    const r = loadOrCreateHubIdentityDetailed(store());
    expect(r.identity).toEqual(id); expect(r.origin).toBe("existing"); expect(r.anchor).toBe("recorded");
    expect(readFileSync(ID(), "utf8")).toBe(JSON.stringify(id));
    expect(JSON.parse(readFileSync(ANCHOR(), "utf8")).fingerprint).toBe(publicKeyFingerprint(id.publicKey));
    expect(warn).toHaveBeenCalledTimes(1);
    expect(loadOrCreateHubIdentityDetailed(store()).anchor).toBe("verified");
  });
});

describe("a deliberate identity change needs the NEW fingerprint spelled out", () => {
  it("matching SUPREME_ACCEPT_IDENTITY_FINGERPRINT: accepted, anchor rewritten, loudly", () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {}); vi.spyOn(console, "error").mockImplementation(() => {});
    loadOrCreateHubIdentity(store());
    const other = generateHubIdentity(); put(ID(), JSON.stringify(other));
    process.env.SUPREME_ACCEPT_IDENTITY_FINGERPRINT = publicKeyFingerprint(other.publicKey);
    const r = loadOrCreateHubIdentityDetailed(store());
    expect(r.identity).toEqual(other); expect(r.anchor).toBe("accepted-change");
    expect(JSON.parse(readFileSync(ANCHOR(), "utf8")).fingerprint).toBe(publicKeyFingerprint(other.publicKey));
    expect(warn.mock.calls.map((c) => String(c[0])).join("\n")).toMatch(/identity change/i);
    delete process.env.SUPREME_ACCEPT_IDENTITY_FINGERPRINT;
    expect(loadOrCreateHubIdentityDetailed(store()).anchor).toBe("verified");      // and it stays accepted without the variable
  });
  for (const [name, value] of [["the OLD fingerprint", "OLD"], ["a wrong value", "deadbeefdeadbeefdeadbeefdeadbeef"], ["empty", ""], ["a prefix of the right one", "PREFIX"]] as const) {
    it(`${name}: refused`, () => {
      quiet(); loadOrCreateHubIdentity(store());
      const old = JSON.parse(readFileSync(ANCHOR(), "utf8")).fingerprint as string;
      const other = generateHubIdentity(); put(ID(), JSON.stringify(other));
      process.env.SUPREME_ACCEPT_IDENTITY_FINGERPRINT = value === "OLD" ? old : value === "PREFIX" ? publicKeyFingerprint(other.publicKey).slice(0, 12) : value;
      expect(() => loadOrCreateHubIdentity(store())).toThrow(IdentityContinuityError);
      expect(JSON.parse(readFileSync(ANCHOR(), "utf8")).fingerprint).toBe(old);
    });
  }
  it("the acceptance variable can NOT resurrect a missing identity (it only blesses an identity that exists)", () => {
    quiet(); loadOrCreateHubIdentity(store()); rmSync(ID());
    process.env.SUPREME_ACCEPT_IDENTITY_FINGERPRINT = "anything";
    expect(() => loadOrCreateHubIdentity(store())).toThrow(IdentityContinuityError);
    expect(readdirSync(dir)).toEqual(["hub_identity_anchor"]);
  });
});

describe("failures are explicit", () => {
  it("if the anchor cannot be written on first boot the boot FAILS (an unanchored new identity must not run), and the next boot heals", () => {
    quiet();
    const real = store();
    const flaky: SecretStore = {
      get: (n) => real.get(n),
      set(n, v): WriteReceipt | void { if (n === "hub_identity_anchor") throw Object.assign(new Error("EIO"), { code: "EIO" }); return real.set(n, v); },
    };
    expect(() => loadOrCreateHubIdentity(flaky)).toThrow();
    const r = loadOrCreateHubIdentityDetailed(store());      // storage recovered: identity exists, anchor missing -> recorded
    expect(r.origin).toBe("existing"); expect(r.anchor).toBe("recorded");
  });
  it("works with the in-memory store (dev/tests)", () => {
    quiet(); const s = createSecretStore(undefined);
    const a = loadOrCreateHubIdentityDetailed(s); const b = loadOrCreateHubIdentityDetailed(s);
    expect(b.identity).toEqual(a.identity); expect(b.anchor).toBe("verified");
  });
});
