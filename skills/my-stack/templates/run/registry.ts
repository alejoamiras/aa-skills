// Client for the host's port registry, ~/.agents/ports.md, which every agent run on the machine shares. Other
// repositories' clients write the same file, so its row format and its locks are a contract, not this file's choice.
import { randomBytes } from "node:crypto";
import {
  chmodSync, closeSync, existsSync, fstatSync, futimesSync, linkSync, mkdirSync, openSync, readFileSync, realpathSync, renameSync,
  rmSync, statSync, unlinkSync, writeFileSync, writeSync,
} from "node:fs";
import { createServer } from "node:net";
import { homedir, hostname } from "node:os";
import { join } from "node:path";

/** RUN_REGISTRY_DIR gives a test or a CI job a registry of its own. */
const dir = () => process.env.RUN_REGISTRY_DIR ?? join(homedir(), ".agents");
const HEADER =
  "# Ports registry — who is RUNNING what, where (atomic-locked)\n" +
  "| port | service | owner (run) | worktree | pid-hint | claimed |\n|---|---|---|---|---|---|\n";
/** Older clients take a `ports.md.lock` this old for abandoned and delete it; a holder renews its own every third of it. */
const STALE_MS = 15_000;
/** The wait for the kernel lock, then again for the two path locks: longer than STALE_MS, so an abandoned one is reclaimed first. */
const WAIT_MS = STALE_MS + 5_000;
/** How long a `ports.lock` may stand with no pid in its owner file: its holder writes one at once. */
const OWNER_GRACE_MS = 2_000;
/** Starts what this protocol writes into `ports.md.lock` on this host: another host sharing the directory may not share the kernel lock. */
const TOKEN = `k1:${encodeURIComponent(hostname())}:`;
const PID = /^[1-9]\d{0,8}$/;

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
  if (!PID.test(pid)) return false;
  try {
    process.kill(Number(pid), 0);
    return false;
  } catch (e) {
    return code(e) === "ESRCH";
  }
}

/**
 * Removes an abandoned `ports.md.lock`. One this protocol wrote on this host has no live holder, which would hold
 * the kernel lock; any other is abandoned once STALE_MS old. Only an older client can replace or renew it meanwhile,
 * so it is moved to a name only this call uses and deleted only if it is still the file judged, unrenewed (the open
 * descriptor keeps its inode from being reused). Any other file goes back, unless an acquirer took the name first.
 */
function reclaimFile(lock: string, token: string): void {
  let pin: number;
  try {
    pin = openSync(lock, "r");
  } catch {
    return;
  }
  try {
    const judged = fstatSync(pin, { bigint: true });
    if (!readFileSync(pin, "utf8").startsWith(TOKEN) && Date.now() - Number(judged.mtimeMs) <= STALE_MS) return;
    const aside = `${lock}.${token.replaceAll(":", "-")}.reclaim`;
    renameSync(lock, aside);
    try {
      const moved = statSync(aside, { bigint: true });
      if (moved.ino !== judged.ino || moved.dev !== judged.dev || moved.mtimeNs !== judged.mtimeNs) linkSync(aside, lock);
    } finally {
      unlinkSync(aside);
    }
  } catch {
  } finally {
    closeSync(pin);
  }
}

/** Unlinks the lock only if it is still the file `fd` holds open: an older client may have broken it and taken its own. */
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
    reclaimFile(lock, token);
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

/** Removes an abandoned `ports.lock`: its owner's pid names no process, or its owner file has held no pid for OWNER_GRACE_MS. */
function breakDeadDir(lock: string): void {
  try {
    const st = statSync(lock);
    let owner = "";
    try {
      owner = readFileSync(`${lock}/owner`, "utf8").trim();
    } catch (e) {
      if (code(e) !== "ENOENT" && code(e) !== "ENOTDIR") return; // unreadable is not ownerless
    }
    if (PID.test(owner) ? gone(owner) : Date.now() - st.mtimeMs > OWNER_GRACE_MS) rmSync(lock, { recursive: true, force: true });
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

/** Removes the directory only if its owner is still this process: an older client may have broken it and taken its own. */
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
 *    predate the first and take one of them alone. Either can still be split by such a client breaking it at the
 *    same instant as another, and both can go once no such client is left.
 * `ports.md.lock.db` is never deleted or replaced, and nothing else in the process may open it: closing any
 * descriptor on it drops the kernel lock. `fn` must not take the lock again: it would wait for itself.
 */
export async function withLock<T>(fn: (file: string) => T | Promise<T>): Promise<T> {
  const d = dir();
  mkdirSync(d, { recursive: true });
  const file = `${d}/ports.md`;
  const dirLock = `${d}/ports.lock`;
  // Named at run time: bun:sqlite under Bun, node:sqlite under Node, and neither's type declarations are needed.
  const sqlite = await import(process.versions.bun ? "bun:sqlite" : "node:sqlite");
  const db: Db = new (sqlite.Database ?? sqlite.DatabaseSync)(`${file}.lock.db`);
  let fd: number | undefined;
  let renewal: ReturnType<typeof setInterval> | undefined;
  let dirHeld: true | undefined;
  try {
    db.exec("PRAGMA busy_timeout = 0");
    await until(() => takeKernel(db), Date.now() + WAIT_MS, `${file}.lock.db`);
    const token = `${TOKEN}${process.pid}:${randomBytes(8).toString("hex")}`;
    const deadline = Date.now() + WAIT_MS;
    const held = (fd = await until(() => takeFile(`${file}.lock`, token), deadline, `${file}.lock`));
    renewal = setInterval(() => {
      try {
        const now = new Date();
        futimesSync(held, now, now);
      } catch {}
    }, STALE_MS / 3);
    dirHeld = await until(() => takeDir(dirLock), deadline, dirLock);
    return await fn(file);
  } finally {
    clearInterval(renewal);
    if (dirHeld) releaseDir(dirLock);
    if (fd !== undefined) releaseFile(`${file}.lock`, fd);
    try {
      db.exec("ROLLBACK");
    } catch {}
    db.close();
  }
}

const lines = (file: string) => (existsSync(file) ? readFileSync(file, "utf8") : HEADER).split("\n");

/** Readers take no lock, so the file is only ever replaced whole. The copy keeps its mode; a new registry starts private. */
function replace(file: string, next: string[]): void {
  const target = existsSync(file) ? realpathSync(file) : file;
  const mode = existsSync(target) ? statSync(target).mode & 0o7777 : 0o600;
  const tmp = `${target}.${process.pid}-${randomBytes(4).toString("hex")}.tmp`;
  try {
    writeFileSync(tmp, next.join("\n"), { flag: "wx", mode });
    chmodSync(tmp, mode); // the mode given at creation is cut by the umask
    renameSync(tmp, target);
  } catch (e) {
    rmSync(tmp, { force: true });
    throw e;
  }
}

/**
 * The ports a line reserves, read as loosely as the other clients read them so that none they count is missed: its
 * first cell, and its third, where the first version of this template wrote the port.
 */
const portsOf = (line: string): number[] => {
  const cells = line.split("|");
  return [cells[1], cells[3]].map((c) => Number.parseInt(c ?? "", 10)).filter(Number.isInteger);
};

/** A complete row `runId` owns; nothing looser is ever dropped. Only the owner cell decides: a run id can equal another row's service. */
const owns = (line: string, runId: string): boolean => {
  const c = line.split("|");
  return c.length === 8 && c[0] === "" && c[7]?.trim() === "" && /^\d+$/.test(c[1]?.trim() ?? "") && c[3]?.trim() === runId;
};

/** A process the registry never heard of may listen on a port no line lists. */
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
 * Claims the first port in [base, base + span) that no line reserves and nothing listens on (TCP, either loopback
 * address), in a row under `runId`, so other runs pick around it before anything listens. `ownerPid` must be the
 * long-lived process the claim lasts for (the agent.sh shell), never this short script: once it is gone, this run's
 * next claim drops the row.
 */
export async function claim(o: {
  runId: string; service: string; ownerPid: number; worktree: string; base: number; span: number;
}): Promise<number> {
  const { runId, service, ownerPid, worktree, base, span } = o; // read once: the caller may change `o` during the wait
  for (const [name, cell] of Object.entries({ runId, service, worktree }))
    if (!CELL.test(cell)) throw new Error(`run-registry: ${name} ${JSON.stringify(cell)} cannot be a table cell`);
  if (!PID.test(String(ownerPid))) throw new Error(`run-registry: invalid owner pid ${ownerPid}`);
  if (!Number.isInteger(base) || !Number.isInteger(span) || base < 1 || span < 1 || base + span > 65_536)
    throw new Error(`run-registry: invalid port range ${base} + ${span}`);
  return withLock(async (file) => {
    const kept = lines(file).filter((l) => !(owns(l, runId) && gone(l.split("|")[5]?.trim() ?? "")));
    const taken = new Set(kept.flatMap(portsOf));
    let port = base;
    while (taken.has(port) || !(await free(port)))
      if (++port >= base + span) throw new Error(`run-registry: no free port in ${base}-${base + span - 1} for ${service}`);
    const row = `| ${port} | ${service} | ${runId} | ${worktree} | ${ownerPid} | ${new Date().toISOString()} |`;
    replace(file, [...(kept.at(-1) === "" ? kept.slice(0, -1) : kept), row, ""]);
    return port;
  });
}

/** Drops every row `runId` owns. */
export const release = (runId: string): Promise<void> =>
  withLock((file) => {
    const all = lines(file);
    const kept = all.filter((l) => !owns(l, runId));
    if (kept.length !== all.length) replace(file, kept);
  });
