// Client for the host's port registry, ~/.agents/ports.md, which every agent run on the machine shares.
// The row format and the locks are a contract with other repositories' clients, not this file's choice:
// - a line whose first cell is a number claims that port, whoever wrote it;
// - a client copies every line it does not own byte for byte, and drops only its own run's rows;
// - readers take no lock, so the file is only ever replaced whole, by rename.
import { randomBytes } from "node:crypto";
import {
  closeSync, existsSync, fstatSync, mkdirSync, openSync, readFileSync, realpathSync, renameSync, rmSync, statSync,
  unlinkSync, writeFileSync, writeSync,
} from "node:fs";
import { createServer } from "node:net";
import { homedir, hostname } from "node:os";
import { join } from "node:path";

/** RUN_REGISTRY_DIR gives a test or a CI job a registry of its own. */
const dir = () => process.env.RUN_REGISTRY_DIR ?? join(homedir(), ".agents");
const HEADER =
  "# Ports registry — who is RUNNING what, where (atomic-locked)\n" +
  "| port | service | owner (run) | worktree | pid-hint | claimed |\n|---|---|---|---|---|---|\n";
/** Older clients delete a `ports.md.lock` this old, so whatever runs under the lock must take far less. */
const STALE_MS = 15_000;
/** Longer than STALE_MS, so an abandoned lock is always reclaimed before a caller gives up. */
const WAIT_MS = STALE_MS + 5_000;
/** How long a `ports.lock` may stand without a valid owner: its holder writes one at once. */
const OWNER_GRACE_MS = 2_000;
/** Starts what this protocol writes into `ports.md.lock` on this host: another host sharing the directory may not share the kernel lock. */
const TOKEN = `k1:${encodeURIComponent(hostname())}:`;

type Db = { exec(sql: string): void; close(): void };
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const code = (e: unknown) => (e as { code?: string }).code;

/** SQLITE_BUSY, which Node reports as `errcode` and Bun as `errno`. */
function busy(e: unknown): boolean {
  const { errcode, errno } = e as { errcode?: unknown; errno?: unknown };
  const n = typeof errcode === "number" ? errcode : errno;
  return typeof n === "number" && (n & 0xff) === 5;
}

function takeKernel(db: Db): true | undefined {
  try {
    db.exec("PRAGMA journal_mode = MEMORY"); // no journal file beside a database that is only ever locked
    db.exec("BEGIN EXCLUSIVE");
    return true;
  } catch (e) {
    if (busy(e)) return undefined;
    throw e;
  }
}

/** True only when the kernel says no such process: one this user may not signal (EPERM) is alive. */
function gone(pid: string): boolean {
  if (!/^[1-9]\d{0,8}$/.test(pid)) return false;
  try {
    process.kill(Number(pid), 0);
    return false;
  } catch (e) {
    return code(e) === "ESRCH";
  }
}

/**
 * Removes an abandoned `ports.md.lock`. One this protocol wrote on this host has no live holder, which would hold
 * the kernel lock; any other is abandoned once older than STALE_MS. Only an older client can replace it meanwhile, so
 * it is unlinked only while the path still names the file judged, which the open descriptor keeps from being reused.
 */
function reclaimFile(lock: string): void {
  let pin: number;
  try {
    pin = openSync(lock, "r");
  } catch {
    return;
  }
  try {
    const judged = fstatSync(pin, { bigint: true });
    if (!readFileSync(pin, "utf8").startsWith(TOKEN) && Date.now() - Number(judged.mtimeMs) <= STALE_MS) return;
    const now = statSync(lock, { bigint: true });
    if (now.ino === judged.ino && now.dev === judged.dev && now.mtimeNs === judged.mtimeNs) unlinkSync(lock);
  } catch {
  } finally {
    closeSync(pin);
  }
}

/** Unlinks the lock only while it is still the file `fd` holds open: an older client may have broken it and taken its own. */
function releaseFile(lock: string, fd: number): void {
  try {
    const at = statSync(lock, { bigint: true });
    const own = fstatSync(fd, { bigint: true });
    if (at.ino === own.ino && at.dev === own.dev) unlinkSync(lock);
  } catch {
  } finally {
    closeSync(fd);
  }
}

function takeFile(lock: string, token: string): number | undefined {
  let fd: number;
  try {
    fd = openSync(lock, "wx", 0o600);
  } catch (e) {
    if (code(e) !== "EEXIST") throw e;
    reclaimFile(lock);
    return undefined;
  }
  try {
    writeSync(fd, token);
  } catch (e) {
    releaseFile(lock, fd);
    throw e;
  }
  return fd;
}

/** Removes an abandoned `ports.lock`: its owner's pid names no process, or it has had no valid owner for OWNER_GRACE_MS. */
function breakDeadDir(lock: string): void {
  try {
    const st = statSync(lock);
    let owner = "";
    try {
      owner = readFileSync(`${lock}/owner`, "utf8").trim();
    } catch {}
    const valid = /^[1-9]\d{0,8}$/.test(owner);
    if (valid ? gone(owner) : Date.now() - st.mtimeMs > OWNER_GRACE_MS) rmSync(lock, { recursive: true, force: true });
  } catch {}
}

function takeDir(lock: string): true | undefined {
  try {
    mkdirSync(lock);
  } catch (e) {
    if (code(e) !== "EEXIST") throw e;
    breakDeadDir(lock);
    return undefined;
  }
  // Renamed into place, so a crash never leaves an owner file without its pid.
  writeFileSync(`${lock}/owner.${process.pid}`, String(process.pid));
  renameSync(`${lock}/owner.${process.pid}`, `${lock}/owner`);
  return true;
}

/** Removes the directory only while its owner is still this process: an older client may have broken it and taken its own. */
function releaseDir(lock: string): void {
  try {
    if (readFileSync(`${lock}/owner`, "utf8") === String(process.pid)) rmSync(lock, { recursive: true, force: true });
  } catch {}
}

async function until<T>(attempt: () => T | undefined, deadline: number, lock: string): Promise<T> {
  for (;;) {
    const got = attempt();
    if (got !== undefined) return got;
    if (Date.now() >= deadline) throw new Error(`run-registry: ${lock} stayed held for ${WAIT_MS / 1000} s`);
    await sleep(50);
  }
}

/**
 * Runs `fn`, given the registry's path, holding its three locks. Every client that takes more than one takes them in
 * this order:
 * 1. an exclusive SQLite transaction on `ports.md.lock.db` that never writes. The kernel frees it when its process
 *    dies, so clients of this protocol exclude each other by it alone and never reclaim a lock from each other;
 * 2. the file `ports.md.lock`, created with O_EXCL, then 3. the directory `ports.lock`: the locks of clients that
 *    predate the first and take one of them alone. Both can go once no such client is left.
 * Nothing else in the process may open `ports.md.lock.db`: closing any descriptor on it drops the kernel lock.
 */
export async function withLock<T>(fn: (file: string) => T | Promise<T>): Promise<T> {
  const d = dir();
  mkdirSync(d, { recursive: true });
  const file = `${d}/ports.md`;
  const dirLock = `${d}/ports.lock`;
  const deadline = Date.now() + WAIT_MS;
  // Named at run time: bun:sqlite under Bun, node:sqlite under Node, and neither's type declarations are needed.
  const sqlite = await import(process.versions.bun ? "bun:sqlite" : "node:sqlite");
  const db: Db = new (sqlite.Database ?? sqlite.DatabaseSync)(`${file}.lock.db`);
  let fd: number | undefined;
  let dirHeld: true | undefined;
  try {
    db.exec("PRAGMA busy_timeout = 0");
    await until(() => takeKernel(db), deadline, `${file}.lock.db`);
    const token = `${TOKEN}${process.pid}:${randomBytes(8).toString("hex")}`;
    fd = await until(() => takeFile(`${file}.lock`, token), deadline, `${file}.lock`);
    dirHeld = await until(() => takeDir(dirLock), deadline, dirLock);
    return await fn(file);
  } finally {
    if (dirHeld) releaseDir(dirLock);
    if (fd !== undefined) releaseFile(`${file}.lock`, fd);
    try {
      db.exec("ROLLBACK");
    } catch {}
    db.close();
  }
}

const lines = (file: string) => (existsSync(file) ? readFileSync(file, "utf8") : HEADER).split("\n");

/** The copy takes the file's mode, which a rename would otherwise swap for the default; a new registry starts private. */
function replace(file: string, next: string[]): void {
  const target = existsSync(file) ? realpathSync(file) : file;
  const mode = existsSync(target) ? statSync(target).mode & 0o7777 : 0o600;
  const tmp = `${target}.${process.pid}-${randomBytes(4).toString("hex")}.tmp`;
  try {
    writeFileSync(tmp, next.join("\n"), { flag: "wx", mode });
    renameSync(tmp, target);
  } catch (e) {
    rmSync(tmp, { force: true });
    throw e;
  }
}

/** The port a line claims, read as loosely as the other clients read it, so no line they count is missed here. */
const portOf = (line: string): number | undefined => {
  const port = Number.parseInt(line.split("|")[1] ?? "", 10);
  return Number.isInteger(port) ? port : undefined;
};
/** Only the owner cell: a run id can equal another row's service. */
const ownedBy = (line: string, runId: string) => portOf(line) !== undefined && line.split("|")[3]?.trim() === runId;

/** Whether nothing listens on `port` on either loopback address: a process the registry never heard of may. */
async function free(port: number): Promise<boolean> {
  for (const host of ["127.0.0.1", "::1"]) {
    const failed = await new Promise<string | undefined>((done) => {
      const srv = createServer();
      srv.once("error", (e: Error & { code?: string }) => done(e.code ?? "EUNKNOWN"));
      srv.listen({ port, host, exclusive: true }, () => srv.close(() => done(undefined)));
    });
    // A machine without an IPv6 loopback has no listener there.
    if (failed !== undefined && !(host === "::1" && (failed === "EAFNOSUPPORT" || failed === "EADDRNOTAVAIL"))) return false;
  }
  return true;
}

/** A value a row can hold and an exact match can find again: no "|", line break, or outer space. */
const CELL = /^[^|\s](?:[^|\r\n]*[^|\s])?$/;

/**
 * Claims the first port in [base, base + span) that no line lists and nothing listens on, in one row under `runId`,
 * so other runs pick around it before anything listens. `ownerPid` must be the long-lived process the claim lasts
 * for (the agent.sh shell), never this short script: once it is gone, this run's next claim drops the row.
 */
export async function claim(o: {
  runId: string; service: string; ownerPid: number; worktree: string; base: number; span: number;
}): Promise<number> {
  for (const [name, cell] of Object.entries({ runId: o.runId, service: o.service, worktree: o.worktree }))
    if (!CELL.test(cell)) throw new Error(`run-registry: ${name} ${JSON.stringify(cell)} cannot be a table cell`);
  if (!Number.isInteger(o.ownerPid) || o.ownerPid <= 0) throw new Error(`run-registry: invalid owner pid ${o.ownerPid}`);
  return withLock(async (file) => {
    const kept = lines(file).filter((l) => !(ownedBy(l, o.runId) && gone(l.split("|")[5]?.trim() ?? "")));
    const taken = new Set(kept.map(portOf));
    let port = o.base;
    while (taken.has(port) || !(await free(port)))
      if (++port >= o.base + o.span) throw new Error(`run-registry: no free port in ${o.base}-${o.base + o.span - 1} for ${o.service}`);
    const row = `| ${port} | ${o.service} | ${o.runId} | ${o.worktree} | ${o.ownerPid} | ${new Date().toISOString()} |`;
    replace(file, [...(kept.at(-1) === "" ? kept.slice(0, -1) : kept), row, ""]);
    return port;
  });
}

/** Drops every row `runId` owns, and no other. */
export const release = (runId: string): Promise<void> =>
  withLock((file) => {
    const all = lines(file);
    const kept = all.filter((l) => !ownedBy(l, runId));
    if (kept.length !== all.length) replace(file, kept);
  });
