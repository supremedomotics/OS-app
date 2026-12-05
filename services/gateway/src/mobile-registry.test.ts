import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { MobileAuthorizationRegistry, MobileRegistryCorruptError, type MobileAuthorizationRecord } from "./mobile-pairing.js";
import { SecretDurabilityError, createSecretStore, type SecretStore, type WriteReceipt } from "./secrets.js";

/**
 * (§ F2/F3 Phase 1, iteration 4) The Mobile authorization registry.
 *  - touchLastSeen used to rewrite + fsync the WHOLE registry on every authenticated request;
 *  - a corrupt file was treated as an empty registry and then overwritten by the next write (silently dropping every
 *    revocation and authorization).
 * Now: cached; revocations/pairings persist immediately; last-seen is debounced; corruption FAILS CLOSED and the file is
 * never touched.
 */
let dir = "";
const FLUSH = 60_000;
beforeEach(() => { dir = mkdtempSync(join(tmpdir(), "supreme-reg-")); vi.useFakeTimers(); vi.setSystemTime(new Date("2026-12-03T10:00:00Z")); });
afterEach(() => { vi.useRealTimers(); rmSync(dir, { recursive: true, force: true }); vi.restoreAllMocks(); });

const file = () => join(dir, "mobile_authorizations");
const rec = (id: string, over: Partial<MobileAuthorizationRecord> = {}): MobileAuthorizationRecord => ({
  mobileId: id, publicKeyBase64: `PK-${id}`, hubId: "hub-1", projectId: "proj-1", label: "Phone", pairedAt: "2026-12-01T00:00:00Z",
  lastSeenAt: null, revoked: false, revokedAt: null, ...over,
});
/** A store that counts and can fail writes, over the real file store. */
function spyStore(): SecretStore & { sets: number; failNext: Error | null } {
  const real = createSecretStore(dir);
  const s = {
    sets: 0, failNext: null as Error | null,
    get: (n: string) => real.get(n),
    set(n: string, v: string): WriteReceipt | void { s.sets++; if (s.failNext) { const e = s.failNext; s.failNext = null; throw e; } return real.set(n, v); },
    assertPermissions: real.assertPermissions?.bind(real), assertWritable: real.assertWritable?.bind(real),
  };
  return s as SecretStore & { sets: number; failNext: Error | null };
}

describe("behaviour that must be preserved", () => {
  it("pair, find, list, revoke, isAuthorized — with Hub/project isolation", () => {
    const r = new MobileAuthorizationRegistry(createSecretStore(dir));
    r.upsert(rec("m1")); r.upsert(rec("m2", { projectId: "other" }));
    expect(r.list().map((x) => x.mobileId).sort()).toEqual(["m1", "m2"]);
    expect(r.isAuthorized("m1", "hub-1", "proj-1")).toBe(true);
    expect(r.isAuthorized("m1", "hub-2", "proj-1")).toBe(false);  // another Hub
    expect(r.isAuthorized("m2", "hub-1", "proj-1")).toBe(false);  // another project
    expect(r.isAuthorized("nope", "hub-1", "proj-1")).toBe(false);
    expect(r.revoke("m1", "2026-12-03T10:00:01Z")).toBe(true);
    expect(r.isAuthorized("m1", "hub-1", "proj-1")).toBe(false);
    expect(r.revoke("missing", "x")).toBe(false);
    r.upsert(rec("m1", { label: "Re-paired" }));              // upsert replaces
    expect(r.find("m1")?.label).toBe("Re-paired");
  });
  it("list()/find() return copies: mutating them cannot change the registry", () => {
    const r = new MobileAuthorizationRegistry(createSecretStore(dir));
    r.upsert(rec("m1"));
    r.list()[0]!.revoked = true; r.find("m1")!.label = "tampered";
    expect(r.isAuthorized("m1", "hub-1", "proj-1")).toBe(true);
    expect(r.find("m1")?.label).toBe("Phone");
  });
  it("a registry written by the OLD code (the live Hub's shape, extra fields included) loads", () => {
    writeFileSync(file(), JSON.stringify([{ ...rec("legacy1", { lastSeenAt: "2026-12-02T10:54:46.914Z" }), futureField: 1 }, rec("legacy2", { revoked: true, revokedAt: "2026-11-01T00:00:00Z" })]), { mode: 0o600 });
    const r = new MobileAuthorizationRegistry(createSecretStore(dir));
    expect(r.status()).toBe("ok");
    expect(r.list()).toHaveLength(2);
    expect(r.isAuthorized("legacy1", "hub-1", "proj-1")).toBe(true);
    expect(r.isAuthorized("legacy2", "hub-1", "proj-1")).toBe(false);
  });
  it("an ABSENT file is a normal first boot (empty), and the first pairing creates it", () => {
    const r = new MobileAuthorizationRegistry(createSecretStore(dir));
    expect(r.status()).toBe("ok"); expect(r.list()).toEqual([]);
    r.upsert(rec("m1"));
    expect(JSON.parse(readFileSync(file(), "utf8"))).toHaveLength(1);
  });
  it("works with the in-memory store (dev/tests)", () => {
    const r = new MobileAuthorizationRegistry(createSecretStore(undefined));
    r.upsert(rec("m1")); r.touchLastSeen("m1", "2026-12-03T10:00:05Z");
    expect(r.find("m1")?.lastSeenAt).toBe("2026-12-03T10:00:05Z");
  });
});

describe("pairing and revocation persist IMMEDIATELY and durably", () => {
  it("a revocation survives a crash the instant revoke() returns", () => {
    const s = spyStore(); const r = new MobileAuthorizationRegistry(s);
    r.upsert(rec("m1")); r.revoke("m1", "2026-12-03T10:00:01Z");
    // 'crash': no dispose, no timers run
    const after = new MobileAuthorizationRegistry(createSecretStore(dir));
    expect(after.isAuthorized("m1", "hub-1", "proj-1")).toBe(false);
    expect(after.find("m1")?.revokedAt).toBe("2026-12-03T10:00:01Z");
  });
  it("a failed write is EXPLICIT and leaves the in-memory registry unchanged (no phantom authorization)", () => {
    const s = spyStore(); const r = new MobileAuthorizationRegistry(s);
    r.upsert(rec("m1"));
    s.failNext = Object.assign(new Error("EIO"), { code: "EIO" });
    expect(() => r.upsert(rec("m2"))).toThrow();
    expect(r.find("m2")).toBeUndefined();
    expect(r.list().map((x) => x.mobileId)).toEqual(["m1"]);
    s.failNext = Object.assign(new Error("EIO"), { code: "EIO" });
    expect(() => r.revoke("m1", "x")).toThrow();
    expect(r.isAuthorized("m1", "hub-1", "proj-1")).toBe(true);   // the revoke did not happen, and the caller was told
  });
  it("a write that landed but is not confirmed durable (committed:true): the registry reflects the file AND the caller is told", () => {
    const s = spyStore(); const r = new MobileAuthorizationRegistry(s);
    r.upsert(rec("m1"));
    s.failNext = new SecretDurabilityError("mobile_authorizations", true, "directory sync failed");
    const realSet = s.set.bind(s);
    // emulate: file really replaced, then the durability step failed
    s.set = (n: string, v: string) => { realSet(n, v); throw new SecretDurabilityError(n, true, "directory sync failed"); };
    expect(() => r.revoke("m1", "2026-12-03T10:00:09Z")).toThrow(SecretDurabilityError);
    expect(r.isAuthorized("m1", "hub-1", "proj-1")).toBe(false);   // fail SAFE: revocation applied
  });
});

describe("touchLastSeen is debounced", () => {
  it("is visible to readers IMMEDIATELY but does not write to disk per request", () => {
    const s = spyStore(); const r = new MobileAuthorizationRegistry(s);
    r.upsert(rec("m1")); const base = s.sets;
    for (let i = 0; i < 1000; i++) r.touchLastSeen("m1", `2026-12-03T10:00:${String(i % 60).padStart(2, "0")}Z`);
    expect(r.find("m1")?.lastSeenAt).toBe("2026-12-03T10:00:39Z");   // last touch (i=999 -> 39)
    expect(s.sets - base).toBe(0);                                    // nothing written yet
  });
  it("one trailing write per interval carries the LATEST value; quiet periods write nothing", () => {
    const s = spyStore(); const r = new MobileAuthorizationRegistry(s);
    r.upsert(rec("m1")); const base = s.sets;
    r.touchLastSeen("m1", "2026-12-03T10:00:05Z"); r.touchLastSeen("m1", "2026-12-03T10:00:50Z");
    vi.advanceTimersByTime(FLUSH - 1); expect(s.sets - base).toBe(0);
    vi.advanceTimersByTime(2);        expect(s.sets - base).toBe(1);
    expect(JSON.parse(readFileSync(file(), "utf8"))[0].lastSeenAt).toBe("2026-12-03T10:00:50Z");
    vi.advanceTimersByTime(10 * FLUSH); expect(s.sets - base).toBe(1);   // nothing dirty -> nothing written
  });
  it("sustained traffic writes at most once per interval (write amplification bounded)", () => {
    const s = spyStore(); const r = new MobileAuthorizationRegistry(s);
    r.upsert(rec("m1")); const base = s.sets;
    for (let sec = 0; sec < 600; sec++) { r.touchLastSeen("m1", new Date(Date.now()).toISOString()); vi.advanceTimersByTime(1000); }
    expect(s.sets - base).toBeLessThanOrEqual(10 + 1);                    // 600 s of per-second requests => ~10 writes, not 600
  });
  it("pairing/revocation persist any pending last-seen along with themselves (nothing is lost or reordered)", () => {
    const s = spyStore(); const r = new MobileAuthorizationRegistry(s);
    r.upsert(rec("m1")); r.touchLastSeen("m1", "2026-12-03T10:00:07Z");
    r.upsert(rec("m2"));
    const onDisk = JSON.parse(readFileSync(file(), "utf8")) as MobileAuthorizationRecord[];
    expect(onDisk.find((x) => x.mobileId === "m1")?.lastSeenAt).toBe("2026-12-03T10:00:07Z");
    const base = s.sets; vi.advanceTimersByTime(5 * FLUSH); expect(s.sets - base).toBe(0);   // already persisted: no redundant flush
  });
  it("dispose() flushes the pending last-seen (graceful shutdown)", () => {
    const s = spyStore(); const r = new MobileAuthorizationRegistry(s);
    r.upsert(rec("m1")); r.touchLastSeen("m1", "2026-12-03T10:00:30Z");
    r.dispose();
    expect(JSON.parse(readFileSync(file(), "utf8"))[0].lastSeenAt).toBe("2026-12-03T10:00:30Z");
    vi.advanceTimersByTime(10 * FLUSH);                                   // and no timer survives disposal
  });
  it("CRASH recovery: unflushed last-seen is lost (bounded by the interval) but NO authorization or revocation is", () => {
    const s = spyStore(); const r = new MobileAuthorizationRegistry(s);
    r.upsert(rec("m1", { lastSeenAt: "2026-12-03T09:00:00Z" })); r.upsert(rec("m2")); r.revoke("m2", "2026-12-03T10:00:01Z");
    r.touchLastSeen("m1", "2026-12-03T10:00:30Z");
    const after = new MobileAuthorizationRegistry(createSecretStore(dir));   // process killed: no dispose, timer never fired
    expect(after.find("m1")?.lastSeenAt).toBe("2026-12-03T09:00:00Z");
    expect(after.isAuthorized("m1", "hub-1", "proj-1")).toBe(true);
    expect(after.isAuthorized("m2", "hub-1", "proj-1")).toBe(false);
  });
  it("a failing flush never breaks the request path, stays dirty, is reported, and succeeds once storage recovers", () => {
    const err = vi.spyOn(console, "error").mockImplementation(() => {});
    const s = spyStore(); const r = new MobileAuthorizationRegistry(s);
    r.upsert(rec("m1"));
    r.touchLastSeen("m1", "2026-12-03T10:00:30Z");
    s.failNext = Object.assign(new Error("EACCES"), { code: "EACCES" });
    expect(() => vi.advanceTimersByTime(FLUSH + 1)).not.toThrow();
    expect(err).toHaveBeenCalled();
    expect(JSON.parse(readFileSync(file(), "utf8"))[0].lastSeenAt).toBe(null);   // not persisted yet
    vi.advanceTimersByTime(FLUSH + 1);                                            // retried
    expect(JSON.parse(readFileSync(file(), "utf8"))[0].lastSeenAt).toBe("2026-12-03T10:00:30Z");
  });
  it("touching an unknown or revoked id is harmless", () => {
    const s = spyStore(); const r = new MobileAuthorizationRegistry(s);
    r.upsert(rec("m1")); const base = s.sets;
    r.touchLastSeen("ghost", "2026-12-03T10:00:30Z"); vi.advanceTimersByTime(2 * FLUSH);
    expect(s.sets - base).toBe(0);
  });
});

describe("a corrupt registry FAILS CLOSED and is never overwritten", () => {
  const good = JSON.stringify([rec("victim-authorized")]);
  const corrupt: Array<[string, string]> = [
    ["truncated JSON (power loss)", good.slice(0, 40)],
    ["an EMPTY file (the old code called this 'no authorizations')", ""],
    ["whitespace only", "  \n"],
    ["JSON null", "null"],
    ["a JSON object, not a list", "{}"],
    ["a record missing mobileId", JSON.stringify([{ ...rec("x"), mobileId: undefined }])],
    ["a record with a non-boolean 'revoked' (could read as not revoked)", JSON.stringify([{ ...rec("x"), revoked: "false" }])],
    ["a non-object element", JSON.stringify([rec("a"), 7])],
    ["duplicate mobileIds (one revoked, one not: ambiguous)", JSON.stringify([rec("dup"), rec("dup", { revoked: true })])],
    ["garbage bytes", "\u0000\u0001garbage"],
  ];
  for (const [name, content] of corrupt) {
    it(`${name}: deny-all, explicit errors, file byte-identical after every operation`, () => {
      writeFileSync(file(), content, { mode: 0o600 });
      const err = vi.spyOn(console, "error").mockImplementation(() => {});
      const s = spyStore(); const r = new MobileAuthorizationRegistry(s);
      expect(r.status()).toBe("corrupt");
      expect(err).toHaveBeenCalled();                                       // loudly reported
      expect(r.isAuthorized("victim-authorized", "hub-1", "proj-1")).toBe(false);
      expect(r.find("victim-authorized")).toBeUndefined();
      expect(() => r.list()).toThrow(MobileRegistryCorruptError);
      expect(() => r.upsert(rec("new"))).toThrow(MobileRegistryCorruptError);
      expect(() => r.revoke("victim-authorized", "x")).toThrow(MobileRegistryCorruptError);
      expect(() => r.touchLastSeen("victim-authorized", "x")).not.toThrow();
      vi.advanceTimersByTime(5 * FLUSH); r.dispose();
      expect(s.sets).toBe(0);                                               // not a single write was attempted
      expect(readFileSync(file(), "utf8")).toBe(content);                    // the evidence is preserved
    });
  }
  it("the error message is actionable and never contains registry contents", () => {
    writeFileSync(file(), JSON.stringify([rec("m-SECRET-ID")]).slice(0, 30), { mode: 0o600 });
    vi.spyOn(console, "error").mockImplementation(() => {});
    const r = new MobileAuthorizationRegistry(createSecretStore(dir));
    let msg = ""; try { r.list(); } catch (e) { msg = (e as Error).message; }
    expect(msg).toMatch(/mobile_authorizations/); expect(msg).toMatch(/restore/i); expect(msg).not.toContain("m-SECRET-ID"); expect(msg).not.toContain("PK-");
  });
});
