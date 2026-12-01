// Client for the host's port registry, ~/.agents/ports.md, which every agent run on the machine shares. Other
// repositories' clients write the same file, so its row format and its locks are a contract, not this file's choice.
import { randomBytes } from "node:crypto";
import {
  chmodSync, closeSync, fstatSync, futimesSync, linkSync, mkdirSync, openSync, readFileSync, readlinkSync, renameSync,
  rmSync, statSync, unlinkSync, writeFileSync, writeSync,
} from "node:fs";
import { createServer } from "node:net";
import { homedir, hostname } from "node:os";
import { dirname, isAbsolute, join } from "node:path";

/** RUN_REGISTRY_DIR gives a test or a CI job a registry of its own. A relative one is anchored here, so a later chdir moves nothing. */
const dir = () => {
  const d = process.env.RUN_REGISTRY_DIR ?? join(homedir(), ".agents");
  if (d === "") throw new Error("run-registry: RUN_REGISTRY_DIR is set but empty");
  return isAbsolute(d) ? d : `${process.cwd()}/${d}`;
};
const HEADER =
  "# Ports registry — who is RUNNING what, where (atomic-locked)\n" +
  "| port | service | owner (run) | worktree | pid-hint | claimed |\n|---|---|---|---|---|---|\n";
/** Older clients take a `ports.md.lock` this old for abandoned and delete it; a holder renews its own every third of it. */
const STALE_MS = 15_000;
/** Longer than STALE_MS, so one wait outlasts an abandoned `ports.md.lock`. */
const WAIT_MS = STALE_MS + 5_000;
/** A holder publishes its pid right after mkdir, so a `ports.lock` with none this long after its last change is abandoned. */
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

const stamp = (s: { dev: bigint; ino: bigint; mtimeNs: bigint }) => `${s.dev}:${s.ino}:${s.mtimeNs}`;

/**
 * Removes an abandoned `ports.md.lock`: one this protocol wrote on this host, whose holder would hold the kernel
 * lock, or any other once STALE_MS old. An older client can replace or renew it at any moment, so the candidate is
 * pinned by an open descriptor (its inode cannot be reused) and moved to a name of this call's own. What was moved
 * is deleted if it is the file judged, and otherwise linked back while the name is still free; a link that fails
 * for another reason leaves it aside.
 */
function reclaimFile(lock: string, token: string): void {
  const aside = `${lock}.${token.replaceAll(":", "-")}.reclaim`;
  let pin: number | undefined;
  try {
    let judged: string;
    try {
      pin = openSync(lock, "r");
      const st = fstatSync(pin, { bigint: true });
      if (!readFileSync(pin, "utf8").startsWith(TOKEN) && Date.now() - Number(st.mtimeMs) <= STALE_MS) return;
      judged = stamp(st);
      renameSync(lock, aside);
    } catch {
      return; // released meanwhile, or nothing this can judge
    }
    let stale = false;
    try {
      stale = stamp(statSync(aside, { bigint: true })) === judged;
    } catch {}
    if (!stale)
      try {
        linkSync(aside, lock);
      } catch (e) {
        if (code(e) !== "EEXIST") throw e; // left aside, not deleted: it may be a live lock
      }
    unlinkSync(aside);
  } finally {
    if (pin !== undefined) closeSync(pin);
  }
}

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

function releaseDir(lock: string): void {
  try {
    if (readFileSync(`${lock}/owner`, "utf8") === String(process.pid)) rmSync(lock, { recursive: true, force: true });
  } catch {}
}

async function until<T>(attempt: () => T | undefined, lock: string): Promise<T> {
  const deadline = Date.now() + WAIT_MS;
  for (;;) {
    const got = attempt();
    if (got !== undefined) return got;
    if (Date.now() >= deadline) throw new Error(`run-registry: ${lock} stayed held for ${WAIT_MS / 1000} s`);
    await sleep(50);
  }
}

/**
 * The file `path` names through its symlinks, or would create through a dangling one. A target is joined as written,
 * for the kernel to resolve: realpathSync folds a `..` before it follows the symlink ahead of it.
 */
function through(path: string): string {
  let file = path;
  for (let hops = 0; hops <= 40; hops++) {
    let to: string;
    try {
      to = readlinkSync(file);
    } catch {
      return file; // no link, or a path whose fault the read that follows reports
    }
    file = isAbsolute(to) ? to : `${dirname(file)}/${to}`;
  }
  throw new Error(`run-registry: ${path}: too many levels of symbolic links`);
}

/**
 * Runs `fn`, given the registry file's path, holding its three locks, always taken in this order:
 * 1. an exclusive SQLite transaction on `ports.md.lock.db` that never writes. The kernel frees it when its process
 *    dies, so clients of this protocol exclude each other by it alone and never reclaim a lock from each other;
 * 2. the O_EXCL file `ports.md.lock`, then 3. the directory `ports.lock`: the locks of older clients, which take one
 *    of them alone and may break it under its holder. So a release removes a lock only while it is still the one
 *    taken, and a break made between that check and the removal, or at the same instant as another, still splits it.
 * `ports.md.lock.db` is never deleted or replaced, and nothing else in the process may open it: closing any
 * descriptor on it drops the kernel lock. `fn` must not take the lock again: it would wait for itself. The locks
 * last until `fn` settles or the process dies, so a worker thread terminated inside `fn` strands `ports.lock`.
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
    try {
      chmodSync(`${file}.lock.db`, 0o600); // SQLite made it under the umask: another user's read lock would shut every claim out
    } catch {}
    db.exec("PRAGMA busy_timeout = 0");
    await until(() => takeKernel(db), `${file}.lock.db`);
    const token = `${TOKEN}${process.pid}:${randomBytes(8).toString("hex")}`;
    const held = (fd = await until(() => takeFile(`${file}.lock`, token), `${file}.lock`));
    renewal = setInterval(() => {
      try {
        const now = new Date();
        futimesSync(held, now, now);
      } catch {}
    }, STALE_MS / 3);
    renewal.unref(); // a process with nothing else pending exits, rather than hold the locks for good
    dirHeld = await until(() => takeDir(dirLock), dirLock);
    return await fn(through(file));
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

/** Only a registry that does not exist yet is empty; one that cannot be read is an error. */
function lines(file: string): string[] {
  try {
    return readFileSync(file, "utf8").split("\n");
  } catch (e) {
    if (code(e) !== "ENOENT") throw e;
    return HEADER.split("\n");
  }
}

/** Readers take no lock, so the file is only ever replaced whole. The copy keeps its mode; a new registry starts private. */
function replace(file: string, next: string[]): void {
  const mode = (statSync(file, { throwIfNoEntry: false })?.mode ?? 0o600) & 0o7777;
  const tmp = `${file}.${process.pid}-${randomBytes(4).toString("hex")}.tmp`;
  try {
    writeFileSync(tmp, next.join("\n"), { flag: "wx", mode });
    chmodSync(tmp, mode); // the mode given at creation is cut by the umask
    renameSync(tmp, file);
  } catch (e) {
    rmSync(tmp, { force: true });
    throw e;
  }
}

const cells = (line: string) => line.split("|").map((c) => c.trim());
const DIGITS = /^\d+$/;
/** The fifth cell is a pid in this column order, and the worktree's path in the one the first version of this template wrote. */
const current = (c: string[]) => PID.test(c[5] ?? "");

/**
 * The ports a line reserves: its first cell, read as loosely as the other clients read it so that none they count is
 * missed, and its third in a row of the first column order, where a pid follows the port.
 */
const portsOf = (line: string): number[] => {
  const c = cells(line);
  const ports = [Number.parseInt(c[1] ?? "", 10)];
  if (!current(c) && DIGITS.test(c[3] ?? "") && DIGITS.test(c[4] ?? "")) ports.push(Number(c[3]));
  return ports.filter(Number.isInteger);
};

/**
 * A whole row of this column order whose owner cell is `runId`; nothing looser is ever dropped. In the first order
 * that cell is a port, which a run id can equal.
 */
const owns = (line: string, runId: string): boolean => {
  const c = cells(line);
  return line.startsWith("|") && c.length === 8 && c[7] === "" && DIGITS.test(c[1] ?? "") && c[3] === runId && current(c);
};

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
function cell(name: string, value: unknown): void {
  if (typeof value !== "string" || !CELL.test(value)) throw new Error(`run-registry: ${name} ${JSON.stringify(value)} cannot be a table cell`);
}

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
  for (const [name, value] of Object.entries({ runId, service, worktree })) cell(name, value);
  if (!Number.isInteger(ownerPid) || !PID.test(String(ownerPid))) throw new Error(`run-registry: invalid owner pid ${ownerPid}`);
  if (!Number.isInteger(base) || !Number.isInteger(span) || base < 1 || span < 1 || base + span > 65_536)
    throw new Error(`run-registry: invalid port range ${base} + ${span}`);
  return withLock(async (file) => {
    const kept = lines(file).filter((l) => !(owns(l, runId) && gone(cells(l)[5] ?? "")));
    const taken = new Set(kept.flatMap(portsOf));
    let port = base;
    while (taken.has(port) || !(await free(port)))
      if (++port >= base + span) throw new Error(`run-registry: no free port in ${base}-${base + span - 1} for ${service}`);
    const row = `| ${port} | ${service} | ${runId} | ${worktree} | ${ownerPid} | ${new Date().toISOString()} |`;
    replace(file, [...(kept.at(-1) === "" ? kept.slice(0, -1) : kept), row, ""]);
    return port;
  });
}

export async function release(runId: string): Promise<void> {
  cell("runId", runId); // an empty one would match a row that names no owner
  await withLock((file) => {
    const all = lines(file);
    const kept = all.filter((l) => !owns(l, runId));
    if (kept.length !== all.length) replace(file, kept);
  });
}
