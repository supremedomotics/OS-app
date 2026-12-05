import { spawnSync } from "node:child_process";
import {
  chmodSync, chownSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { generateHubIdentity, publicKeyFingerprint } from "@supreme/hub-identity";

/**
 * (§ F2/F3 Phase 1, iteration 3.1) The gateway runs as an UNPRIVILEGED account (`supreme`), and a Hub
 * restored by the old scripts holds a root-owned 0640 `hub_identity`. These tests run the REAL gateway
 * code in a child process as uid 65534 (`nobody`) — not as root, where "owned by root" and "owned by
 * us" are indistinguishable — against the layout native-linux uses: a root-owned directory the service
 * account can write through its group (the stand-in for the real `u:supreme:rwx` ACL; `setfacl` is not
 * available here), holding root-owned legacy files.
 *
 * Executed against real files and a real unprivileged uid. NOT systemd, NOT a real Hub.
 */
const NOBODY = 65534;
const canRun = typeof process.getuid === "function" && process.getuid() === 0 && process.platform === "linux";
const SRC = join(__dirname);

const dirs: string[] = [];
afterEach(() => {
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});

/** A root-owned secrets dir the service account can write through its group. */
function secretsDir(opts: { groupWrite?: boolean } = {}): { dir: string; work: string } {
  const root = mkdtempSync(join(tmpdir(), "supreme-mig-"));
  dirs.push(root);
  chmodSync(root, 0o755);
  const dir = join(root, "secrets");
  const work = join(root, "work"); // the child's HOME/TMPDIR (tsx needs a writable temp area)
  mkdirSync(dir);
  mkdirSync(work);
  chownSync(work, NOBODY, NOBODY);
  chownSync(dir, 0, NOBODY);
  chmodSync(dir, opts.groupWrite === false ? 0o750 : 0o770);
  return { dir, work };
}

function legacy(dir: string, name: string, body: string, mode: number, owner: [number, number] = [0, NOBODY]) {
  const p = join(dir, name);
  writeFileSync(p, body);
  chownSync(p, owner[0], owner[1]);
  chmodSync(p, mode);
  return p;
}

/** Run a snippet against the real gateway source as the unprivileged account; returns its JSON line. */
function asGateway(work: string, dir: string, snippet: string): { ok: boolean; [k: string]: unknown } {
  const script = join(work, "probe.ts");
  writeFileSync(
    script,
    `import { createSecretStore, assertSecretPermissions } from ${JSON.stringify(join(SRC, "secrets.ts"))};
     import { loadOrCreateHubIdentity } from ${JSON.stringify(join(SRC, "hub-agent.ts"))};
     const store = createSecretStore(${JSON.stringify(dir)});
     const out = (o: object) => console.log("RESULT " + JSON.stringify(o));
     try { ${snippet} } catch (e) { out({ ok: false, name: (e as Error).name, message: (e as Error).message }); }`,
  );
  chmodSync(script, 0o644);
  const r = spawnSync(process.execPath, ["--import", "tsx", script], {
    cwd: join(SRC, ".."),
    uid: NOBODY,
    gid: NOBODY,
    env: { PATH: process.env.PATH, HOME: work, TMPDIR: work },
    encoding: "utf8",
    timeout: 60_000,
  });
  const line = r.stdout.split("\n").find((l) => l.startsWith("RESULT "));
  if (!line) throw new Error(`probe produced no result: status=${r.status} stderr=${r.stderr.slice(0, 500)}`);
  return JSON.parse(line.slice("RESULT ".length));
}


const loadSnippet = `const id = loadOrCreateHubIdentity(store); out({ ok: true, hubUuid: id.hubUuid });`;
const verdictSnippet = (name: string, klass: string) =>
  `out({ ok: true, ...assertSecretPermissions(store, ${JSON.stringify(name)}, ${JSON.stringify(klass)}) });`;
const mode = (p: string) => statSync(p).mode & 0o777;

describe.skipIf(!canRun)("legacy Hub identity migration — real unprivileged gateway account", () => {
  it("migrates a root-owned 0640 identity IN PLACE: same identity, now owned by the gateway account at 0600, nothing regenerated", () => {
    const { dir, work } = secretsDir();
    const id = generateHubIdentity();
    const raw = JSON.stringify(id);
    const p = legacy(dir, "hub_identity", raw, 0o640);
    const inode = statSync(p).ino;

    const r = asGateway(work, dir, loadSnippet);
    expect(r).toMatchObject({ ok: true, hubUuid: id.hubUuid });
    expect(statSync(p).uid).toBe(NOBODY);
    expect(mode(p)).toBe(0o600);
    expect(readFileSync(p, "utf8")).toBe(raw); // byte-identical: it is the SAME identity
    expect(statSync(p).ino).not.toBe(inode);
    // the identity file plus the continuity anchor recorded for it — and no temp, no second copy of the key
    expect(readdirSync(dir).sort()).toEqual(["hub_identity", "hub_identity_anchor"]);
    // MIGRATION CANNOT CHANGE THE IDENTITY: the anchor recorded for the migrated file carries the ORIGINAL fingerprint
    const anchor = JSON.parse(readFileSync(join(dir, "hub_identity_anchor"), "utf8"));
    expect(anchor).toMatchObject({ hubUuid: id.hubUuid, fingerprint: publicKeyFingerprint(id.publicKey) });
    expect(statSync(join(dir, "hub_identity_anchor")).uid).toBe(NOBODY);
    expect(mode(join(dir, "hub_identity_anchor"))).toBe(0o600);
  });

  it("is idempotent: the second start finds nothing to migrate and rewrites nothing", () => {
    const { dir, work } = secretsDir();
    const id = generateHubIdentity();
    const p = legacy(dir, "hub_identity", JSON.stringify(id), 0o640);
    asGateway(work, dir, loadSnippet);
    const inode = statSync(p).ino;
    const second = asGateway(work, dir, verdictSnippet("hub_identity", "identity"));
    expect(second).toMatchObject({ ok: true, status: "ok" });
    expect(statSync(p).ino).toBe(inode);
  });

  it("an already-correct (owned, 0600) identity is left completely alone", () => {
    const { dir, work } = secretsDir();
    const id = generateHubIdentity();
    const p = legacy(dir, "hub_identity", JSON.stringify(id), 0o600, [NOBODY, NOBODY]);
    const inode = statSync(p).ino;
    expect(asGateway(work, dir, loadSnippet)).toMatchObject({ ok: true, hubUuid: id.hubUuid });
    expect(statSync(p).ino).toBe(inode);
  });

  it("a legacy file owned by an UNRELATED account (not root) fails closed: only root-restored files are migrated", () => {
    const { dir, work } = secretsDir();
    const raw = JSON.stringify(generateHubIdentity());
    const p = legacy(dir, "hub_identity", raw, 0o640, [12345, NOBODY]);
    expect(asGateway(work, dir, loadSnippet)).toMatchObject({ ok: false, name: "SecretPermissionError" });
    expect(statSync(p).uid).toBe(12345);
    expect(readFileSync(p, "utf8")).toBe(raw);
  });

  it("a legacy file that is group-WRITABLE fails closed and is neither migrated nor regenerated", () => {
    const { dir, work } = secretsDir();
    const raw = JSON.stringify(generateHubIdentity());
    const p = legacy(dir, "hub_identity", raw, 0o660);
    const r = asGateway(work, dir, loadSnippet);
    expect(r).toMatchObject({ ok: false, name: "SecretPermissionError" });
    expect(statSync(p).uid).toBe(0);
    expect(readFileSync(p, "utf8")).toBe(raw);
  });

  it("a legacy file the gateway cannot even open (root:root 0600) fails closed with the file untouched", () => {
    const { dir, work } = secretsDir();
    const raw = JSON.stringify(generateHubIdentity());
    const p = legacy(dir, "hub_identity", raw, 0o600, [0, 0]);
    const r = asGateway(work, dir, loadSnippet);
    expect(r).toMatchObject({ ok: false, name: "SecretPermissionError" });
    expect(readFileSync(p, "utf8")).toBe(raw);
  });

  it("when the gateway account CANNOT write the directory, the identity class fails closed (no silent toleration) and the file is untouched", () => {
    const { dir, work } = secretsDir({ groupWrite: false });
    const raw = JSON.stringify(generateHubIdentity());
    const p = legacy(dir, "hub_identity", raw, 0o640);
    const r = asGateway(work, dir, loadSnippet);
    expect(r).toMatchObject({ ok: false, name: "SecretPermissionError" });
    expect(String(r.message)).toMatch(/migrat/i);
    expect(statSync(p).uid).toBe(0);
    expect(readFileSync(p, "utf8")).toBe(raw);
  });

  it("a corrupt legacy identity is migrated verbatim (evidence preserved) and then rejected as a fault — never regenerated", () => {
    const { dir, work } = secretsDir();
    const p = legacy(dir, "hub_identity", '{"hubUuid":"x","pub', 0o640);
    const r = asGateway(work, dir, loadSnippet);
    expect(r).toMatchObject({ ok: false, name: "HubIdentityFaultError" });
    expect(readFileSync(p, "utf8")).toBe('{"hubUuid":"x","pub');
  });
});

describe.skipIf(!canRun)("credentials / registry (private class) — real unprivileged gateway account", () => {
  it("a root-owned 0640 hub_credential is migrated to an owned 0600 file", () => {
    const { dir, work } = secretsDir();
    const p = legacy(dir, "hub_credential", '{"credential":1}', 0o640);
    const r = asGateway(work, dir, verdictSnippet("hub_credential", "private"));
    expect(r).toMatchObject({ ok: true, status: "migrated" });
    expect(statSync(p).uid).toBe(NOBODY);
    expect(mode(p)).toBe(0o600);
    expect(readFileSync(p, "utf8")).toBe('{"credential":1}');
  });

  it("if migration is impossible, the private class tolerates group-READ only, loudly, and never touches the file (availability: local control must not depend on the cloud credential)", () => {
    const { dir, work } = secretsDir({ groupWrite: false });
    const p = legacy(dir, "hub_credential", "x", 0o640);
    const r = asGateway(work, dir, verdictSnippet("hub_credential", "private"));
    expect(r).toMatchObject({ ok: true, status: "tolerated-group-read" });
    expect(statSync(p).uid).toBe(0);
    expect(mode(p)).toBe(0o640);
  });

  it("the private class still FAILS on group-write", () => {
    const { dir, work } = secretsDir();
    legacy(dir, "mobile_authorizations", "[]", 0o660);
    expect(asGateway(work, dir, verdictSnippet("mobile_authorizations", "private"))).toMatchObject({ ok: false, name: "SecretPermissionError" });
  });
});

describe.skipIf(!canRun)("shared class (root-minted) — real unprivileged gateway account", () => {
  it("root:group 0640 is accepted and NEVER modified by the gateway", () => {
    const { dir, work } = secretsDir();
    const p = legacy(dir, "driver_secret_encryption_key", "k", 0o640);
    expect(asGateway(work, dir, verdictSnippet("driver_secret_encryption_key", "shared"))).toMatchObject({ ok: true, status: "ok" });
    expect(statSync(p).uid).toBe(0);
    expect(mode(p)).toBe(0o640);
  });

  it("owned by an unrelated account fails closed", () => {
    const { dir, work } = secretsDir();
    legacy(dir, "driver_secret_encryption_key", "k", 0o640, [12345, NOBODY]);
    expect(asGateway(work, dir, verdictSnippet("driver_secret_encryption_key", "shared"))).toMatchObject({ ok: false, name: "SecretPermissionError" });
  });

  it("world-readable fails closed", () => {
    const { dir, work } = secretsDir();
    legacy(dir, "driver_secret_encryption_key", "k", 0o644);
    expect(asGateway(work, dir, verdictSnippet("driver_secret_encryption_key", "shared"))).toMatchObject({ ok: false, name: "SecretPermissionError" });
  });
});
