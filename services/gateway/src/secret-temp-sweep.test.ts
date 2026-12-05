import { spawn, spawnSync } from "node:child_process";
import {
  chownSync, linkSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, symlinkSync, utimesSync, writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { generateHubIdentity } from "@supreme/hub-identity";
import { loadOrCreateHubIdentity } from "./hub-agent.js";
import { createSecretStore } from "./secrets.js";

/**
 * (§ F2/F3 Phase 1, iteration 3.1) Abandoned `<secret>.tmp-<pid>-<time>[-<hex>]` files — left by a crash between
 * temp creation and rename — hold a complete copy of a never-activated secret. They are removed conservatively:
 * exact naming only, regular files only, ours only, old enough, and never while the writer process is alive.
 */
const isRoot = typeof process.getuid === "function" && process.getuid() === 0;
const HOUR = 3_600_000;
const SRC = __dirname;
let dir = "";
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "supreme-sweep-"));
});
afterEach(() => rmSync(dir, { recursive: true, force: true }));

/** A pid that is certainly not running: a child that has already exited. */
const deadPid = (() => {
  const r = spawnSync(process.execPath, ["-e", ""]);
  return r.pid!;
})();
const age = (p: string, ms: number) => {
  const t = new Date(Date.now() - ms);
  utimesSync(p, t, t);
};
const tmpFile = (name: string, pid: number, ageMs: number, body = "ORPHANED-COPY") => {
  const p = join(dir, `${name}.tmp-${pid}-lq3x9k-a1b2c3`);
  writeFileSync(p, body, { mode: 0o600 });
  age(p, ageMs);
  return p;
};
const store = () => createSecretStore(dir);
const sweep = (o: object = {}) => store().sweepStaleTemps!(o);
const names = () => readdirSync(dir).sort();

describe("sweepStaleTemps — what it removes", () => {
  it("removes an old temp whose writer is dead", () => {
    const p = tmpFile("hub_identity", deadPid, 2 * HOUR);
    const r = sweep();
    expect(r.removed).toEqual([p.split("/").pop()]);
    expect(names()).toEqual([]);
  });

  it("also removes a very old temp whose pid LOOKS alive (PID reuse): a live write never lasts a day", () => {
    const p = tmpFile("hub_identity", process.pid, 30 * HOUR);
    expect(sweep().removed).toHaveLength(1);
    expect(names()).toEqual([]);
    void p;
  });

  it("accepts the shorter legacy form `<name>.tmp-<pid>-<time>`", () => {
    const p = join(dir, `hub_identity.tmp-${deadPid}-lq3x9k`);
    writeFileSync(p, "x", { mode: 0o600 });
    age(p, 2 * HOUR);
    expect(sweep().removed).toHaveLength(1);
  });
});

describe("sweepStaleTemps — what it must NEVER remove", () => {
  it("a recent temp, even if its writer looks dead (it may be mid-write in another process)", () => {
    tmpFile("hub_identity", deadPid, 60_000);
    expect(sweep().removed).toEqual([]);
    expect(names()).toHaveLength(1);
  });

  it("an older temp whose writer process is ALIVE (another process's live write)", () => {
    const child = spawn(process.execPath, ["-e", "setTimeout(()=>{},30000)"]);
    try {
      tmpFile("hub_identity", child.pid!, 2 * HOUR);
      const r = sweep();
      expect(r.removed).toEqual([]);
      expect(r.kept[0]?.reason).toBe("owner-process-alive");
    } finally {
      child.kill();
    }
  });

  it("the ACTIVE identity — even when its mtime is ancient — and every non-matching name", () => {
    const keep = ["hub_identity", "hub_credential", "mobile_authorizations", "hub_identity.bak", "hub_identity.tmp", "hub_identity.tmp-abc-def", "notes.txt", "hub_identity.tmp-123-abc-zzzzzz", "hub_identity.tmp-123-abc extra"];
    for (const n of keep) {
      const p = join(dir, n);
      writeFileSync(p, "x");
      age(p, 400 * HOUR);
    }
    expect(sweep().removed).toEqual([]);
    expect(names()).toEqual([...keep].sort());
  });

  it("a symlink that merely has a stale-temp name — and the file it points at", () => {
    const victim = join(dir, "victim");
    writeFileSync(victim, "precious");
    const link = join(dir, `hub_identity.tmp-${deadPid}-lq3x9k-a1b2c3`);
    symlinkSync(victim, link);
    age(victim, 5 * HOUR);
    const r = sweep();
    expect(r.removed).toEqual([]);
    expect(r.kept[0]?.reason).toBe("not-a-regular-file");
    expect(readFileSync(victim, "utf8")).toBe("precious");
    expect(names()).toContain(link.split("/").pop());
  });

  it("a directory with a stale-temp name", () => {
    const d = join(dir, `hub_identity.tmp-${deadPid}-lq3x9k-a1b2c3`);
    mkdirSync(d);
    writeFileSync(join(d, "inner"), "x");
    age(d, 5 * HOUR);
    expect(sweep().removed).toEqual([]);
    expect(readFileSync(join(d, "inner"), "utf8")).toBe("x");
  });

  it("a hard-linked temp (unexpected: it is also reachable under another name)", () => {
    const p = tmpFile("hub_identity", deadPid, 2 * HOUR);
    linkSync(p, join(dir, "other_link"));
    const r = sweep();
    expect(r.removed).toEqual([]);
    expect(r.kept.find((k) => k.name.includes(".tmp-"))?.reason).toBe("unexpected-hardlinks");
  });

  it("a temp with an mtime in the FUTURE (clock skew: cannot prove it is old)", () => {
    const p = join(dir, `hub_identity.tmp-${deadPid}-lq3x9k-a1b2c3`);
    writeFileSync(p, "x", { mode: 0o600 });
    const t = new Date(Date.now() + 5 * HOUR);
    utimesSync(p, t, t);
    const r = sweep({ minAgeMs: 0 }); // even with no minimum age a future mtime proves nothing
    expect(r.removed).toEqual([]);
    expect(r.kept[0]?.reason).toBe("mtime-in-future");
  });

  it.skipIf(!isRoot)("a temp owned by another account", () => {
    const p = tmpFile("hub_identity", deadPid, 2 * HOUR);
    chownSync(p, 12345, 12345);
    const r = sweep();
    expect(r.removed).toEqual([]);
    expect(r.kept[0]?.reason).toBe("not-ours");
  });

  it("a missing directory is an empty report, not an error", () => {
    expect(createSecretStore(join(dir, "nope")).sweepStaleTemps!({}).removed).toEqual([]);
  });
});

describe("startup integration", () => {
  it("the Hub-identity loader sweeps first, and an orphaned temp holding a DIFFERENT valid identity is never adopted", () => {
    const real = generateHubIdentity();
    writeFileSync(join(dir, "hub_identity"), JSON.stringify(real), { mode: 0o600 });
    tmpFile("hub_identity", deadPid, 3 * HOUR, JSON.stringify(generateHubIdentity()));
    const loaded = loadOrCreateHubIdentity(store());
    expect(loaded).toEqual(real);
    expect(names()).toEqual(["hub_identity", "hub_identity_anchor"]); // identity + its continuity anchor, no temp
  });

  it("an orphaned temp on a FIRST boot is removed and does not stop a clean identity being created", () => {
    tmpFile("hub_identity", deadPid, 3 * HOUR, JSON.stringify(generateHubIdentity()));
    const id = loadOrCreateHubIdentity(store());
    expect(JSON.parse(readFileSync(join(dir, "hub_identity"), "utf8")).hubUuid).toBe(id.hubUuid);
    expect(names()).toEqual(["hub_identity", "hub_identity_anchor"]); // identity + its continuity anchor, no temp
  });
});

describe("real concurrency: several processes writing the same secret while another sweeps aggressively", () => {
  it("every concurrent writer finishes, the file is always one COMPLETE value, and no writer's live temp is ever swept", async () => {
    mkdirSync(join(dir, "w"));
    const work = join(dir, "w");
    const script = join(work, "writer.ts");
    writeFileSync(
      script,
      `import { createSecretStore } from ${JSON.stringify(join(SRC, "secrets.ts"))};
       const store = createSecretStore(${JSON.stringify(dir)});
       const id = process.argv[2];
       for (let i = 0; i < 40; i++) store.set("hub_credential", "writer-" + id + "-" + i + "-" + "x".repeat(4000));
       console.log("DONE");`,
    );
    const writers = [0, 1, 2, 3].map(
      (i) =>
        new Promise<{ code: number | null; out: string; err: string }>((resolve) => {
          const c = spawn(process.execPath, ["--import", "tsx", script, String(i)], { cwd: join(SRC, ".."), env: { ...process.env, TMPDIR: work } });
          let out = "", err = "";
          c.stdout.on("data", (d) => (out += d));
          c.stderr.on("data", (d) => (err += d));
          c.on("close", (code) => resolve({ code, out, err }));
        }),
    );
    // Sweep as aggressively as the API allows (no minimum age) while the writers run. Only the live-pid check protects them.
    let sweeps = 0;
    let removedLive = 0;
    const end = Date.now() + 4000;
    const sweeper = (async () => {
      while (Date.now() < end) {
        const r = createSecretStore(dir).sweepStaleTemps!({ minAgeMs: 0, maxLiveAgeMs: 24 * HOUR });
        removedLive += r.removed.length;
        sweeps++;
        await new Promise((r2) => setTimeout(r2, 2));
      }
    })();
    const results = await Promise.all(writers);
    await sweeper;
    for (const r of results) {
      expect(r.err.slice(0, 300)).toBe("");
      expect(r.out).toContain("DONE");
    }
    const final = readFileSync(join(dir, "hub_credential"), "utf8");
    expect(final).toMatch(/^writer-[0-3]-\d+-x{4000}$/); // one whole value, never torn or empty
    expect(removedLive).toBe(0);
    expect(sweeps).toBeGreaterThan(5);
    expect(readdirSync(dir).filter((n) => n.includes(".tmp-"))).toEqual([]);
  }, 60_000);
});
