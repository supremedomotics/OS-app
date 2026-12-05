import { execFileSync } from "node:child_process";
import {
  chmodSync, chownSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, symlinkSync, writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import { generateHubIdentity } from "@supreme/hub-identity";
import { loadOrCreateHubIdentity } from "./hub-agent.js";
import { SecretPermissionError, assertSecretPermissions, createSecretStore, type PermissionVerdict, type SecretClass } from "./secrets.js";
import { MobileAuthorizationRegistry } from "./mobile-pairing.js";
import { resolveDriverSecretEncryptionKey } from "./bootstrap.js";
import { loadConfig } from "./config.js";

/**
 * (§ F2/F3 Phase 1, iteration 3) Private secrets (the Hub identity, the cloud credential, the Mobile
 * registry) must be owner-only. Startup inspects them on an opened descriptor (never by path after
 * the fact) so the check and any correction hit the SAME file, and never follows a symlink.
 */
const isRoot = typeof process.getuid === "function" && process.getuid() === 0;
const posix = process.platform !== "win32";
const mode = (p: string) => statSync(p).mode & 0o777;

let dir: string | null = null;
afterEach(() => {
  if (dir) rmSync(dir, { recursive: true, force: true });
  dir = null;
});
const fresh = () => (dir = mkdtempSync(join(tmpdir(), "supreme-perm-")));
const priv = (d: string, name = "hub_identity", m = 0o600, body = "secret-body") => {
  const p = join(d, name);
  writeFileSync(p, body);
  chmodSync(p, m);
  return p;
};
const inspect = (d: string, name = "hub_identity", klass: SecretClass = "identity"): PermissionVerdict => {
  const store = createSecretStore(d);
  return store.assertPermissions!(name, klass);
};

describe.skipIf(!posix)("SecretStore.assertPermissions — identity class", () => {
  it("a missing file and a missing directory are 'absent' (first boot), never an error", () => {
    const d = fresh();
    expect(inspect(d).status).toBe("absent");
    expect(inspect(join(d, "does-not-exist")).status).toBe("absent");
  });

  it("an owner-only 0600 file is ok and untouched", () => {
    const d = fresh();
    const p = priv(d);
    expect(inspect(d).status).toBe("ok");
    expect(mode(p)).toBe(0o600);
    expect(readFileSync(p, "utf8")).toBe("secret-body");
  });

  for (const m of [0o640, 0o660, 0o650, 0o620]) {
    it(`a file we own with group bits (${m.toString(8)}) is tightened to 0600 and reported, content unchanged`, () => {
      const d = fresh();
      const p = priv(d, "hub_identity", m);
      expect(inspect(d).status).toBe("tightened");
      expect(mode(p)).toBe(0o600);
      expect(readFileSync(p, "utf8")).toBe("secret-body");
    });
  }

  for (const m of [0o604, 0o644, 0o602, 0o666, 0o601, 0o664]) {
    it(`any world bit (${m.toString(8)}) fails closed and the file is left exactly as found`, () => {
      const d = fresh();
      const p = priv(d, "hub_identity", m);
      expect(() => inspect(d)).toThrow(SecretPermissionError);
      expect(mode(p)).toBe(m);
      expect(readFileSync(p, "utf8")).toBe("secret-body");
    });
  }

  it("a symlink is refused, and the file it points at is NOT modified", () => {
    const d = fresh();
    const victim = priv(d, "victim_file", 0o644);
    symlinkSync(victim, join(d, "hub_identity"));
    expect(() => inspect(d)).toThrow(SecretPermissionError);
    expect(mode(victim)).toBe(0o644); // not chmod'ed through the link
  });

  it("a dangling symlink is refused too", () => {
    const d = fresh();
    symlinkSync(join(d, "nowhere"), join(d, "hub_identity"));
    expect(() => inspect(d)).toThrow(SecretPermissionError);
  });

  it("a directory in place of the secret is refused", () => {
    const d = fresh();
    mkdirSync(join(d, "hub_identity"));
    expect(() => inspect(d)).toThrow(SecretPermissionError);
  });

  it("a FIFO in place of the secret is refused without blocking", () => {
    const d = fresh();
    try {
      execFileSync("mkfifo", [join(d, "hub_identity")]);
    } catch {
      return; // no mkfifo on this machine — nothing to assert
    }
    expect(() => inspect(d)).toThrow(SecretPermissionError);
  }, 5000);

  it("a world-writable secrets directory fails closed (anyone could swap the file)", () => {
    const d = fresh();
    priv(d);
    chmodSync(d, 0o777);
    expect(() => inspect(d)).toThrow(SecretPermissionError);
  });

  it("a 0750 directory (the native-linux layout) is accepted", () => {
    const d = fresh();
    priv(d);
    chmodSync(d, 0o750);
    expect(inspect(d).status).toBe("ok");
  });

  it("a world-readable (0755) directory is accepted: the files, not the listing, carry the protection (Docker volume default)", () => {
    const d = fresh();
    priv(d);
    chmodSync(d, 0o755);
    expect(inspect(d).status).toBe("ok");
  });

  it("the error never contains the secret's contents", () => {
    const d = fresh();
    priv(d, "hub_identity", 0o644, "TOP-SECRET-CONTENT");
    try {
      inspect(d);
      throw new Error("expected a throw");
    } catch (e) {
      expect((e as Error).message).not.toContain("TOP-SECRET-CONTENT");
      expect((e as Error).message).toMatch(/hub_identity/);
    }
  });

  describe.skipIf(!isRoot)("files owned by another account (needs root to arrange)", () => {
    it("a file owned by an UNRELATED non-root account is NOT migrated: only root-restored legacy files are (untouched, fails closed)", () => {
      const d = fresh();
      const p = priv(d, "hub_identity", 0o640, "bytes");
      chownSync(p, 12345, 12345);
      expect(() => inspect(d)).toThrow(SecretPermissionError);
      expect(statSync(p).uid).toBe(12345);
      expect(readFileSync(p, "utf8")).toBe("bytes");
    });

    it("group-WRITABLE and not ours fails closed and is NOT migrated (its contents are not trustworthy)", () => {
      const d = fresh();
      const p = priv(d, "hub_identity", 0o660, "bytes");
      chownSync(p, 12345, 12345);
      expect(() => inspect(d)).toThrow(SecretPermissionError);
      expect(statSync(p).uid).toBe(12345);
      expect(mode(p)).toBe(0o660);
    });
  });

  describe("shared class (root-minted, group-read by design)", () => {
    const shared = (d: string, m: number) => {
      const p = priv(d, "driver_secret_encryption_key", m, "k");
      return p;
    };
    it("0640 is accepted and NEVER modified by the gateway", () => {
      const d = fresh();
      const p = shared(d, 0o640);
      expect(inspect(d, "driver_secret_encryption_key", "shared").status).toBe("ok");
      expect(mode(p)).toBe(0o640);
    });
    it("0600 is accepted", () => {
      const d = fresh();
      shared(d, 0o600);
      expect(inspect(d, "driver_secret_encryption_key", "shared").status).toBe("ok");
    });
    for (const m of [0o644, 0o604, 0o660, 0o620, 0o666]) {
      it(`${m.toString(8)} fails closed (world access or group write) and is left as found`, () => {
        const d = fresh();
        const p = shared(d, m);
        expect(() => inspect(d, "driver_secret_encryption_key", "shared")).toThrow(SecretPermissionError);
        expect(mode(p)).toBe(m);
      });
    }
    it("a symlink is refused", () => {
      const d = fresh();
      const real = priv(d, "elsewhere", 0o640);
      symlinkSync(real, join(d, "driver_secret_encryption_key"));
      expect(() => inspect(d, "driver_secret_encryption_key", "shared")).toThrow(SecretPermissionError);
    });
    it.skipIf(!isRoot)("owned by an unrelated account fails closed (someone else controls the key)", () => {
      const d = fresh();
      const p = shared(d, 0o640);
      chownSync(p, 12345, 12345);
      expect(() => inspect(d, "driver_secret_encryption_key", "shared")).toThrow(SecretPermissionError);
    });
  });

  it("is a no-op that says so on Windows (POSIX modes are meaningless there)", () => {
    const d = fresh();
    const p = priv(d, "hub_identity", 0o666);
    const real = process.platform;
    Object.defineProperty(process, "platform", { value: "win32" });
    try {
      expect(inspect(d).status).toBe("unsupported-platform");
    } finally {
      Object.defineProperty(process, "platform", { value: real });
    }
    expect(mode(p)).toBe(0o666);
  });

  it("the in-memory store has nothing to inspect (no assertPrivate)", () => {
    expect(createSecretStore(undefined).assertPermissions).toBeUndefined();
  });
});

describe.skipIf(!posix)("SecretStore.set — private from creation", () => {
  it("is 0600 even under a hostile umask, and the secret is still readable by its owner", () => {
    const d = fresh();
    const old = process.umask(0o577);
    try {
      createSecretStore(d).set("hub_identity", "v");
    } finally {
      process.umask(old);
    }
    expect(mode(join(d, "hub_identity"))).toBe(0o600);
    expect(createSecretStore(d).get("hub_identity")).toBe("v");
  });

  it("replacing a looser pre-existing file yields a 0600 file", () => {
    const d = fresh();
    priv(d, "hub_identity", 0o644, "old");
    createSecretStore(d).set("hub_identity", "new");
    expect(mode(join(d, "hub_identity"))).toBe(0o600);
  });
});

describe.skipIf(!posix)("startup enforcement — the Hub identity loader", () => {
  it("refuses a world-readable identity file and does not touch it", () => {
    const d = fresh();
    const id = generateHubIdentity();
    const p = priv(d, "hub_identity", 0o644, JSON.stringify(id));
    expect(() => loadOrCreateHubIdentity(createSecretStore(d))).toThrow(SecretPermissionError);
    expect(mode(p)).toBe(0o644);
    expect(readFileSync(p, "utf8")).toBe(JSON.stringify(id));
  });

  it("loads a 0640 identity we own, tightening it to 0600 and returning the same identity", () => {
    const d = fresh();
    const id = generateHubIdentity();
    const p = priv(d, "hub_identity", 0o640, JSON.stringify(id));
    expect(loadOrCreateHubIdentity(createSecretStore(d))).toEqual(id);
    expect(mode(p)).toBe(0o600);
  });

  it("refuses a symlinked identity file", () => {
    const d = fresh();
    const real = priv(d, "elsewhere", 0o600, JSON.stringify(generateHubIdentity()));
    symlinkSync(real, join(d, "hub_identity"));
    expect(() => loadOrCreateHubIdentity(createSecretStore(d))).toThrow(SecretPermissionError);
  });

  it("first boot still works and creates a 0600 identity", () => {
    const d = fresh();
    loadOrCreateHubIdentity(createSecretStore(d));
    expect(mode(join(d, "hub_identity"))).toBe(0o600);
  });

  it("an in-memory store (dev/tests) loads without any permission check", () => {
    expect(loadOrCreateHubIdentity(createSecretStore(undefined)).hubUuid).toBeTruthy();
  });
});

describe.skipIf(!posix)("visibility and the other private secrets", () => {
  it("a tightened file is logged by name and mode, never silently, and never with contents", () => {
    const d = fresh();
    priv(d, "hub_identity", 0o640, "TOP-SECRET-CONTENT");
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    try {
      assertSecretPermissions(createSecretStore(d), "hub_identity", "identity");
      expect(warn).toHaveBeenCalledTimes(1);
      const line = String(warn.mock.calls[0]![0]);
      expect(line).toContain("hub_identity");
      expect(line).toContain("tightened");
      expect(line).not.toContain("TOP-SECRET-CONTENT");
    } finally {
      warn.mockRestore();
    }
  });

  it("a clean 0600 file logs nothing", () => {
    const d = fresh();
    priv(d);
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    try {
      assertSecretPermissions(createSecretStore(d), "hub_identity", "identity");
      expect(warn).not.toHaveBeenCalled();
    } finally {
      warn.mockRestore();
    }
  });

  it("the Mobile registry refuses to start over a world-readable registry file", () => {
    const d = fresh();
    priv(d, "mobile_authorizations", 0o644, "[]");
    expect(() => new MobileAuthorizationRegistry(createSecretStore(d))).toThrow(SecretPermissionError);
  });

  it("the Mobile registry starts normally when the file is absent (first boot)", () => {
    const d = fresh();
    expect(() => new MobileAuthorizationRegistry(createSecretStore(d))).not.toThrow();
  });
});

describe.skipIf(!posix)("the shared driver-encryption key is policed where it is actually read (bootstrap)", () => {
  const cfg = (d: string) => ({ ...loadConfig({}), secretsDir: d });
  it("a root-minted 0640 key is read and left untouched", () => {
    const d = fresh();
    const p = priv(d, "driver_secret_encryption_key", 0o640, "KEY-MATERIAL");
    expect(resolveDriverSecretEncryptionKey(cfg(d))).toBe("KEY-MATERIAL");
    expect(mode(p)).toBe(0o640);
  });
  it("a world-readable key stops the Hub from starting, instead of being used", () => {
    const d = fresh();
    priv(d, "driver_secret_encryption_key", 0o644, "KEY-MATERIAL");
    expect(() => resolveDriverSecretEncryptionKey(cfg(d))).toThrow(SecretPermissionError);
  });
  it("an absent key is generated (first boot) as an owner-only file", () => {
    const d = fresh();
    expect(resolveDriverSecretEncryptionKey(cfg(d))).toBeTruthy();
    expect(mode(join(d, "driver_secret_encryption_key"))).toBe(0o600);
  });
});
