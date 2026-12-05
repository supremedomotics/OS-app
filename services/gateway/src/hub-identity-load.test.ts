import { createPrivateKey, createPublicKey, generateKeyPairSync } from "node:crypto";
import { mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { generateHubIdentity } from "@supreme/hub-identity";
import { HubIdentityFaultError, loadOrCreateHubIdentity } from "./hub-agent.js";
import { createSecretStore } from "./secrets.js";

/**
 * (§ F2/F3 Phase 1) The Hub identity is the root of trust: it must NEVER be silently replaced.
 * A first boot may generate one; anything present-but-unusable must fail closed and leave the
 * evidence on disk untouched (a regenerated identity strands every paired Mobile and the cloud
 * registry entry with no trace of why).
 */
let dir: string | null = null;
afterEach(() => {
  if (dir) rmSync(dir, { recursive: true, force: true });
  dir = null;
});
const fresh = () => {
  dir = mkdtempSync(join(tmpdir(), "supreme-ident-"));
  return dir;
};
const idFile = (d: string) => join(d, "hub_identity");

describe("loadOrCreateHubIdentity", () => {
  it("generates and persists an identity on a genuine first boot, then returns the same one", () => {
    const d = fresh();
    const first = loadOrCreateHubIdentity(createSecretStore(d));
    const second = loadOrCreateHubIdentity(createSecretStore(d));
    expect(second).toEqual(first);
    expect(readFileSync(idFile(d), "utf8")).toContain(first.hubUuid);
  });

  it("loads an existing valid identity byte-for-byte unchanged (no migration, no rewrite)", () => {
    const d = fresh();
    const existing = generateHubIdentity();
    const raw = JSON.stringify(existing);
    writeFileSync(idFile(d), raw, { mode: 0o600 });
    expect(loadOrCreateHubIdentity(createSecretStore(d))).toEqual(existing);
    expect(readFileSync(idFile(d), "utf8")).toBe(raw);
  });

  const corrupt: Array<[string, (d: string) => string]> = [
    ["truncated JSON (power loss mid-write)", () => JSON.stringify(generateHubIdentity()).slice(0, 80)],
    ["not JSON at all", () => "garbage\u0000\u0001"],
    ["a JSON array", () => "[]"],
    ["missing the private key", () => JSON.stringify({ hubUuid: "x", publicKey: "y" })],
    ["private key that is not a key", () => JSON.stringify({ ...generateHubIdentity(), privateKey: "nope" })],
    [
      "public key that does not match the private key",
      () => {
        const a = generateHubIdentity();
        const b = generateHubIdentity();
        return JSON.stringify({ ...a, publicKey: b.publicKey });
      },
    ],
    [
      "an RSA key where Ed25519 is required",
      () => {
        const { publicKey, privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
        return JSON.stringify({
          hubUuid: generateHubIdentity().hubUuid,
          publicKey: publicKey.export({ type: "spki", format: "pem" }).toString(),
          privateKey: privateKey.export({ type: "pkcs8", format: "pem" }).toString(),
        });
      },
    ],
    ["an empty hubUuid", () => JSON.stringify({ ...generateHubIdentity(), hubUuid: "" })],
    ["a hubUuid containing a newline", () => JSON.stringify({ ...generateHubIdentity(), hubUuid: "a\nb" })],
  ];

  for (const [name, make] of corrupt) {
    it(`fails closed on ${name} and leaves the file untouched`, () => {
      const d = fresh();
      const raw = make(d);
      writeFileSync(idFile(d), raw, { mode: 0o600 });
      expect(() => loadOrCreateHubIdentity(createSecretStore(d))).toThrow(HubIdentityFaultError);
      expect(readFileSync(idFile(d), "utf8")).toBe(raw); // evidence preserved, nothing regenerated
      expect(readdirSync(d)).toEqual(["hub_identity"]);
    });
  }

  it("treats an empty file as a fault, not a first boot", () => {
    const d = fresh();
    writeFileSync(idFile(d), "", { mode: 0o600 });
    expect(() => loadOrCreateHubIdentity(createSecretStore(d))).toThrow(HubIdentityFaultError);
  });

  it("the fault message tells the installer what happened without disclosing key material", () => {
    const d = fresh();
    const id = generateHubIdentity();
    writeFileSync(idFile(d), JSON.stringify({ ...id, publicKey: generateHubIdentity().publicKey }), { mode: 0o600 });
    let message = "";
    try {
      loadOrCreateHubIdentity(createSecretStore(d));
    } catch (e) {
      message = (e as Error).message;
    }
    expect(message).toMatch(/hub_identity/);
    expect(message).not.toContain("PRIVATE KEY");
    expect(message).not.toContain(id.privateKey.split("\n")[1]!);
  });

  it("round-trips: a loaded identity can sign and verify with its own key pair", () => {
    const d = fresh();
    const id = loadOrCreateHubIdentity(createSecretStore(d));
    const derived = createPublicKey(createPrivateKey(id.privateKey)).export({ type: "spki", format: "pem" }).toString();
    expect(derived.trim()).toBe(id.publicKey.trim());
  });
});
