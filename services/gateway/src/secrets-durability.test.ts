import { mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * (§ F2/F3 Phase 1, iteration 3) Crash durability of the atomic secret write, by injecting a failure
 * at each stage and recording the order of filesystem operations. The previous valid secret must
 * survive every failure, no temp file may be left holding secret bytes, and the sequence must be
 * create-exclusively → chmod → write → fsync → close → rename → directory fsync.
 */
const h = vi.hoisted(() => ({
  log: [] as string[],
  fail: null as null | { op: string; err: NodeJS.ErrnoException; nth?: number },
  seen: {} as Record<string, number>,
  corruptRead: false,
  onFirstWrite: null as null | (() => void),
}));

vi.mock("node:fs", async (orig) => {
  const real = await orig<typeof import("node:fs")>();
  const wrap = <K extends keyof typeof real>(name: K) =>
    ((...args: unknown[]) => {
      const n = (h.seen[name as string] = (h.seen[name as string] ?? 0) + 1);
      const detail = name === "openSync" ? ` ${String(args[1])}` : "";
      h.log.push(`${String(name)}${detail}`);
      if (h.fail && h.fail.op === name && (h.fail.nth ?? 1) === n) throw h.fail.err;
      return (real[name] as (...a: unknown[]) => unknown)(...args);
    }) as (typeof real)[K];
  return {
    ...real,
    openSync: wrap("openSync"),
    fchmodSync: wrap("fchmodSync"),
    writeSync: ((...args: unknown[]) => {
      if (h.onFirstWrite) { const f = h.onFirstWrite; h.onFirstWrite = null; f(); }
      return (wrap("writeSync") as (...a: unknown[]) => number)(...args);
    }) as typeof real.writeSync,
    fsyncSync: wrap("fsyncSync"),
    closeSync: wrap("closeSync"),
    renameSync: wrap("renameSync"),
    readSync: ((...args: unknown[]) => {
      h.log.push("readSync");
      if (h.fail && h.fail.op === "readSync") throw h.fail.err;
      const n = (real.readSync as (...a: unknown[]) => number)(...args);
      if (h.corruptRead && n > 0) (args[1] as Buffer)[0] = ((args[1] as Buffer)[0] ?? 0) ^ 0xff; // a disk that returns wrong bytes
      return n;
    }) as typeof real.readSync,
  };
});

import { SecretDirectoryNotWritableError, SecretDurabilityError, createSecretStore, type WriteReceipt } from "./secrets.js";
import { loadOrCreateHubIdentityDetailed } from "./hub-agent.js";
import { generateHubIdentity, publicKeyFingerprint } from "@supreme/hub-identity";

let dir = "";
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "supreme-dur-"));
  h.log.length = 0;
  h.fail = null;
  h.seen = {};
  h.corruptRead = false;
});
afterEach(() => rmSync(dir, { recursive: true, force: true }));

const errno = (code: string): NodeJS.ErrnoException => Object.assign(new Error(code), { code });
const seedOriginal = () => {
  writeFileSync(join(dir, "hub_identity"), "ORIGINAL", { mode: 0o600 });
  h.log.length = 0;
  h.seen = {};
};
const files = () => readdirSync(dir).sort();

describe("atomic secret write — ordering", () => {
  it("creates exclusively with 0600, makes it private BEFORE writing, fsyncs BEFORE rename, renames BEFORE the directory fsync", () => {
    createSecretStore(dir).set("hub_identity", "v");
    const ops = h.log;
    const iOpen = ops.findIndex((o) => o.startsWith("openSync"));
    const iChmod = ops.indexOf("fchmodSync");
    const iWrite = ops.indexOf("writeSync");
    const iFsync = ops.indexOf("fsyncSync");
    const iReadBack = ops.indexOf("readSync");
    const iRename = ops.indexOf("renameSync");
    const iDirFsync = ops.lastIndexOf("fsyncSync");
    expect(ops[iOpen]).toMatch(/openSync wx/); // exclusive: never reuse or follow an existing temp path
    expect(iChmod).toBeGreaterThan(iOpen);
    expect(iWrite).toBeGreaterThan(iChmod); // private before any secret byte is written
    expect(iFsync).toBeGreaterThan(iWrite); // contents durable before the name flips
    expect(iReadBack).toBeGreaterThan(iFsync); // what the disk now holds is read back and compared...
    expect(iRename).toBeGreaterThan(iReadBack); // ...BEFORE the name flips: a bad write never replaces a good secret
    expect(iRename).toBeGreaterThan(iFsync);
    expect(iDirFsync).toBeGreaterThan(iRename); // the rename itself is made durable
    expect(iDirFsync).not.toBe(iFsync); // a second fsync, on the directory
  });
});

describe("atomic secret write — failure at each stage leaves the previous secret intact", () => {
  const stages: Array<[string, string, string, number?]> = [
    ["creating the temp file (EACCES)", "openSync", "EACCES"],
    ["creating the temp file (EEXIST — temp path already taken)", "openSync", "EEXIST"],
    ["making the temp file private", "fchmodSync", "EPERM"],
    ["writing (disk full)", "writeSync", "ENOSPC"],
    ["flushing to disk", "fsyncSync", "EIO", 1],
    ["renaming over the target", "renameSync", "EXDEV"],
  ];
  for (const [label, op, code, nth] of stages) {
    it(`${label}: throws, ORIGINAL survives, no stray temp file`, () => {
      seedOriginal();
      h.fail = { op, err: errno(code), nth };
      expect(() => createSecretStore(dir).set("hub_identity", "REPLACEMENT")).toThrow();
      h.fail = null;
      expect(readFileSync(join(dir, "hub_identity"), "utf8")).toBe("ORIGINAL");
      expect(files()).toEqual(["hub_identity"]);
    });
  }

  it("a directory-fsync refusal (filesystems that do not support it) is NOT an error: the new value is in place", () => {
    seedOriginal();
    // The second fsyncSync call is the directory's.
    h.fail = { op: "fsyncSync", err: errno("EINVAL"), nth: 2 };
    expect(() => createSecretStore(dir).set("hub_identity", "NEW")).not.toThrow();
    h.fail = null;
    expect(readFileSync(join(dir, "hub_identity"), "utf8")).toBe("NEW");
    expect(files()).toEqual(["hub_identity"]);
  });
});

describe("a stray temp file can never be mistaken for a secret", () => {
  it("the temp name is not a valid secret name, so get()/set() can never address it", () => {
    const store = createSecretStore(dir);
    store.set("hub_identity", "v");
    writeFileSync(join(dir, "hub_identity.tmp-1-abc"), "half-written");
    expect(() => store.get("hub_identity.tmp-1-abc")).toThrow(/invalid secret name/);
    expect(store.get("hub_identity")).toBe("v");
  });

  it("a leftover temp file from a crash does not block the next write", () => {
    writeFileSync(join(dir, "hub_identity.tmp-1-abc"), "leftover");
    createSecretStore(dir).set("hub_identity", "v");
    expect(createSecretStore(dir).get("hub_identity")).toBe("v");
  });
});

describe("durability outcomes are distinguished, never conflated (§ F2/F3 iteration 3.1)", () => {
  const RECEIPT_OK: WriteReceipt = { durable: true, directorySync: "ok" };

  it("a fully successful write reports durable", () => {
    expect(createSecretStore(dir).set("hub_identity", "v")).toEqual(RECEIPT_OK);
  });

  for (const code of ["EINVAL", "ENOTSUP", "EOPNOTSUPP", "ENOSYS"]) {
    it(`directory fsync unsupported (${code}): value in place, reported as NOT durable, no throw`, () => {
      seedOriginal();
      h.fail = { op: "fsyncSync", err: errno(code), nth: 2 };
      const r = createSecretStore(dir).set("hub_identity", "NEW");
      h.fail = null;
      expect(r).toEqual({ durable: false, directorySync: "unsupported" });
      expect(readFileSync(join(dir, "hub_identity"), "utf8")).toBe("NEW");
    });
  }

  for (const code of ["EIO", "ENOSPC", "EACCES", "EPERM", "EROFS"]) {
    it(`directory fsync REAL failure (${code}): throws SecretDurabilityError{committed:true}; the rename already happened`, () => {
      seedOriginal();
      h.fail = { op: "fsyncSync", err: errno(code), nth: 2 };
      let caught: unknown;
      try { createSecretStore(dir).set("hub_identity", "NEW"); } catch (e) { caught = e; }
      h.fail = null;
      expect(caught).toBeInstanceOf(SecretDurabilityError);
      expect((caught as SecretDurabilityError).committed).toBe(true);
      // Unavoidable: the previous file was replaced by the rename; it cannot be restored.
      expect(readFileSync(join(dir, "hub_identity"), "utf8")).toBe("NEW");
      expect(files()).toEqual(["hub_identity"]);
    });
  }

  it("cannot open the directory to sync it (EACCES) is a REAL failure, not 'unsupported'", () => {
    seedOriginal();
    // 1st openSync = temp file, 2nd = directory.
    h.fail = { op: "openSync", err: errno("EACCES"), nth: 2 };
    expect(() => createSecretStore(dir).set("hub_identity", "NEW")).toThrow(SecretDurabilityError);
    h.fail = null;
  });

  it("failure BEFORE rename (read-back I/O error): previous secret intact, no temp file, committed:false", () => {
    seedOriginal();
    h.fail = { op: "readSync", err: errno("EIO") };
    let caught: unknown;
    try { createSecretStore(dir).set("hub_identity", "NEW"); } catch (e) { caught = e; }
    h.fail = null;
    expect((caught as NodeJS.ErrnoException).code).toBe("EIO");
    expect(readFileSync(join(dir, "hub_identity"), "utf8")).toBe("ORIGINAL");
    expect(files()).toEqual(["hub_identity"]);
  });

  it("a disk that returns DIFFERENT bytes than were written is caught before rename: previous secret intact, committed:false", () => {
    seedOriginal();
    h.corruptRead = true;
    let caught: unknown;
    try { createSecretStore(dir).set("hub_identity", "NEW-VALUE"); } catch (e) { caught = e; }
    h.corruptRead = false;
    expect(caught).toBeInstanceOf(SecretDurabilityError);
    expect((caught as SecretDurabilityError).committed).toBe(false);
    expect(readFileSync(join(dir, "hub_identity"), "utf8")).toBe("ORIGINAL");
    expect(files()).toEqual(["hub_identity"]);
  });
});

describe("a first-boot identity is only called durable when it is (§ F2/F3 iteration 3.1)", () => {
  it("fully durable first boot → origin created, durability durable", () => {
    const r = loadOrCreateHubIdentityDetailed(createSecretStore(dir));
    expect(r.origin).toBe("created");
    expect(r.durability).toBe("durable");
  });

  it("directory fsync unsupported → the identity is returned but reported 'unconfirmed' and logged as an ERROR, never as durable", () => {
    const err = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      h.fail = { op: "fsyncSync", err: errno("EINVAL"), nth: 2 };
      const r = loadOrCreateHubIdentityDetailed(createSecretStore(dir));
      h.fail = null;
      expect(r.origin).toBe("created");
      expect(r.durability).toBe("unconfirmed");
      expect(err).toHaveBeenCalled();
      expect(String(err.mock.calls[0]![0])).toMatch(/not confirmed durable/i);
      expect(JSON.parse(readFileSync(join(dir, "hub_identity"), "utf8")).hubUuid).toBe(r.identity.hubUuid);
    } finally {
      err.mockRestore();
    }
  });

  it("directory fsync REAL failure → the Hub refuses to run on a non-durable root key: error thrown AND the just-created file removed", () => {
    h.fail = { op: "fsyncSync", err: errno("EIO"), nth: 2 };
    expect(() => loadOrCreateHubIdentityDetailed(createSecretStore(dir))).toThrow(SecretDurabilityError);
    h.fail = null;
    expect(files()).toEqual([]); // nothing left that a later boot could mistake for an established identity
  });

  it("a previously existing identity is never rewritten, so its durability is not in question", () => {
    const id = generateHubIdentity();
    writeFileSync(join(dir, "hub_identity"), JSON.stringify(id), { mode: 0o600 });
    // a Hub that already has its continuity anchor (the normal case): nothing at all is written on boot
    writeFileSync(join(dir, "hub_identity_anchor"), JSON.stringify({ v: 1, hubUuid: id.hubUuid, fingerprint: publicKeyFingerprint(id.publicKey), createdAt: "2026-01-01T00:00:00Z" }), { mode: 0o600 });
    h.log.length = 0;
    const r = loadOrCreateHubIdentityDetailed(createSecretStore(dir));
    expect(r.origin).toBe("existing");
    expect(r.identity).toEqual(id);
    expect(h.log).not.toContain("renameSync");
  });
});

describe("temp names never collide, even for the same pid in the same millisecond (§ F2/F3 iteration 3.1)", () => {
  it("a write that starts while another is in flight (re-entrancy, frozen clock) gets its own temp file and both finish cleanly", () => {
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-01-01T00:00:00Z"));
    try {
      const a = createSecretStore(dir);
      const b = createSecretStore(dir);
      h.onFirstWrite = () => { b.set("hub_credential", "B-VALUE"); }; // B runs entirely inside A's write
      a.set("hub_credential", "A-VALUE");
      expect(readFileSync(join(dir, "hub_credential"), "utf8")).toBe("A-VALUE"); // A renamed last
      expect(files()).toEqual(["hub_credential"]);
    } finally {
      vi.useRealTimers();
    }
  });
});

describe("an unwritable directory is told apart from other open failures (§ F2/F3 iteration 4)", () => {
  for (const code of ["EACCES", "EPERM", "EROFS"]) {
    it(`${code} when creating the temp file -> SecretDirectoryNotWritableError; previous secret intact, same inode, no temp`, () => {
      seedOriginal();
      const before = statSync(join(dir, "hub_identity")).ino;
      h.fail = { op: "openSync", err: errno(code) };
      let caught: unknown;
      try { createSecretStore(dir).set("hub_identity", "NEW"); } catch (e) { caught = e; }
      h.fail = null;
      expect(caught).toBeInstanceOf(SecretDirectoryNotWritableError);
      expect((caught as SecretDirectoryNotWritableError).committed).toBe(false);
      expect(readFileSync(join(dir, "hub_identity"), "utf8")).toBe("ORIGINAL");
      expect(statSync(join(dir, "hub_identity")).ino).toBe(before);   // never rewritten in place
      expect(files()).toEqual(["hub_identity"]);
    });
  }
  it("ENOSPC (a full disk, not a permission problem) is NOT mislabelled: it surfaces as itself", () => {
    seedOriginal();
    h.fail = { op: "openSync", err: errno("ENOSPC") };
    let caught: unknown;
    try { createSecretStore(dir).set("hub_identity", "NEW"); } catch (e) { caught = e; }
    h.fail = null;
    expect(caught).not.toBeInstanceOf(SecretDirectoryNotWritableError);
    expect((caught as NodeJS.ErrnoException).code).toBe("ENOSPC");
  });
  it("after a rename failure the original file is the SAME inode with the SAME bytes (no in-place fallback)", () => {
    seedOriginal();
    const before = statSync(join(dir, "hub_identity")).ino;
    h.fail = { op: "renameSync", err: errno("EXDEV") };
    expect(() => createSecretStore(dir).set("hub_identity", "NEW")).toThrow();
    h.fail = null;
    expect(statSync(join(dir, "hub_identity")).ino).toBe(before);
    expect(readFileSync(join(dir, "hub_identity"), "utf8")).toBe("ORIGINAL");
  });
});
