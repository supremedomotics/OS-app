import {
  accessSync, closeSync, constants, existsSync, fchmodSync, fstatSync, fsyncSync, mkdirSync, openSync, readFileSync, readSync, renameSync,
  lstatSync, readdirSync, statSync, unlinkSync, writeSync,
} from "node:fs";
import { randomBytes } from "node:crypto";
import { join } from "node:path";

/**
 * Runtime secrets store (§12). Holds secrets the hub GENERATES at runtime — chiefly the
 * Home Assistant long-lived token minted during headless provisioning — so they survive
 * restarts without ever touching `.env` or the installer. Each secret is a 0600 file in
 * the secrets dir (a Docker volume in production). Reads also honour values already
 * provided via env/`*_FILE` (handled by config), so this is purely the write-back path.
 *
 * When no directory is configured (dev/tests) it degrades to an in-memory map, so the
 * standalone slice needs no filesystem.
 */
export interface SecretStore {
  get(name: string): string | null;
  /**
   * Stores a value. File-backed stores return a {@link WriteReceipt}; a failure BEFORE the rename leaves
   * the previous value untouched, and one AFTER it throws {@link SecretDurabilityError}.
   */
  set(name: string, value: string): WriteReceipt | void;
  /** Conservative cleanup of abandoned temp files from interrupted writes; never throws. See {@link FileSecretStore.sweepStaleTemps}. */
  sweepStaleTemps?(opts?: SweepOptions): SweepReport;
  /**
   * Throws {@link SecretDirectoryNotWritableError} unless this account can create files in the secrets directory — the
   * precondition of every atomic write. Call it at startup for any secret that is rewritten at runtime. Optional: an
   * in-memory store has no directory.
   */
  assertWritable?(): void;
  /** Removes a secret (used only to roll back a first-boot identity that could not be made durable). */
  remove?(name: string): void;
  /**
   * Startup check of a secret FILE against the policy of its {@link SecretClass}. Optional — an
   * in-memory store has no files to inspect. May correct or migrate the file (see the class docs).
   */
  assertPermissions?(name: string, klass: SecretClass): PermissionVerdict;
}

/** What a successful write guarantees. `durable:false` means the value is in place but a crash could still lose the rename. */
export interface WriteReceipt {
  durable: boolean;
  /** `ok`: the parent directory was fsynced. `unsupported`: the filesystem refuses directory fsync (EINVAL/ENOTSUP/…). */
  directorySync: "ok" | "unsupported";
}

/**
 * A write failed in a way that matters for durability. `committed:false` — nothing changed (the previous value is
 * intact). `committed:true` — the rename ALREADY happened: the new value is in place but is not confirmed durable,
 * and the previous value cannot be restored (an unavoidable limit of rename-based replacement).
 */
export class SecretDurabilityError extends Error {
  readonly code = "secret_durability_fault";
  constructor(readonly secret: string, readonly committed: boolean, reason: string) {
    super(`Writing secret "${secret}" failed: ${reason}`);
    this.name = "SecretDurabilityError";
  }
}

export interface SweepOptions {
  /** Clock (ms). Default `Date.now()`. */
  now?: number;
  /** Never remove a temp younger than this. Default 10 minutes (a real write takes milliseconds). */
  minAgeMs?: number;
  /** A temp whose writer pid is alive is kept until it is older than this (covers PID reuse). Default 24 h. */
  maxLiveAgeMs?: number;
  /** Test seam: is this pid running? Default `process.kill(pid, 0)`. */
  isPidAlive?: (pid: number) => boolean;
}
export interface SweepReport {
  removed: string[];
  kept: Array<{ name: string; reason: string }>;
}
export const STALE_TEMP_MIN_AGE_MS = 10 * 60_000;
export const STALE_TEMP_MAX_LIVE_AGE_MS = 24 * 3_600_000;
/** The EXACT temp naming convention of {@link FileSecretStore}: `<secret_name>.tmp-<pid>-<base36 time>[-<6 hex>]`. */
const TEMP_NAME = /^([a-z0-9_]+)\.tmp-(\d{1,10})-([a-z0-9]{1,12})(?:-([0-9a-f]{6}))?$/;

function pidAlive(pid: number): boolean {
  try {
    process.kill(pid, 0);
    return true;
  } catch (err) {
    return (err as NodeJS.ErrnoException).code === "EPERM"; // exists, just not ours to signal
  }
}

/**
 * The secrets DIRECTORY is not writable by this account. Secrets are replaced atomically (temp file + rename), which needs
 * write access to the directory — the file being writable does NOT help, and there is deliberately no in-place fallback
 * (a crash mid-write would corrupt the secret). The classic cause on native-linux: the directory's ACL grants this account
 * `rwx` but the ACL MASK is `r-x` (a bare chmod resets it), so the EFFECTIVE permission is read-only.
 */
export class SecretDirectoryNotWritableError extends Error {
  readonly code = "secret_directory_not_writable";
  readonly committed = false;
  constructor(readonly secret: string | null, readonly dir: string, readonly errno: string) {
    super(
      `Cannot ${secret ? `write secret "${secret}"` : "write secrets"}: directory ${dir} is not writable by this account (${errno}, uid ${process.geteuid?.() ?? "?"}). ` +
        `Secrets are replaced atomically (temp file + rename), which needs write access to the DIRECTORY; a writable file is not enough and nothing is rewritten in place. ` +
        `Nothing was changed. If the directory has an ACL, check the EFFECTIVE permission with: getfacl -p ${dir} — a "#effective:r-x" next to the named entry means ` +
        `the ACL mask is limiting it (a bare chmod resets the mask). On native-linux run recover.sh as root.`,
    );
    this.name = "SecretDirectoryNotWritableError";
  }
}
const DIR_NOT_WRITABLE_ERRNO = new Set(["EACCES", "EPERM", "EROFS"]);

/** Errors that mean "this filesystem does not implement directory fsync" — as opposed to the sync FAILING. */
const DIR_FSYNC_UNSUPPORTED = new Set(["EINVAL", "ENOTSUP", "EOPNOTSUPP", "ENOSYS"]);

/**
 * Three permission classes (§ F2/F3 Phase 1, iteration 3.1), because the secrets differ in who may hold them:
 *
 *  - `identity` — the Hub's Ed25519 root key. Owned by the gateway account, exactly 0600. Strongest policy,
 *    no standing exceptions: a legacy foreign-owned file is MIGRATED (rewritten as an owned 0600 file with
 *    identical bytes) or the Hub refuses to start.
 *  - `private`  — `hub_credential` (holds the hub's mTLS device key) and `mobile_authorizations`. Same as
 *    identity, except that if migration is impossible a group-READ-only file is tolerated (loudly): local
 *    control must not depend on the optional cloud credential.
 *  - `shared`   — root-minted secrets the unprivileged gateway reads through its group
 *    (`driver_secret_encryption_key`). Root owns them; the gateway never modifies them. Fails on world
 *    access, group-write, a symlink, or an owner that is neither root nor the gateway.
 */
export type SecretClass = "identity" | "private" | "shared";

/** What {@link SecretStore.assertPermissions} found/did. Everything except `ok`/`absent` deserves a log line. */
export interface PermissionVerdict {
  status: "ok" | "absent" | "tightened" | "migrated" | "tolerated-group-read" | "unsupported-platform";
  detail?: string;
}

/** A secret is exposed, is not the plain file it must be, or could not be brought to policy. Fatal; nothing is regenerated. */
export class SecretPermissionError extends Error {
  readonly code = "secret_permission_fault";
  constructor(readonly secret: string, reason: string) {
    super(
      `Refusing to start: secret "${secret}" ${reason}. Nothing was regenerated. ` +
        `Fix it (regular file, no access for other accounts, owned by the gateway account for private secrets); ` +
        `if it was ever readable by other accounts, treat that key as exposed. ` +
        `On native-linux, run recover.sh as root.`,
    );
    this.name = "SecretPermissionError";
  }
}

/** The store's check if it has one; an in-memory store has nothing on disk to inspect. */
export function assertSecretPermissions(store: SecretStore, name: string, klass: SecretClass): PermissionVerdict {
  const verdict = store.assertPermissions
    ? store.assertPermissions(name, klass)
    : ({ status: "ok", detail: "in-memory store" } as PermissionVerdict);
  // Never silent: a corrected, migrated or tolerated file is a deployment condition an installer should see.
  // (Names, classes and modes only — never contents.)
  if (verdict.status === "tightened" || verdict.status === "migrated" || verdict.status === "tolerated-group-read") {
    console.warn(`[secrets] ${name} (${klass}): ${verdict.status} (${verdict.detail ?? ""})`);
  }
  return verdict;
}

class FileSecretStore implements SecretStore {
  constructor(private readonly dir: string) {}
  private path(name: string): string {
    // Defensive: secret names are internal constants, but never allow path escapes.
    if (!/^[a-z0-9_]+$/i.test(name)) throw new Error(`invalid secret name: ${name}`);
    return join(this.dir, name);
  }
  get(name: string): string | null {
    const p = this.path(name);
    return existsSync(p) ? readFileSync(p, "utf8").trim() : null;
  }
  /**
   * Applies the policy of `klass` (see {@link SecretClass}). Inspected on an opened descriptor —
   * `O_NOFOLLOW|O_NONBLOCK`, then `fstat`/`fchmod` on that same fd — so what is checked is what is
   * corrected (no path race), a symlink is never followed, and a FIFO cannot hang startup.
   *
   * Common: absent→ok (first boot); symlink/directory/FIFO→FAIL; world-writable directory→FAIL; any
   * world bit→FAIL (a human decides: the key may be exposed). Windows→not enforced (POSIX modes mean nothing).
   *
   * identity/private, file owned by us: group bits → tighten to 0600 (strictly narrowing).
   * identity/private, file owned by ROOT but not us (the legacy `root:supreme` 0640 left by the old restore
   *   script; any other owner → FAIL): group-WRITE → FAIL (its contents are not trustworthy, so it is neither read nor copied);
   *   otherwise MIGRATE — read the bytes through the already-validated descriptor and atomically rewrite
   *   them as OUR 0600 file (byte-identical: it is the same identity). The gateway may do this without
   *   root because the deployment lets it write the directory (ACL `u:supreme:rwx`), and replacing a
   *   directory entry does not require owning the old file. If migration is impossible: identity → FAIL;
   *   private → tolerate a group-read-only file, loudly.
   * shared: owner must be root or us; group-write → FAIL; never modified.
   */
  assertPermissions(name: string, klass: SecretClass): PermissionVerdict {
    if (process.platform === "win32") return { status: "unsupported-platform" };
    const path = this.path(name);
    let dirMode: number;
    try {
      const d = statSync(this.dir);
      if (!d.isDirectory()) throw new SecretPermissionError(name, "lives in a path that is not a directory");
      dirMode = d.mode & 0o777;
    } catch (err) {
      if (err instanceof SecretPermissionError) throw err;
      if ((err as NodeJS.ErrnoException).code === "ENOENT") return { status: "absent" };
      throw err;
    }
    if (dirMode & 0o002) throw new SecretPermissionError(name, `is in a world-writable directory (mode ${dirMode.toString(8)})`);

    let fd: number;
    try {
      fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    } catch (err) {
      const code = (err as NodeJS.ErrnoException).code;
      if (code === "ENOENT") return { status: "absent" };
      if (code === "ELOOP" || code === "EMLINK") throw new SecretPermissionError(name, "is a symbolic link");
      if (code === "EACCES" || code === "EPERM") throw new SecretPermissionError(name, "exists but cannot be opened by this account");
      throw err;
    }
    try {
      const st = fstatSync(fd);
      if (!st.isFile()) throw new SecretPermissionError(name, "is not a regular file");
      const mode = st.mode & 0o777;
      const euid = process.geteuid?.();
      const ours = st.uid === euid;
      if (mode & 0o007) throw new SecretPermissionError(name, `is accessible to all local accounts (mode ${mode.toString(8)})`);

      if (klass === "shared") {
        if (!ours && st.uid !== 0) throw new SecretPermissionError(name, `is owned by an unrelated account (uid ${st.uid})`);
        if (mode & 0o020) throw new SecretPermissionError(name, `is group-writable (mode ${mode.toString(8)})`);
        return { status: "ok" };
      }

      if (ours) {
        if (mode & 0o070) {
          fchmodSync(fd, 0o600);
          return { status: "tightened", detail: `mode ${mode.toString(8)} -> 600` };
        }
        return { status: "ok" };
      }

      // Foreign-owned identity/private secret. The only legitimate legacy owner is root (the old restore/recover
      // scripts); a file owned by any other account is not something this Hub's tooling ever produced.
      if (st.uid !== 0) {
        throw new SecretPermissionError(name, `is owned by an unrelated account (uid ${st.uid}); only a root-restored legacy file is migrated`);
      }
      if (mode & 0o020) throw new SecretPermissionError(name, `is group-writable and owned by another account (uid ${st.uid}, mode ${mode.toString(8)})`);
      try {
        const bytes = readFileSync(fd);
        this.writeBytes(name, bytes);
        return { status: "migrated", detail: `owned by uid ${st.uid} mode ${mode.toString(8)} -> owned by uid ${euid} mode 600, bytes identical` };
      } catch (err) {
        const code = (err as NodeJS.ErrnoException).code ?? "unknown";
        if (klass === "private" && (mode & 0o040)) {
          return { status: "tolerated-group-read", detail: `owned by uid ${st.uid} mode ${mode.toString(8)}; migration failed (${code}); run recover.sh` };
        }
        throw new SecretPermissionError(
          name,
          `is owned by another account (uid ${st.uid}, mode ${mode.toString(8)}) and could not be migrated to this account (${code})`,
        );
      }
    } finally {
      closeSync(fd);
    }
  }

  /**
   * Atomic replace (§ F2/F3 Phase 1): write a complete temp file in the SAME directory, fsync it,
   * then rename over the target. A crash or power loss leaves either the old value or the new
   * one — never a truncated file. (The Hub identity is stored here; a truncated one used to be
   * indistinguishable from "first boot" and was silently regenerated.)
   */
  set(name: string, value: string): WriteReceipt {
    if (typeof value !== "string") throw new TypeError(`secret ${name} must be a string`);
    return this.writeBytes(name, Buffer.from(value, "utf8"));
  }

  /**
   * Removes temp files abandoned by an interrupted write (a crash between creating the temp and renaming it).
   * Each holds a full copy of a never-activated secret. Deliberately conservative — a name is only a candidate if
   * it matches the exact temp convention (so never the active secret), and it is removed only if it is a regular
   * file (never a symlink/dir/FIFO), owned by this account, has one link, is at least `minAgeMs` old, and either
   * its writer pid is dead or it is older than `maxLiveAgeMs`. `unlink` never follows a symlink. Never throws.
   */
  sweepStaleTemps(opts: SweepOptions = {}): SweepReport {
    const report: SweepReport = { removed: [], kept: [] };
    const now = opts.now ?? Date.now();
    const minAge = opts.minAgeMs ?? STALE_TEMP_MIN_AGE_MS;
    const maxLiveAge = opts.maxLiveAgeMs ?? STALE_TEMP_MAX_LIVE_AGE_MS;
    const alive = opts.isPidAlive ?? pidAlive;
    let entries: string[];
    try {
      entries = readdirSync(this.dir);
    } catch {
      return report;
    }
    const euid = process.geteuid?.();
    for (const entry of entries) {
      const m = TEMP_NAME.exec(entry);
      if (!m) continue; // not ours to judge, and not worth reporting
      const keep = (reason: string) => report.kept.push({ name: entry, reason });
      try {
        const path = join(this.dir, entry);
        const st = lstatSync(path); // lstat: a symlink is seen as a symlink
        if (!st.isFile()) { keep("not-a-regular-file"); continue; }
        if (euid !== undefined && st.uid !== euid) { keep("not-ours"); continue; }
        if (st.nlink !== 1) { keep("unexpected-hardlinks"); continue; }
        const ageMs = now - st.mtimeMs;
        if (ageMs < 0) { keep("mtime-in-future"); continue; }
        if (ageMs < minAge) { keep("too-recent"); continue; }
        if (ageMs < maxLiveAge && alive(Number(m[2]))) { keep("owner-process-alive"); continue; }
        unlinkSync(path);
        report.removed.push(entry);
      } catch (err) {
        keep(`error-${(err as NodeJS.ErrnoException).code ?? "unknown"}`);
      }
    }
    return report;
  }

  /** See {@link SecretStore.assertWritable}. A directory that does not exist yet is created on first write, so it is not a fault here. */
  assertWritable(): void {
    try {
      accessSync(this.dir, constants.W_OK | constants.X_OK); // access(2): honours ACLs including the mask, unlike parsing the mode
    } catch (err) {
      const code = (err as NodeJS.ErrnoException).code ?? "";
      if (code === "ENOENT") return;
      if (DIR_NOT_WRITABLE_ERRNO.has(code)) throw new SecretDirectoryNotWritableError(null, this.dir, code);
      throw err;
    }
  }

  remove(name: string): void {
    try {
      unlinkSync(this.path(name));
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code !== "ENOENT") throw err;
    }
  }

  /**
   * Durable atomic replace:
   *   create temp exclusively (0600) → fchmod → write → fsync → READ BACK and compare → rename → fsync directory.
   * Anything failing up to and including the compare leaves the previous value intact and no temp file.
   * After the rename the previous value is gone; a directory-fsync refusal that merely means "unsupported" is
   * reported in the receipt, while a real failure throws {@link SecretDurabilityError}`{committed:true}`.
   */
  private writeBytes(name: string, bytes: Buffer): WriteReceipt {
    mkdirSync(this.dir, { recursive: true });
    const target = this.path(name);
    const tmp = `${target}.tmp-${process.pid}-${Date.now().toString(36)}-${randomBytes(3).toString("hex")}`;
    // "wx+": exclusive (never follow or reuse an existing path), read-write so the content can be verified.
    let fd: number;
    try {
      fd = openSync(tmp, "wx+", 0o600);
    } catch (err) {
      const code = (err as NodeJS.ErrnoException).code ?? "";
      if (DIR_NOT_WRITABLE_ERRNO.has(code)) throw new SecretDirectoryNotWritableError(name, this.dir, code);
      throw err;
    }
    try {
      // The mode above is subject to the process umask (a hostile one could even make it unreadable);
      // set it explicitly, BEFORE any secret byte is written.
      fchmodSync(fd, 0o600);
      let off = 0;
      while (off < bytes.length) off += writeSync(fd, bytes, off, bytes.length - off);
      fsyncSync(fd);
      const back = Buffer.alloc(bytes.length);
      let got = 0;
      while (got < bytes.length) {
        const n = readSync(fd, back, got, bytes.length - got, got);
        if (n === 0) break;
        got += n;
      }
      if (got !== bytes.length || !back.equals(bytes) || fstatSync(fd).size !== bytes.length) {
        throw new SecretDurabilityError(name, false, "the bytes read back from disk differ from the bytes written; the previous value was kept");
      }
    } catch (err) {
      closeSync(fd);
      try { unlinkSync(tmp); } catch { /* best effort */ }
      throw err;
    }
    closeSync(fd);
    try {
      renameSync(tmp, target);
    } catch (err) {
      try { unlinkSync(tmp); } catch { /* best effort */ }
      throw err;
    }
    // From here the new value IS in place. Persist the rename itself.
    if (process.platform === "win32") return { durable: false, directorySync: "unsupported" };
    let dfd: number | undefined;
    try {
      dfd = openSync(this.dir, "r");
      fsyncSync(dfd);
      return { durable: true, directorySync: "ok" };
    } catch (err) {
      const code = (err as NodeJS.ErrnoException).code ?? "unknown";
      if (DIR_FSYNC_UNSUPPORTED.has(code) && dfd !== undefined) return { durable: false, directorySync: "unsupported" };
      throw new SecretDurabilityError(
        name,
        true,
        `directory sync failed (${code}) AFTER the rename: the new value is in place but is not confirmed durable, and the previous value could not be preserved`,
      );
    } finally {
      if (dfd !== undefined) {
        try { closeSync(dfd); } catch { /* nothing more to do */ }
      }
    }
  }
}

class MemorySecretStore implements SecretStore {
  private readonly map = new Map<string, string>();
  get(name: string): string | null {
    return this.map.get(name) ?? null;
  }
  set(name: string, value: string): void {
    this.map.set(name, value);
  }
}

/** Build a secrets store: file-backed when a directory is configured, else in-memory. */
export function createSecretStore(dir: string | undefined): SecretStore {
  return dir ? new FileSecretStore(dir) : new MemorySecretStore();
}
