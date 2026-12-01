import { afterAll, beforeAll, expect, mock, test } from "bun:test";
import {
  chmodSync, closeSync, existsSync, fstatSync, lstatSync, mkdirSync, mkdtempSync, openSync, readdirSync, readFileSync, rmSync, statSync,
  symlinkSync, utimesSync, writeFileSync,
} from "node:fs";
import { type AddressInfo, createServer } from "node:net";
import * as os from "node:os";
import { hostname, tmpdir } from "node:os";
import { basename, join, resolve } from "node:path";

type Client = typeof import("../skills/my-stack/templates/run/registry.ts");
let claim: Client["claim"];
let release: Client["release"];
let withLock: Client["withLock"];
let T: string;
let outer: string | undefined;
/** The pid of a process that has exited and been reaped. */
let DEAD: number;
const realOs = { ...os };
// Name filters can skip both hooks, so discovery must leave shared fixture state alone.
beforeAll(async () => {
  outer = process.env.RUN_REGISTRY_DIR;
  T = mkdtempSync(join(resolve(tmpdir()), "run-registry-"));
  const reaped = Bun.spawn(["true"]);
  await reaped.exited;
  DEAD = reaped.pid;
  // The client's home is the suite's directory, so one that lost its override falls back there, never to the host's
  // registry. Bun's homedir() ignores a HOME set at run time, hence the module; both are in place before the client loads.
  mock.module("node:os", () => ({ ...realOs, homedir: () => T }));
  if ((await import("node:os")).homedir() !== T) throw new Error("the suite's home directory did not take");
  process.env.RUN_REGISTRY_DIR = T;
  ({ claim, release, withLock } = await import("../skills/my-stack/templates/run/registry.ts"));
});
afterAll(() => {
  if (T === undefined) return; // setup failed before it changed anything
  mock.module("node:os", () => realOs);
  if (outer === undefined) delete process.env.RUN_REGISTRY_DIR;
  else process.env.RUN_REGISTRY_DIR = outer;
  rmSync(T, { recursive: true, force: true });
});
const CHILD = join(import.meta.dir, "fixtures", "run-registry-child.mjs");
const HEAD =
  "# Ports registry — who is RUNNING what, where (atomic-locked)\n| port | service | owner (run) | worktree | pid-hint | claimed |\n|---|---|---|---|---|---|\n";
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
/** Node joins the multi-process tests only where it has node:sqlite and runs TypeScript as is. */
const NODE = (() => {
  try {
    return Bun.spawnSync(["node", "-e", "require('node:sqlite'); process.exit(+!process.features.typescript)"]).exitCode === 0;
  } catch {
    return false;
  }
})();
const RUNTIMES = NODE ? ["bun", "node"] : ["bun"];

let seq = 0;
function fresh() {
  const dir = join(T, `r${++seq}`);
  mkdirSync(dir);
  process.env.RUN_REGISTRY_DIR = dir;
  return { dir, file: join(dir, "ports.md"), base: 23_000 + seq * 100 };
}
const mine = (base: number, span = 20) => ({ runId: "mine", service: "anvil", ownerPid: process.pid, worktree: "/w/a", base, span });
/** Its home is the suite's directory too: that is where a client that lost its directory argument would fall back. */
const child = (runtime: string, dir: string, ...args: string[]) =>
  Bun.spawn([runtime, CHILD, dir, ...args], { stdout: "pipe", stderr: "inherit", env: { ...process.env, HOME: T } });
const QUIET = ["ports.md", "ports.md.lock.db"];
/** A port nothing on this host listens on. */
const unused = () =>
  new Promise<number>((done) => {
    const srv = createServer().listen(0, () => {
      const { port } = srv.address() as AddressInfo;
      srv.close(() => done(port));
    });
  });
const old = new Date(Date.now() - 16_000);

test("a claim and a release leave every line they did not write unchanged, and take no port a line reserves", async () => {
  const { file } = fresh();
  const b = (await unused()) - 6; // every port below the one the claim must land on is reserved by a line
  const theirs =
    `${HEAD}| ${b} | fork-anvil | other-run | /home/owner/projects/example | ${DEAD} | 2026-11-27T15:31:27.118Z |\n` +
    // a row whose service is this run's id and whose owner only starts with it; a row of this run in all but its port cell
    `|  ${b + 1} | mine|mine-2 | /home/owner/projects/sample | ${DEAD} | - |\nnot a row\n\n| ${b + 2}x | relay | mine | - | ${DEAD} | - |\n` +
    // rows of this run but for a missing last pipe and for an indent; a row in the first template's column order
    `| ${b + 3} | example | mine | scratch | ${DEAD}\n    | ${b + 4} | relay | mine | /w/a | ${DEAD} | t |\n| old-run | relay | ${b + 5} | 1 | /w/old | t |\n` +
    // owners that start with, or are, the number of the one free port; a row in the first order whose run id is a number
    `| ${b + 7} | relay | ${b + 6}c7f | /w/b | ${DEAD} | t |\n| ${b + 8} | relay | ${b + 6} | 42 | ${DEAD} | t |\n| 12345 | relay | ${b + 9} | 1 | /w/old | t |\n`;
  writeFileSync(file, theirs);
  const port = await claim(mine(b, 7));
  expect(port).toBe(b + 6);
  const text = readFileSync(file, "utf8");
  expect(text.slice(0, theirs.length)).toBe(theirs);
  expect(text.slice(theirs.length)).toMatch(new RegExp(`^\\| ${port} \\| anvil \\| mine \\| /w/a \\| ${process.pid} \\| \\S+Z \\|\\n$`));
  await release("mine");
  await release(String(b + 9)); // the port a row in the first order holds where a row now names its owner
  expect(readFileSync(file, "utf8")).toBe(theirs);
});

test("a claim refuses what would break the table or what it could not check, and reads its options once", async () => {
  const { file, base } = fresh();
  const bads: object[] = [{ runId: "a|b" }, { runId: 23_100 }, { service: " anvil" }, { span: 0 }, { base: 0 }, { base: 65_530 }, { ownerPid: 0 }, { ownerPid: "7" }];
  for (const bad of bads) await expect(claim({ ...mine(base), ...bad })).rejects.toThrow(/cannot be a table cell|invalid/);
  await expect(release("")).rejects.toThrow("cannot be a table cell");
  expect(existsSync(file)).toBe(false);
  const changing = mine(base);
  const landing = claim(changing);
  changing.service = "a|b";
  await landing;
  expect(readFileSync(file, "utf8")).not.toContain("a|b");
});

test("a run's next claim drops its rows whose owner process is gone and may take their ports, and keeps a live owner's", async () => {
  const { file } = fresh();
  const b = await unused();
  const live = `| ${b + 1} | relay | mine | /w/a | ${process.pid} | t |`;
  writeFileSync(file, `${HEAD}| ${b} | anvil | mine | /w/a | ${DEAD} | t |\n${live}\n`);
  expect(await claim(mine(b, 1))).toBe(b);
  expect(readFileSync(file, "utf8").split("\n").slice(3)).toEqual([live, expect.stringContaining(`| ${b} | anvil | mine | /w/a | ${process.pid} |`), ""]);
});

test("a relative RUN_REGISTRY_DIR is anchored when a call starts, so a chdir during the call moves nothing; an empty one is refused", async () => {
  const { dir, file, base } = fresh();
  const cwd = process.cwd();
  const away = join(T, `away-${basename(dir)}`);
  mkdirSync(join(away, basename(dir)), { recursive: true }); // where the write would land were the path read again
  process.chdir(T);
  try {
    process.env.RUN_REGISTRY_DIR = basename(dir);
    const landing = claim(mine(base));
    process.chdir(away);
    await landing;
    process.env.RUN_REGISTRY_DIR = "";
    await expect(claim(mine(base))).rejects.toThrow("RUN_REGISTRY_DIR");
  } finally {
    process.chdir(cwd);
    process.env.RUN_REGISTRY_DIR = dir;
  }
  expect(readFileSync(file, "utf8")).toContain("| anvil | mine |");
  expect([readdirSync(dir).sort(), readdirSync(away), readdirSync(join(away, basename(dir)))]).toEqual([QUIET, [basename(dir)], []]);
});

test("a claim passes over a port something listens on, on either loopback address, and a claim that fails writes nothing", async () => {
  for (const host of ["127.0.0.1", "::1"]) {
    const { file } = fresh();
    const srv = createServer();
    const failed = await new Promise<string | undefined>((done) =>
      srv.once("listening", () => done(undefined)).once("error", (e: Error & { code?: string }) => done(e.code ?? e.message)).listen(0, host),
    );
    if (host === "::1" && (failed === "EAFNOSUPPORT" || failed === "EADDRNOTAVAIL")) continue; // no IPv6 loopback on this machine
    expect(failed).toBeUndefined();
    try {
      await expect(claim(mine((srv.address() as AddressInfo).port, 1))).rejects.toThrow("no free port");
      expect(existsSync(file)).toBe(false);
    } finally {
      srv.close();
    }
  }
});

test("claims racing inside one process land on ports of their own", async () => {
  const { file, base } = fresh();
  const ports = await Promise.all(Array.from({ length: 6 }, () => claim(mine(base))));
  expect(new Set(ports).size).toBe(6);
  expect(readFileSync(file, "utf8").split("\n").slice(3, -1)).toHaveLength(6);
});

test("claims from many processes at once all land, each on a port of its own", async () => {
  const { dir, file, base } = fresh();
  const runs = Array.from({ length: 8 }, (_, i) => child(RUNTIMES[i % RUNTIMES.length], dir, "claim", `run-${i}`, String(base), "60", "3"));
  const ports = (await Promise.all(runs.map(async (r) => [await r.exited, await new Response(r.stdout).text()] as const))).flatMap(
    ([exit, out]) => (expect(exit).toBe(0), JSON.parse(out) as number[]),
  );
  expect(new Set(ports).size).toBe(24);
  const listed = readFileSync(file, "utf8").split("\n").slice(3, -1).map((l) => Number(l.split("|")[1]));
  expect(listed.sort()).toEqual(ports.sort());
}, 60_000);

test("an older client's lock keeps a claim out until it is released: its file, its directory, a directory whose owner cannot be read", async () => {
  const holds: ((dir: string) => void)[] = [
    (dir) => writeFileSync(join(dir, "ports.md.lock"), "k1:another-host:1:00"),
    (dir) => (mkdirSync(join(dir, "ports.lock")), writeFileSync(join(dir, "ports.lock", "owner"), String(process.ppid))),
    (dir) => (mkdirSync(join(dir, "ports.lock", "owner"), { recursive: true }), utimesSync(join(dir, "ports.lock"), old, old)),
  ];
  for (const hold of holds) {
    const { dir, file, base } = fresh();
    hold(dir);
    let landed = false;
    const claimed = claim(mine(base)).then(() => (landed = true));
    await sleep(400);
    expect([landed, existsSync(file)]).toEqual([false, false]);
    rmSync(join(dir, "ports.md.lock"), { force: true });
    rmSync(join(dir, "ports.lock"), { recursive: true, force: true });
    await claimed;
    expect(readdirSync(dir).sort()).toEqual(QUIET);
  }
});

test("an abandoned lock is reclaimed: a stale file and this protocol's own leftover at once, a directory once its owner is dead or stays empty", async () => {
  const left: [string, (dir: string) => void][] = [
    ["stale file", (d) => (writeFileSync(join(d, "ports.md.lock"), ""), utimesSync(join(d, "ports.md.lock"), old, old))],
    ["own leftover", (d) => writeFileSync(join(d, "ports.md.lock"), `k1:${encodeURIComponent(hostname())}:${DEAD}:00`)],
    ["dead owner", (d) => (mkdirSync(join(d, "ports.lock")), writeFileSync(join(d, "ports.lock", "owner"), String(DEAD)))],
    // No pid yet may be a live holder between creating the directory and writing its owner: it gets the grace first.
    ["empty owner", (d) => (mkdirSync(join(d, "ports.lock")), writeFileSync(join(d, "ports.lock", "owner"), ""))],
  ];
  for (const [name, leave] of left) {
    const { dir, base } = fresh();
    leave(dir);
    const grace = name === "empty owner" ? 2000 : 0;
    const born = grace ? statSync(join(dir, "ports.lock")).mtimeMs : Date.now();
    await claim(mine(base));
    const after = Date.now() - born;
    expect([name, after >= grace, after < grace + 5000]).toEqual([name, true, true]);
    expect(readdirSync(dir).sort()).toEqual(QUIET);
  }
}, 60_000);

test.each(RUNTIMES)("a %s holder shuts a claim out by the kernel lock alone, and frees every lock the moment it is killed", async (runtime) => {
  for (const kernelOnly of [true, false]) {
    const { dir, base } = fresh();
    const ready = join(dir, "ready");
    const holder = child(runtime, dir, "hold", ready);
    let landed = false;
    let claimed: Promise<boolean>;
    try {
      while (!existsSync(ready)) {
        if (holder.exitCode !== null) throw new Error(`the ${runtime} holder exited before it held the lock`);
        await sleep(20);
      }
      rmSync(ready);
      expect(readdirSync(dir).sort()).toEqual(["ports.lock", "ports.md.lock", "ports.md.lock.db"]);
      if (kernelOnly) {
        rmSync(join(dir, "ports.md.lock"));
        rmSync(join(dir, "ports.lock"), { recursive: true });
      }
      claimed = claim(mine(base)).then(() => (landed = true));
      await sleep(400);
      expect(landed).toBe(false);
    } finally {
      holder.kill("SIGKILL");
      await holder.exited;
    }
    const t0 = Date.now();
    await claimed;
    expect(Date.now() - t0).toBeLessThan(5000);
    expect(readdirSync(dir).sort()).toEqual(QUIET);
  }
}, 60_000);

test("a holder renews its lock file from the moment it has it, which an older client would take for abandoned once old", async () => {
  const { dir, base } = fresh();
  const lock = join(dir, "ports.md.lock");
  mkdirSync(join(dir, "ports.lock"));
  writeFileSync(join(dir, "ports.lock", "owner"), String(process.ppid));
  const claimed = claim(mine(base)); // has the file, and waits for the directory an older client holds
  try {
    while (!existsSync(lock)) await sleep(20);
    utimesSync(lock, old, old);
    for (const t0 = Date.now(); Date.now() - statSync(lock).mtimeMs > 5000; await sleep(100))
      if (Date.now() - t0 > 12_000) throw new Error("the lock file was not renewed within 12 s");
  } finally {
    rmSync(join(dir, "ports.lock"), { recursive: true });
  }
  await claimed;
}, 30_000);

test.each(RUNTIMES)("a %s holder whose work never settles exits once nothing else is pending, rather than hold the locks for good", async (runtime) => {
  const { dir } = fresh();
  const holder = child(runtime, dir, "idle", join(dir, "ready"));
  try {
    expect(await Promise.race([holder.exited, sleep(5000).then(() => "alive")])).toBe(0);
  } finally {
    holder.kill("SIGKILL");
    await holder.exited;
  }
  expect(readdirSync(dir).sort()).toEqual(["ports.lock", "ports.md.lock", "ports.md.lock.db", "ready"]);
}, 30_000);

test("a lock an older client took after breaking the holder's is still there when the holder leaves", async () => {
  const { dir } = fresh();
  await withLock(() => {
    rmSync(join(dir, "ports.md.lock"));
    writeFileSync(join(dir, "ports.md.lock"), "");
    writeFileSync(join(dir, "ports.lock", "owner"), String(process.ppid));
  });
  expect(readdirSync(dir).sort()).toEqual(["ports.lock", "ports.md.lock", "ports.md.lock.db"]);
  expect(readFileSync(join(dir, "ports.lock", "owner"), "utf8")).toBe(String(process.ppid));
});

test("the registry is replaced whole, never rewritten in place, where the kernel finds it: an open reader keeps the old file, and the mode and a symlink survive", async () => {
  const { dir, base } = fresh();
  // The directory is spelled with a `..` after a symlinked one, which the kernel and a path function resolve apart.
  mkdirSync(join(dir, "real", "sub"), { recursive: true });
  symlinkSync("real/sub", join(dir, "pivot"));
  process.env.RUN_REGISTRY_DIR = `${dir}/pivot/..`;
  const file = join(dir, "real", "ports.md");
  const real = join(dir, "real", "data.md");
  writeFileSync(real, HEAD);
  chmodSync(real, 0o640);
  symlinkSync("data.md", file);
  const reader = openSync(file, "r");
  const umask = process.umask(0o077);
  try {
    await claim(mine(base));
    expect(fstatSync(reader).ino).not.toBe(statSync(real).ino);
    expect(readFileSync(reader, "utf8")).toBe(HEAD);
  } finally {
    process.umask(umask);
    closeSync(reader);
  }
  expect([lstatSync(file).isSymbolicLink(), statSync(real).mode & 0o7777]).toEqual([true, 0o640]);
  expect(readFileSync(real, "utf8")).toContain("| anvil | mine |");
  expect([readdirSync(dir).sort(), readdirSync(join(dir, "real")).sort()]).toEqual([["pivot", "real"], ["data.md", ...QUIET, "sub"]]);
  // A link to a file that does not exist yet stays a link, and what a first claim creates is private under any umask.
  const made = fresh();
  symlinkSync("later.md", made.file);
  process.umask(0o022);
  try {
    await claim(mine(made.base));
  } finally {
    process.umask(umask);
  }
  const modes = ["later.md", "ports.md.lock.db"].map((f) => statSync(join(made.dir, f)).mode & 0o7777);
  expect([lstatSync(made.file).isSymbolicLink(), modes]).toEqual([true, [0o600, 0o600]]);
  // The loop sits in a parent directory, so the filesystem refuses the path itself; a loop of the file's own links
  // would end at the hop limit instead.
  const lost = fresh();
  symlinkSync("loop", join(lost.dir, "loop"));
  symlinkSync("loop/data.md", lost.file);
  await expect(release("mine")).rejects.toThrow("ELOOP");
  mkdirSync(fresh().file);
  await expect(release("mine")).rejects.toThrow("EISDIR");
});
