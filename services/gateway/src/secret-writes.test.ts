import { spawn, spawnSync } from "node:child_process";
import {
  chmodSync, chownSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, symlinkSync, writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

/**
 * (§ F2/F3 Phase 1, iteration 4) Atomic secret writes need WRITE access to the DIRECTORY (temp file + rename), not to the
 * file. The live Hub's secrets directory had `user:supreme:rwx  #effective:r-x`: the existing registry file was writable
 * by the gateway but the directory was not. These tests run the REAL gateway code as the unprivileged uid 65534 (root
 * bypasses every permission check, so a root-run test of "directory not writable" would prove nothing) and require that
 * every such failure is explicit, diagnosed, leaves the previous value untouched, and NEVER falls back to an in-place write.
 */
const NOBODY = 65534;
const canRun = typeof process.getuid === "function" && process.getuid() === 0 && process.platform === "linux";
const hasSetfacl = spawnSync("setfacl", ["--version"]).status === 0;
const SRC = __dirname;
const dirs: string[] = [];
afterEach(() => { for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true }); });

function layout(dirMode: number): { dir: string; work: string } {
  const root = mkdtempSync(join(tmpdir(), "supreme-wr-"));
  dirs.push(root);
  chmodSync(root, 0o755);
  const dir = join(root, "secrets"), work = join(root, "work");
  mkdirSync(dir); mkdirSync(work);
  chownSync(work, NOBODY, NOBODY);
  chownSync(dir, 0, NOBODY);       // root:nogroup — the native-linux shape (root-owned dir, the gateway reaches it via group/ACL)
  chmodSync(dir, dirMode);
  return { dir, work };
}
function file(dir: string, name: string, body: string, mode: number, owner: [number, number]) {
  const p = join(dir, name);
  writeFileSync(p, body); chownSync(p, owner[0], owner[1]); chmodSync(p, mode);
  return p;
}
function asGateway(work: string, dir: string, snippet: string): { ok: boolean; [k: string]: unknown } {
  const script = join(work, "probe.ts");
  writeFileSync(
    script,
    `import { createSecretStore } from ${JSON.stringify(join(SRC, "secrets.ts"))};
     import { MobileAuthorizationRegistry } from ${JSON.stringify(join(SRC, "mobile-pairing.ts"))};
     const store = createSecretStore(${JSON.stringify(dir)});
     const out = (o: object) => console.log("RESULT " + JSON.stringify(o));
     try { ${snippet} } catch (e) { out({ ok: false, name: (e as Error).name, code: (e as {code?: string}).code, committed: (e as {committed?: boolean}).committed, message: (e as Error).message }); }`,
  );
  chmodSync(script, 0o644);
  const r = spawnSync(process.execPath, ["--import", "tsx", script], {
    cwd: join(SRC, ".."), uid: NOBODY, gid: NOBODY, env: { PATH: process.env.PATH, HOME: work, TMPDIR: work }, encoding: "utf8", timeout: 60_000,
  });
  const line = r.stdout.split("\n").find((l) => l.startsWith("RESULT "));
  if (!line) throw new Error(`probe produced no result: status=${r.status} stderr=${r.stderr.slice(0, 500)}`);
  return JSON.parse(line.slice("RESULT ".length));
}
const setSnippet = (name: string, v: string) => `const r = store.set(${JSON.stringify(name)}, ${JSON.stringify(v)}); out({ ok: true, receipt: r ?? null });`;
const ino = (p: string) => statSync(p).ino;

describe.skipIf(!canRun)("directory not writable — real unprivileged account", () => {
  it("fails with an EXPLICIT, diagnosed error (not a bare EACCES) and creates nothing", () => {
    const { dir, work } = layout(0o750);          // the account has r-x via group, no write
    const r = asGateway(work, dir, setSnippet("hub_credential", "NEW"));
    expect(r).toMatchObject({ ok: false, name: "SecretDirectoryNotWritableError", code: "secret_directory_not_writable", committed: false });
    expect(String(r.message)).toMatch(/not writable/);
    expect(String(r.message)).toMatch(/getfacl/);              // points at the ACL-mask diagnosis
    expect(String(r.message)).toMatch(/atomic|temp file/i);   // explains WHY file permission is not enough
    expect(readdirSync(dir)).toEqual([]);
  });

  it("FILE writable but DIRECTORY not: refuses, the file is byte-identical and the SAME inode — never an in-place fallback", () => {
    const { dir, work } = layout(0o750);
    const p = file(dir, "mobile_authorizations", "ORIGINAL-REGISTRY", 0o600, [NOBODY, NOBODY]); // exactly the live Hub's situation
    const inode = ino(p);
    const r = asGateway(work, dir, setSnippet("mobile_authorizations", "REPLACEMENT"));
    expect(r).toMatchObject({ ok: false, name: "SecretDirectoryNotWritableError" });
    expect(readFileSync(p, "utf8")).toBe("ORIGINAL-REGISTRY");
    expect(ino(p)).toBe(inode);
    expect(readdirSync(dir)).toEqual(["mobile_authorizations"]);
  });

  it("assertWritable() reports it at STARTUP, explicitly", () => {
    const { dir, work } = layout(0o750);
    expect(asGateway(work, dir, `store.assertWritable!(); out({ ok: true });`)).toMatchObject({ ok: false, name: "SecretDirectoryNotWritableError" });
  });

  it("assertWritable() passes on a writable directory", () => {
    const { dir, work } = layout(0o770);
    expect(asGateway(work, dir, `store.assertWritable!(); out({ ok: true });`)).toMatchObject({ ok: true });
  });

  it("the Mobile registry refuses to START on a directory it could not later persist to (instead of 500-ing every request)", () => {
    const { dir, work } = layout(0o750);
    file(dir, "mobile_authorizations", "[]", 0o600, [NOBODY, NOBODY]);
    const r = asGateway(work, dir, `new MobileAuthorizationRegistry(store); out({ ok: true });`);
    expect(r).toMatchObject({ ok: false, name: "SecretDirectoryNotWritableError" });
  });

  it("a read-only identity location is fine when nothing needs writing (an existing owned identity is read, not rewritten)", () => {
    const { dir, work } = layout(0o750);
    file(dir, "some_secret", "v", 0o600, [NOBODY, NOBODY]);
    expect(asGateway(work, dir, `out({ ok: true, v: store.get("some_secret") });`)).toMatchObject({ ok: true, v: "v" });
  });
});

describe.skipIf(!canRun || !hasSetfacl)("ACL mask denying effective write — the Hub's actual state, on a real filesystem", () => {
  const hubState = (dir: string) => {
    expect(spawnSync("setfacl", ["-m", "u:nobody:rwx", dir]).status).toBe(0);
    chmodSync(dir, 0o750);                                       // the bare chmod that reset the mask
  };

  it("the named entry says rwx, the effective permission is r-x: the write fails EXPLICITLY, the existing file is untouched", () => {
    const { dir, work } = layout(0o750);
    hubState(dir);
    const acl = spawnSync("getfacl", ["-p", dir], { encoding: "utf8" }).stdout;
    expect(acl).toMatch(/user:nobody:rwx\s+#effective:r-x/);     // precondition: exactly what the live Hub showed
    const p = file(dir, "mobile_authorizations", "ORIGINAL", 0o600, [NOBODY, NOBODY]);
    const r = asGateway(work, dir, setSnippet("mobile_authorizations", "NEW"));
    expect(r).toMatchObject({ ok: false, name: "SecretDirectoryNotWritableError" });
    expect(readFileSync(p, "utf8")).toBe("ORIGINAL");
  });

  it("after the mask is repaired the same write succeeds (positive control: it really was the mask)", () => {
    const { dir, work } = layout(0o750);
    hubState(dir);
    expect(spawnSync("setfacl", ["--set", "u::rwx,u:nobody:rwx,g::r-x,m::rwx,o::---", dir]).status).toBe(0);
    expect(asGateway(work, dir, setSnippet("mobile_authorizations", "NEW"))).toMatchObject({ ok: true });
    expect(readFileSync(join(dir, "mobile_authorizations"), "utf8")).toBe("NEW");
  });
});

describe("symlink and non-regular targets (root-run: the properties do not depend on the uid)", () => {
  const mk = () => { const d = mkdtempSync(join(tmpdir(), "supreme-wr2-")); dirs.push(d); return d; };
  it("a symlink at the target is REPLACED by a regular 0600 file; the file it pointed at is never written", async () => {
    const { createSecretStore } = await import("./secrets.js");
    const d = mk();
    const victim = join(d, "victim"); writeFileSync(victim, "PRECIOUS"); chmodSync(victim, 0o644);
    symlinkSync(victim, join(d, "hub_credential"));
    createSecretStore(d).set("hub_credential", "NEW");
    expect(readFileSync(victim, "utf8")).toBe("PRECIOUS");
    expect(statSync(victim).mode & 0o777).toBe(0o644);
    expect(readFileSync(join(d, "hub_credential"), "utf8")).toBe("NEW");
    expect(statSync(join(d, "hub_credential")).isSymbolicLink()).toBe(false);
  });
  it("a DIRECTORY at the target is never clobbered: the write fails, the directory and its contents survive, no temp file is left", async () => {
    const { createSecretStore } = await import("./secrets.js");
    const d = mk();
    mkdirSync(join(d, "hub_credential")); writeFileSync(join(d, "hub_credential", "inner"), "keep");
    expect(() => createSecretStore(d).set("hub_credential", "NEW")).toThrow();
    expect(readFileSync(join(d, "hub_credential", "inner"), "utf8")).toBe("keep");
    expect(readdirSync(d)).toEqual(["hub_credential"]);
  });
});

describe.skipIf(!canRun)("concurrent writers and readers (real processes)", () => {
  it("every reader always sees ONE COMPLETE value while four processes write the same secret", async () => {
    const { dir, work } = layout(0o770);
    chmodSync(dir, 0o777 & ~0o002);  // 0775: writable via group for the unprivileged writers
    const script = join(work, "writer.ts");
    writeFileSync(script, `import { createSecretStore } from ${JSON.stringify(join(SRC, "secrets.ts"))};
      const s = createSecretStore(${JSON.stringify(dir)}); const id = process.argv[2];
      for (let i = 0; i < 40; i++) s.set("hub_credential", "w" + id + "-" + i + "-" + "x".repeat(3000)); console.log("DONE");`);
    chmodSync(script, 0o644);
    const writers = [0, 1, 2, 3].map((i) => new Promise<{ out: string; err: string }>((res) => {
      const c = spawn(process.execPath, ["--import", "tsx", script, String(i)], { cwd: join(SRC, ".."), uid: NOBODY, gid: NOBODY, env: { PATH: process.env.PATH, HOME: work, TMPDIR: work } });
      let out = "", err = ""; c.stdout.on("data", (d) => (out += d)); c.stderr.on("data", (d) => (err += d)); c.on("close", () => res({ out, err }));
    }));
    let reads = 0, torn = 0, done = false;
    const reader = (async () => {
      while (!done) {
        try { const v = readFileSync(join(dir, "hub_credential"), "utf8"); reads++; if (!/^w[0-3]-\d+-x{3000}$/.test(v)) torn++; } catch { /* not yet created */ }
        await new Promise((r) => setTimeout(r, 1));
      }
    })();
    const results = await Promise.all(writers); done = true; await reader;
    for (const r of results) { expect(r.err.slice(0, 300)).toBe(""); expect(r.out).toContain("DONE"); }
    expect(reads).toBeGreaterThan(20);
    expect(torn).toBe(0);
    expect(readdirSync(dir).filter((n) => n.includes(".tmp-"))).toEqual([]);
  }, 90_000);
});
