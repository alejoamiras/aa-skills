import { afterAll, expect, test } from "bun:test";
import { once } from "node:events";
import {
  chmodSync, closeSync, existsSync, fstatSync, lstatSync, mkdirSync, mkdtempSync, openSync, readdirSync, readFileSync, rmSync, statSync,
  symlinkSync, utimesSync, writeFileSync,
} from "node:fs";
import { type AddressInfo, createServer } from "node:net";
import { hostname, tmpdir } from "node:os";
import { join } from "node:path";
import { claim, release, withLock } from "../skills/my-stack/templates/run/registry.ts";

const T = mkdtempSync(join(tmpdir(), "run-registry-"));
// Before anything can call the client: without it a call would reach the host's own registry.
process.env.RUN_REGISTRY_DIR = T;
afterAll(() => rmSync(T, { recursive: true, force: true }));
const CHILD = join(import.meta.dir, "fixtures", "run-registry-child.mjs");
const HEAD =
  "# Ports registry — who is RUNNING what, where (atomic-locked)\n| port | service | owner (run) | worktree | pid-hint | claimed |\n|---|---|---|---|---|---|\n";
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const reaped = Bun.spawn(["true"]);
await reaped.exited;
/** A pid that names no process. */
const DEAD = reaped.pid;
/** Node joins the multi-process tests only where it has node:sqlite and runs TypeScript as is. */
const NODE = (() => {
  try {
    return Bun.spawnSync(["node", "-e", "require('node:sqlite'); process.exit(process.features.typescript ? 0 : 1)"]).exitCode === 0;
  } catch {
    return false;
  }
})();
const RUNTIMES = NODE ? ["bun", "node"] : ["bun"];

let seq = 0;
/** A registry directory and a port window of its own for each test. */
function fresh() {
  const dir = join(T, `r${++seq}`);
  mkdirSync(dir);
  process.env.RUN_REGISTRY_DIR = dir;
  return { dir, file: join(dir, "ports.md"), base: 23_000 + seq * 100 };
}
const mine = (base: number, span = 20) => ({ runId: "mine", service: "anvil", ownerPid: process.pid, worktree: "/w/a", base, span });
/** A client in a process of its own. The environment is passed, never inherited: Bun gives a child the startup one. */
const child = (runtime: string, dir: string, ...args: string[]) =>
  Bun.spawn([runtime, CHILD, ...args], { env: { ...process.env, RUN_REGISTRY_DIR: dir }, stdout: "pipe", stderr: "inherit" });
const QUIET = ["ports.md", "ports.md.lock.db"];

test("a claim and a release keep every line they did not write, byte for byte, and take no port a line lists", async () => {
  const { file, base } = fresh();
  const theirs =
    `${HEAD}| ${base} | fork-anvil | other-run | /home/owner/projects/example | ${DEAD} | 2026-11-27T15:31:27.118Z |\n` +
    `|  ${base + 1} | relay|mine-2 | /home/owner/projects/sample | none | - |\nnot a row\n\n| ${base + 2}x | mine | third | - | - | - |\n`;
  writeFileSync(file, theirs);
  const port = await claim(mine(base));
  expect(port).toBeGreaterThan(base + 2);
  const text = readFileSync(file, "utf8");
  expect(text.slice(0, theirs.length)).toBe(theirs);
  expect(text.slice(theirs.length)).toMatch(new RegExp(`^\\| ${port} \\| anvil \\| mine \\| /w/a \\| ${process.pid} \\| \\S+Z \\|\\n$`));
  await expect(claim({ ...mine(base), runId: "a|b" })).rejects.toThrow("cannot be a table cell");
  await release("mine");
  expect(readFileSync(file, "utf8")).toBe(theirs);
});

test("a run's next claim drops its rows whose owner process is gone, and keeps a live owner's", async () => {
  const { file, base } = fresh();
  const live = `| ${base + 1} | relay | mine | /w/a | ${process.pid} | t |`;
  writeFileSync(file, `${HEAD}| ${base} | anvil | mine | /w/a | ${DEAD} | t |\n${live}\n`);
  const port = await claim(mine(base));
  expect(port).not.toBe(base + 1);
  expect(readFileSync(file, "utf8").split("\n").slice(3)).toEqual([live, expect.stringContaining(`| ${port} | anvil | mine |`), ""]);
});

test("a claim passes over a port something listens on, and a claim that fails writes nothing", async () => {
  const { file } = fresh();
  const srv = createServer().listen(0, "127.0.0.1");
  await once(srv, "listening");
  try {
    await expect(claim(mine((srv.address() as AddressInfo).port, 1))).rejects.toThrow("no free port");
    expect(existsSync(file)).toBe(false);
  } finally {
    srv.close();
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

test("an older client's lock, file or directory, keeps a claim out until it is released", async () => {
  const holds: ((dir: string) => void)[] = [
    (dir) => writeFileSync(join(dir, "ports.md.lock"), "k1:another-host:1:00"),
    (dir) => (mkdirSync(join(dir, "ports.lock")), writeFileSync(join(dir, "ports.lock", "owner"), String(process.ppid))),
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
  const old = new Date(Date.now() - 16_000);
  const left: [string, (dir: string) => void, number][] = [
    ["stale file", (d) => (writeFileSync(join(d, "ports.md.lock"), ""), utimesSync(join(d, "ports.md.lock"), old, old)), 0],
    ["own leftover", (d) => writeFileSync(join(d, "ports.md.lock"), `k1:${encodeURIComponent(hostname())}:${DEAD}:00`), 0],
    ["dead owner", (d) => (mkdirSync(join(d, "ports.lock")), writeFileSync(join(d, "ports.lock", "owner"), String(DEAD))), 0],
    // No pid yet may be a live holder between creating the directory and writing its owner: it gets the grace first.
    ["empty owner", (d) => (mkdirSync(join(d, "ports.lock")), writeFileSync(join(d, "ports.lock", "owner"), "")), 1500],
  ];
  for (const [name, leave, atLeast] of left) {
    const { dir, base } = fresh();
    leave(dir);
    const t0 = Date.now();
    await claim(mine(base));
    const took = Date.now() - t0;
    expect([name, took >= atLeast, took < atLeast + 5000]).toEqual([name, true, true]);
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
      while (!existsSync(ready)) await sleep(20);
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

test("the registry is replaced whole, never rewritten in place: an open reader keeps the old file, and the mode and a symlink survive", async () => {
  const { dir, file, base } = fresh();
  const real = join(dir, "real.md");
  writeFileSync(real, HEAD);
  chmodSync(real, 0o640);
  symlinkSync("real.md", file);
  const reader = openSync(file, "r");
  try {
    await claim(mine(base));
    expect(fstatSync(reader).ino).not.toBe(statSync(real).ino);
    expect(readFileSync(reader, "utf8")).toBe(HEAD);
  } finally {
    closeSync(reader);
  }
  expect([lstatSync(file).isSymbolicLink(), statSync(real).mode & 0o7777]).toEqual([true, 0o640]);
  expect(readFileSync(real, "utf8")).toContain("| anvil | mine |");
  expect(readdirSync(dir).sort()).toEqual([...QUIET, "real.md"]);
  const made = fresh();
  await claim(mine(made.base));
  expect(statSync(made.file).mode & 0o7777).toBe(0o600);
});
