import { closeSync, mkdtempSync, openSync, readdirSync, readSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { createSecretStore } from "./secrets.js";

let dir: string | null = null;
afterEach(() => {
  if (dir) rmSync(dir, { recursive: true, force: true });
  dir = null;
});

describe("SecretStore", () => {
  it("persists a generated secret to disk and reads it back", () => {
    dir = mkdtempSync(join(tmpdir(), "supreme-secrets-"));
    const store = createSecretStore(dir);
    expect(store.get("ha_token")).toBeNull();
    store.set("ha_token", "llt-generated-xyz");
    // A fresh store over the same dir sees it (survives a "restart").
    expect(createSecretStore(dir).get("ha_token")).toBe("llt-generated-xyz");
  });

  it("degrades to in-memory when no dir is configured", () => {
    const store = createSecretStore(undefined);
    store.set("ha_token", "ephemeral");
    expect(store.get("ha_token")).toBe("ephemeral");
  });

  it("rejects unsafe secret names (no path escapes)", () => {
    dir = mkdtempSync(join(tmpdir(), "supreme-secrets-"));
    const store = createSecretStore(dir);
    expect(() => store.set("../escape", "x")).toThrow(/invalid secret name/);
  });
});

describe("SecretStore — atomic writes (§ F2/F3 Phase 1)", () => {
  it("writes through a temp file in the same directory and leaves no temp file behind", () => {
    dir = mkdtempSync(join(tmpdir(), "supreme-secrets-"));
    const store = createSecretStore(dir);
    store.set("hub_identity", "v1");
    store.set("hub_identity", "v2");
    expect(readdirSync(dir)).toEqual(["hub_identity"]);
    expect(store.get("hub_identity")).toBe("v2");
  });

  it("replaces the file rather than truncating it in place (new inode; an open reader keeps the old, whole value)", () => {
    dir = mkdtempSync(join(tmpdir(), "supreme-secrets-"));
    const store = createSecretStore(dir);
    store.set("hub_identity", "original-value");
    const path = join(dir, "hub_identity");
    const inodeBefore = statSync(path).ino;
    const fd = openSync(path, "r"); // a reader already holding the old file
    try {
      store.set("hub_identity", "replacement");
      expect(statSync(path).ino).not.toBe(inodeBefore); // rename, not in-place truncate
      const buf = Buffer.alloc(64);
      expect(buf.toString("utf8", 0, readSync(fd, buf, 0, 64, 0))).toBe("original-value");
    } finally {
      closeSync(fd);
    }
    expect(store.get("hub_identity")).toBe("replacement");
  });

  it("a write that cannot complete leaves the previous value intact and no temp file", () => {
    dir = mkdtempSync(join(tmpdir(), "supreme-secrets-"));
    const store = createSecretStore(dir);
    store.set("hub_identity", "original");
    expect(() => store.set("hub_identity", undefined as unknown as string)).toThrow();
    expect(store.get("hub_identity")).toBe("original");
    expect(readdirSync(dir)).toEqual(["hub_identity"]);
  });

  it("keeps owner-only permissions on every write", () => {
    dir = mkdtempSync(join(tmpdir(), "supreme-secrets-"));
    const store = createSecretStore(dir);
    store.set("hub_identity", "x");
    store.set("hub_identity", "y");
    expect(statSync(join(dir, "hub_identity")).mode & 0o777).toBe(0o600);
  });
});
