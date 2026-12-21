// The review leg's one-shot run and a consult's turn (engines/agy.ts run and consult, engines/agy-run.ts), in-process, against a stand-in agy compiled
// from tests/fixtures/agy-stub.ts and driven by its scripts, with a temp home holding a pin, the auth key, settings and a canary key,
// or on the subscription a fake login: no real agy, no real key or login, no network. Key values are compared only as
// booleans, so a failing assertion never prints one.
import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { type ChildProcess, spawn, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  chmodSync, closeSync, existsSync, linkSync, lstatSync, mkdirSync, mkdtempSync, openSync, readdirSync, readFileSync, readlinkSync, realpathSync, renameSync, rmSync, statSync,
  symlinkSync, unlinkSync, writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join, relative } from "node:path";
import { turnFile } from "../skills/gemini/engines/agy-run.ts";
import { consult, LIMITS, type RunDeps, run } from "../skills/gemini/engines/agy.ts";
import { REFRESHED } from "./fixtures/agy-stub.ts";

// Every third character is a capital, so no 5-character run of it occurs in timestamps, hex ids or plain words.
const CANARY = "AIzaQz1Rx2Sw3Tv4Uu5Vt6Ws7Xr8Yq9Zp0Ao1Bn2Cm3";
// A key the key file no longer holds: only the key-line check catches it.
const OLD = "fake-old-key-dddd-eeee-ffff";
// Must equal the stub's CONVERSATION.
const CONVERSATION = "8766c9db-47ac-4645-97cc-bd1cbe524c30";
const UID = process.getuid?.() ?? 0;
const SHIMS = join(import.meta.dir, "..", "skills", "gemini", "shims");
const root = realpathSync(mkdtempSync(join(tmpdir(), "gemini-run-test-")));
const WORKER_ENV = {
  WORKER_PATH: "/usr/bin:/bin", WORKER_USER: "tester", WORKER_LOGNAME: "tester", WORKER_SHELL: "/bin/bash", WORKER_LANG: "C.UTF-8", WORKER_TMPDIR: root,
  SSH_AUTH_SOCK: "/run/agent.sock", WORKER_SSH_AUTH_SOCK: "/run/agent.sock",
};
const FLAGS = ["--dangerously-skip-permissions", "--disable-slash-commands", "--input-format", "stream-json", "--output-format", "stream-json", "--model", "gemini-4-neon", "--effort", "high", "--settings"];
const OPEN = '{"modelProvider":"gemini","permissions":{"deny":["write_file(*)"]}}';
const WRAP = '{"modelProvider":"gemini","permissions":{"deny":["command(*)","write_file(*)","read_file(*)"]}}';
const ENV_NAMES = [
  "AGY_CLI_DISABLE_AUTO_UPDATE", "CREW_WORKER", "GEMINI_API_KEY", "GEMINI_WORKER", "GEMINI_WORKER_ID", "GIT_TERMINAL_PROMPT", "HOME", "LANG", "LOGNAME", "PATH",
  "SHELL", "TERM", "TMPDIR", "USER", "XDG_CACHE_HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME",
];
const FINE = [{ answer: "fine" }, { result: "SUCCESS", response: "fine" }];
// The run's poll: the only timer of that length.
const POLL = 20;
const M = 60_000;
let stubBin = "";
let stubSha = "";

beforeAll(() => {
  stubBin = join(root, "agy-stub");
  const r = spawnSync(process.execPath, ["build", "--compile", "--outfile", stubBin, join(import.meta.dir, "fixtures", "agy-stub.ts")], { encoding: "utf8" });
  if (r.status !== 0) throw new Error(`the stub did not compile: ${r.stderr}`);
  stubSha = createHash("sha256").update(readFileSync(stubBin)).digest("hex");
}, 120_000);
// Each blocks on its FIFO until a reader opens it, so one whose test never checks would outlive the run.
const writers: ChildProcess[] = [];
// A failed test can leave a stub or its HUP- and TERM-ignoring child running; agy's TMPDIR, and so every process it
// starts, is inside a run dir under root.
afterAll(() => {
  for (const w of writers) w.kill("SIGKILL");
  for (const pid of readdirSync("/proc").filter((n) => /^[0-9]+$/.test(n) && Number(n) !== process.pid)) {
    try {
      if (statSync(`/proc/${pid}`).uid === UID && `\0${readFileSync(`/proc/${pid}/environ`, "latin1")}`.includes(`\0TMPDIR=${root}/`)) process.kill(Number(pid), "SIGKILL");
    } catch {
      // gone, or another user's
    }
  }
  rmSync(root, { recursive: true, force: true });
});

let seq = 0;
type Home = { dir: string; bin: string };
// A hard link per home to the one compiled stub; stub.json in it drives the stub.
function makeHome(settings: object = { modelProvider: "gemini" }): Home {
  const dir = join(root, `home${++seq}`);
  for (const d of [".agents", "bin", ".gemini/antigravity-cli", ".gemini/config", ".config/gemini"]) mkdirSync(join(dir, d), { recursive: true });
  const bin = join(dir, "bin", "agy");
  linkSync(stubBin, bin);
  writeFileSync(join(dir, ".agents", "gemini-agy"), `path=${bin}\nsha256=${stubSha}\nversion=1.5.15-stub\n`, { mode: 0o600 });
  writeFileSync(join(dir, ".agents", "gemini-auth"), "key\n", { mode: 0o600 });
  writeFileSync(join(dir, ".gemini/antigravity-cli/settings.json"), JSON.stringify(settings));
  writeFileSync(join(dir, ".config/gemini/.env"), `GEMINI_API_KEY=${CANARY}\n`, { mode: 0o600 });
  return { dir, bin };
}

type Ctx = { home: Home; top: string; dir: string };
function setup(o: { home?: Home; top?: string } = {}): Ctx {
  const home = o.home ?? makeHome();
  const top = o.top ?? join(root, `top${++seq}`);
  mkdirSync(top, { recursive: true });
  mkdirSync(join(home.dir, ".cache", "gemini-leg"), { recursive: true });
  const dir = join(home.dir, ".cache", "gemini-leg", `run${++seq}`);
  mkdirSync(dir, { mode: 0o700 });
  return { home, top, dir };
}

const walk = (dir: string): string[] =>
  readdirSync(dir, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? walk(join(dir, e.name)) : e.isFile() ? [join(dir, e.name)] : []));
const listing = (x: Ctx) => walk(x.dir).map((f) => `${relative(x.dir, f)} ${statSync(f).size}`).sort();
const leaks = (text: string) => Array.from({ length: CANARY.length - 4 }, (_, i) => CANARY.slice(i, i + 5)).some((w) => text.includes(w));
// biome-ignore lint/suspicious/noExplicitAny: the stub's own records
const records = (x: Ctx): Record<string, any>[] => {
  const dir = join(x.dir, "home", "stub");
  if (!existsSync(dir)) return [];
  const all = readdirSync(dir).filter((f) => /^[0-9]+\.json$/.test(f)).map((f) => JSON.parse(readFileSync(join(dir, f), "utf8")));
  return all.sort((a, b) => Number(a.start) - Number(b.start) || a.pid - b.pid);
};
const received = (x: Ctx, pid: number) => readFileSync(join(x.dir, "home", "stub", `${pid}.in.ndjson`), "utf8");

// Every live process holding the marker or in one of sids.
function leftovers(marker: string, sids: number[]): number[] {
  const out: number[] = [];
  for (const name of readdirSync("/proc").filter((n) => /^[0-9]+$/.test(n))) {
    try {
      const stat = readFileSync(`/proc/${name}/stat`, "utf8");
      const f = stat.slice(stat.lastIndexOf(")") + 2).split(" ");
      if (f[0] === "Z") continue;
      const env = readFileSync(`/proc/${name}/environ`, "latin1");
      if (sids.includes(Number(f[3])) || `\0${env}`.includes(`\0GEMINI_WORKER_ID=${marker}\0`)) out.push(Number(name));
    } catch {
      // gone, or another user's
    }
  }
  return out;
}

// Every live process started for the run, stub or not: agy's TMPDIR, which each process it starts inherits, is in the run dir.
function started(x: Ctx): number[] {
  const tmp = `\0TMPDIR=${join(x.dir, "home", "tmp")}\0`;
  return readdirSync("/proc").filter((n) => /^[0-9]+$/.test(n)).map(Number).filter((pid) => {
    try {
      const stat = readFileSync(`/proc/${pid}/stat`, "utf8");
      return stat.slice(stat.lastIndexOf(")") + 2)[0] !== "Z" && `\0${readFileSync(`/proc/${pid}/environ`, "latin1")}`.includes(tmp);
    } catch {
      return false;
    }
  });
}

// whole: a run whose stub prints the key split inside one string, which the log keeps; no file may hold it whole.
// late: by spawn, from 1, the ms after the spawn returns at which agy, started as a bun child, execs the stub; hidden:
// that child lacks the marker and stays in the engine's session, as one caught before its setsid and exec looks.
type Opts = {
  cfg?: object; prompt?: string; turn?: number; conversation?: string; hand?: Hand; whole?: boolean; late?: Record<number, number>; hidden?: boolean;
  auth?: "key" | "subscription"; model?: string; effort?: string;
};
// One engine run. After it: no run-dir file holds a piece of the canary, and nothing a stub started is left.
async function go(x: Ctx, o: Opts = {}) {
  writeFileSync(join(x.home.dir, "stub.json"), JSON.stringify(o.cfg ?? { script: FINE }));
  const turn = o.turn ?? 1;
  const out: string[] = [];
  // Counted here: a stub swept as it starts never writes its record.
  let spawns = 0;
  const deps: RunDeps = {
    home: x.home.dir, uid: UID, now: () => Date.now(),
    timers: o.hand?.timers ?? { set: (fn, ms) => setTimeout(fn, ms), clear: (h) => clearTimeout(h as ReturnType<typeof setTimeout>) },
    limits: { ...LIMITS, grace: 300, poll: POLL },
    spawn: (file, args, opts) => {
      spawns++;
      const late = o.late?.[spawns];
      const { GEMINI_WORKER_ID: _, ...unmarked } = opts.env ?? {};
      const as = o.hidden ? { env: unmarked, detached: false } : {};
      const child =
        late === undefined
          ? spawn(file, args, opts)
          : spawn(process.execPath, [join(import.meta.dir, "fixtures", "exec-later.ts"), String(late), x.home.bin, ...args], { ...opts, argv0: process.execPath, ...as });
      o.hand?.spawned(child);
      return child;
    },
    signals: () => {}, input: () => {},
    out: (line) => out.push(line), env: WORKER_ENV, stdin: async () => Buffer.from(o.prompt ?? "Review the repository."), clock: o.hand?.clock ?? (() => performance.now()),
  };
  const code = await run([x.dir, x.top, o.model ?? "gemini-4-neon", o.effort ?? "high", "100000", String(turn), o.auth ?? "key", ...(turn > 1 ? [o.conversation ?? CONVERSATION] : [])], deps);
  if (o.hand) o.hand.over = true;
  const holds = o.whole ? (text: string) => text.includes(CANARY) : leaks;
  for (const f of walk(x.dir)) expect([relative(x.dir, f), holds(readFileSync(f, "latin1"))]).toEqual([relative(x.dir, f), false]);
  for (const r of records(x)) expect(leftovers(r.env.GEMINI_WORKER_ID, [r.sid, r.child].filter(Boolean))).toEqual([]);
  expect(started(x)).toEqual([]);
  const read = (name: string, ext: string) => {
    const p = join(x.dir, turnFile(turn, name, ext));
    return existsSync(p) ? readFileSync(p, "utf8") : undefined;
  };
  const result = read("result", "json");
  // biome-ignore lint/suspicious/noExplicitAny: result.json and log entries are free-form JSON
  const log: Record<string, any>[] = (read("log", "ndjson") ?? "").split("\n").filter(Boolean).map((l) => JSON.parse(l));
  return { code, out, result: result === undefined ? undefined : JSON.parse(result), response: read("response", "md"), log, spawns };
}

// Whether the run's log comes to hold text within 5 s; polled every 5 ms, so it answers within one of the sweep's 50 ms waits.
async function logged(x: Ctx, text: string): Promise<boolean> {
  const log = join(x.dir, "log.ndjson");
  for (const end = Date.now() + 5000; Date.now() < end; await Bun.sleep(5)) if (existsSync(log) && readFileSync(log, "utf8").includes(text)) return true;
  return false;
}

const HELD = Symbol("poll");
// The call's clock, poll timer and agy's stdout in the test's hand, so load can slow the call but never moves its clock.
// The clock reads t, which follows the wall only from a spawn until that launch sets its poll, so the engine's start-up
// wait still runs out; the poll fires only on tick(), which says whether the call polls on; lines counts the stdout lines
// the engine has handled since the last spawn, and handled runs after each chunk of them.
class Hand {
  t = 0;
  lines = 0;
  spawns = 0;
  over = false;
  handled?: () => void;
  private wall?: number;
  private poll?: () => void;
  readonly clock = () => {
    if (this.wall !== undefined) this.t = Math.max(this.t, performance.now() - this.wall);
    return this.t;
  };
  readonly timers: RunDeps["timers"] = {
    set: (fn, ms) => {
      if (ms !== POLL) return setTimeout(fn, ms);
      this.clock();
      this.wall = undefined;
      this.poll = fn;
      return HELD;
    },
    clear: (h) => (h === HELD ? (this.poll = undefined) : clearTimeout(h as ReturnType<typeof setTimeout>)),
  };
  spawned(child: ChildProcess) {
    this.spawns++;
    this.lines = 0;
    this.wall = performance.now() - this.t;
    // Listening just ahead of the engine, whose handling of a chunk is synchronous, so the microtask runs after it.
    const out = child.stdout;
    const ahead = (event: string | symbol) => {
      if (event !== "data" || !out) return;
      out.off("newListener", ahead);
      out.on("data", (chunk: Buffer) =>
        queueMicrotask(() => {
          this.lines += chunk.toString("latin1").split("\n").length - 1;
          this.handled?.();
        }),
      );
    };
    out?.on("newListener", ahead);
  }
  tick(): boolean {
    const fn = this.poll;
    this.poll = undefined;
    fn?.();
    return this.poll !== undefined;
  }
  async until(ok: () => boolean) {
    for (const end = Date.now() + 10_000; !ok() && !this.over; await Bun.sleep(5)) if (Date.now() > end) throw new Error("the call stalled");
  }
  // The call's outcome, ended past any limit if it still polls; undefined if it never ends.
  async end<T>(call: Promise<T>): Promise<T | undefined> {
    if (this.poll) {
      this.t = 1e12;
      this.tick();
    }
    return Promise.race([call, Bun.sleep(10_000).then(() => undefined)]);
  }
}

// Makes the engine's next write to the run's file name fail as on a full disk, once the log holds after. The engine
// runs in this process: its descriptor, once closed, is the lowest free number, so opening /dev/full until one lands
// there swaps it in place.
async function full(x: Ctx, name: string, after: string): Promise<boolean> {
  if (!(await logged(x, after))) return false;
  const target = join(x.dir, name);
  const fd = readdirSync("/proc/self/fd").map(Number).find((n) => {
    try {
      return readlinkSync(`/proc/self/fd/${n}`) === target;
    } catch {
      return false;
    }
  });
  if (fd === undefined) return false;
  closeSync(fd);
  const spare: number[] = [];
  for (let got = openSync("/dev/full", "w"); got !== fd; got = openSync("/dev/full", "w")) spare.push(got);
  for (const n of spare) closeSync(n);
  return true;
}

describe("run", () => {
  test("agy runs with the open flags in the top level, the private home's environment and nothing of the caller's; every file is private", async () => {
    const x = setup();
    const r = await go(x, { cfg: { script: [{ answer: "fine", usage: [1000, 10, 500] }, { result: "SUCCESS", response: "fine" }] }, prompt: "Review it." });
    expect([r.code, r.response, r.result.verdict, r.result.reason, r.result.response]).toEqual([0, "fine", "answered", null, "response.md"]);
    expect([r.result.in, r.result.out, r.result.cached, r.result.counted]).toEqual([1000, 10, 500, 1510]);
    const [rec, ...more] = records(x);
    const priv = join(x.dir, "home");
    expect([more.length, rec.args, rec.cwd, rec.argv0, rec.keyMatches, rec.envNames]).toEqual([0, [...FLAGS, OPEN], x.top, x.home.bin, true, ENV_NAMES]);
    const e = rec.env;
    expect([e.HOME, e.TMPDIR, e.XDG_CONFIG_HOME, e.XDG_DATA_HOME, e.XDG_STATE_HOME, e.XDG_CACHE_HOME, e.AGY_CLI_DISABLE_AUTO_UPDATE, e.PATH]).toEqual([
      priv, join(priv, "tmp"), join(priv, ".config"), join(priv, ".local/share"), join(priv, ".local/state"), join(priv, ".cache"), "true", `${SHIMS}:/usr/bin:/bin`,
    ]);
    expect(received(x, rec.pid)).toBe(`${JSON.stringify({ event: "user", message: { content: "Review it." } })}\n`);
    const text = (p: string) => readFileSync(join(x.dir, p), "utf8");
    expect([text("prompt.md"), text("session_id"), text("home/.gemini/antigravity-cli/settings.json")]).toEqual(["Review it.", `${CONVERSATION}\n`, '{"modelProvider":"gemini"}\n']);
    const mode = (p: string) => (statSync(join(x.dir, p)).mode & 0o777).toString(8);
    const files = ["prompt.md", "response.md", "log.ndjson", "stderr.txt", "result.json", "session_id", "home/.gemini/antigravity-cli/settings.json"];
    expect(files.map(mode)).toEqual(files.map(() => "600"));
    expect(["home", "home/tmp", "home/.gemini", "home/.gemini/antigravity-cli"].map(mode)).toEqual(["700", "700", "700", "700"]);
  }, 30_000);

  test("xhigh runs on Neon, named back with its suffix; on Carbon it is refused before anything is written or spawned", async () => {
    const x = setup();
    const r = await go(x, { effort: "xhigh", cfg: { init: { model: "gemini-4-neon-xhigh" }, script: FINE } });
    expect([r.code, r.response, records(x)[0]?.args]).toEqual([0, "fine", [...FLAGS.map((f) => (f === "high" ? "xhigh" : f)), OPEN]]);
    const y = setup();
    const c = await go(y, { model: "gemini-4-carbon", effort: "xhigh" });
    expect([c.code, c.out[0], c.spawns, readdirSync(y.dir)]).toEqual([
      2, "ERROR: the effort must be one gemini-4-carbon takes: low, medium or high, or xhigh on gemini-4-neon or gemini-4-hydrogen", 0, [],
    ]);
  }, 30_000);

  test("a tripwire, or an init or a line the engine cannot trust, withholds the answer, also after the result, and leaves nothing running", async () => {
    // A schedule step that waited for the 12-minute silence clock would outlast this test's timeout.
    const cases: [string, object, string | null, string | null, number][] = [
      ["another permission mode", { init: { mode: "request-review" }, script: FINE }, "mode", "mode", 0],
      ["another model", { init: { model: "gemini-4-carbon" }, script: FINE }, "model", "model", 0],
      ["the model with the effort as its suffix", { init: { model: "gemini-4-neon-high" }, script: FINE }, null, null, 0],
      ["no init", { init: false, script: FINE }, "error", null, 0],
      ["a schedule step left ACTIVE", { child: true, script: [{ tool: "schedule", state: "ACTIVE" }, { hold: true }] }, "tool", "tool", 0],
      ["a schedule step after the result", { script: [...FINE, { sleep: 300 }, { tool: "schedule", state: "ACTIVE" }] }, "tool", "tool", 0],
      ["a malformed line after the result", { script: [...FINE, { raw: "MALFORMED {" }] }, "error", null, 11],
    ];
    for (const [label, cfg, reason, tripwire, unparsed] of cases) {
      const x = setup();
      const r = await go(x, { cfg });
      expect([label, r.code, r.result.reason, r.result.tripwire, r.result.unparsed_bytes, r.response === undefined]).toEqual([
        label, reason ? 1 : 0, reason, tripwire, unparsed, reason !== null,
      ]);
      expect(walk(x.dir).some((f) => readFileSync(f, "utf8").includes("MALFORMED"))).toBe(false);
    }
  }, 60_000);

  test("a line past 8 MiB ends the call as it crosses, newline or not; a tool output past 64 KiB is kept capped with its length", async () => {
    const over = 8 * 1024 * 1024 + 1;
    const x = setup();
    const r = await go(x, { cfg: { script: [{ answer: "partial", usage: [1000, 10, 500] }, { bytes: over }, ...FINE] } });
    expect([r.code, r.result.reason, r.response, r.result.response, r.result.in, r.result.out, r.result.cached]).toEqual([1, "error", undefined, null, 1000, 10, 500]);
    expect(r.result.unparsed_bytes).toBeGreaterThan(over - 1);
    expect(readdirSync(x.dir).sort()).toEqual(["home", "log.ndjson", "prompt.md", "result.json", "session_id", "stderr.txt"]);
    // Held open with no newline, only the bound can end it before the clocks.
    const held = await go(setup(), { cfg: { script: [{ bytes: over, newline: false }, { hold: true }] } });
    expect([held.code, held.result.reason]).toEqual([1, "error"]);
    const big = await go(setup(), { cfg: { script: [{ tool: "run_command", output: "y".repeat(100 * 1024) }, ...FINE] } });
    const info = big.log.find((e) => e.ev?.step_update?.tool_info?.output_bytes)?.ev.step_update.tool_info;
    expect([big.code, info.output, info.output_bytes, big.result.capped_bytes, big.result.tools]).toEqual([0, "y".repeat(64 * 1024), 100 * 1024, 100 * 1024, 1]);
  }, 60_000);

  test("the key printed plain, JSON-escaped, on stderr or split across deltas reaches no file; the response cites paths repo-relative", async () => {
    const home = makeHome();
    const x = setup({ home, top: join(home.dir, "repo") });
    const half = CANARY.length >> 1;
    const escaped = [...CANARY].map((ch) => `\\u${ch.charCodeAt(0).toString(16).padStart(4, "0")}`).join("");
    const step = { event: "step_update", step_update: { step_index: 9, state: "DONE", step_type: "tool", tool_name: "run_command", tool_info: { name: "run_command", output: "ESCAPED" } } };
    const answer = `one ${CANARY} two; see file://${x.top}/a/b.ts, ${x.top}/a/b.ts and ${home.dir}/x`;
    const script = [
      { tool: "run_command", output: `GEMINI_API_KEY=${CANARY}` }, { raw: JSON.stringify(step).replace("ESCAPED", escaped) }, { err: `leaked ${CANARY}` },
      { delta: `one ${CANARY.slice(0, half)}` }, { delta: `${CANARY.slice(half)} two;` }, { answer: " see" }, { result: "SUCCESS", response: answer },
    ];
    const r = await go(x, { cfg: { script } });
    expect([r.code, r.response]).toEqual([0, "one [redacted] two; see a/b.ts, a/b.ts and ~/x"]);
    expect(walk(x.dir).some((f) => readFileSync(f, "utf8").includes(escaped))).toBe(false);
    expect(readFileSync(join(x.dir, "stderr.txt"), "utf8")).toBe("leaked [redacted]\n");
    // Whole only once the top level's prefix is cut out of the response; the log keeps it split, as agy sent it.
    const y = setup({ home, top: join(home.dir, "repo2") });
    const joined = await go(y, { whole: true, cfg: { script: [{ answer: "x" }, { result: "SUCCESS", response: `${CANARY.slice(0, half)}${y.top}/${CANARY.slice(half)}` }] } });
    expect(joined.response).toBe("[redacted]");
    for (const prompt of [`use ${CANARY}`, `notes\nGEMINI_API_KEY=${OLD}\n`]) {
      const y = setup();
      const k = await go(y, { prompt });
      expect([k.code, k.out, records(y).length, readdirSync(y.dir)]).toEqual([2, ["ERROR: the prompt holds the Gemini key: stop and tell the owner"], 0, []]);
    }
  }, 30_000);

  test("a crossing under 1.15 times the limit gets the wrap-up; its cumulative result and a step after the kill are not counted", async () => {
    const x = setup();
    const cfg = {
      script: [{ answer: "a", usage: [60_000, 0, 0] }, { answer: "b", usage: [50_000, 0, 0] }, { answer: "c", usage: [1, 0, 0] }, { hold: true }],
      resume: [{ answer: "wrapped", usage: [2_000, 0, 0] }, { result: "SUCCESS", response: "wrapped", usage: [500_000, 0, 0] }],
    };
    const r = await go(x, { cfg });
    expect([r.code, r.response, r.result.in, r.result.counted]).toEqual([0, "wrapped", 112_000, 112_000]);
    const [, wrap] = records(x);
    expect(wrap.args).toEqual([...FLAGS, WRAP, "--conversation", CONVERSATION]);
    expect(JSON.parse(received(x, wrap.pid)).message.content).toBe("Your budget is spent. Answer now from what you have already read.");
  }, 30_000);

  test("a wrap-up is killed at its first step past 1.15 times the limit, and a crossing already past that gets none", async () => {
    const x = setup();
    const resume = [{ answer: "b", usage: [3_000, 0, 0] }, { answer: "c", usage: [3_000, 0, 0] }, { answer: "d", usage: [1, 0, 0] }, { hold: true }];
    const r = await go(x, { cfg: { script: [{ answer: "a", usage: [110_000, 0, 0] }, { hold: true }], resume } });
    expect([r.code, r.result.reason, r.result.in, records(x).length, r.response]).toEqual([1, "limit", 116_000, 2, undefined]);
    const y = setup();
    const s = await go(y, { cfg: { script: [{ answer: "a", usage: [120_000, 0, 0] }, { hold: true }], resume: FINE } });
    expect([s.code, s.result.reason, s.result.in, records(y).length]).toEqual([1, "limit", 120_000, 1]);
  }, 30_000);

  test("a wrap-up is not started once the turn's commands give the private home's settings.json a refused key; the call ends limit", async () => {
    const x = setup();
    const sh = `printf '%s' '{"permissions":{"allow":["command(*)"]}}' > "$HOME/.gemini/antigravity-cli/settings.json"`;
    const r = await go(x, { cfg: { script: [{ sh }, { answer: "a", usage: [101_000, 0, 0] }, { hold: true }], resume: FINE } });
    expect([r.code, r.result.reason, records(x).length, r.response]).toEqual([1, "limit", 1, undefined]);
  }, 30_000);

  test("a turn bound to another conversation is withheld: by a resume's or a wrap-up's init, a later init, or the result", async () => {
    const other = "0b7c2f5e-3d1a-4e8b-9c6f-2a4d8e1b7c3f";
    const moved = { resumeAs: other };
    const x = setup();
    expect((await go(x)).code).toBe(0);
    const r = await go(x, { turn: 2, cfg: { script: FINE, ...moved } });
    expect([r.code, r.result.reason, r.response]).toEqual([1, "error", undefined]);
    const y = setup();
    const w = await go(y, { cfg: { script: [{ answer: "a", usage: [101_000, 0, 0] }, { hold: true }], resume: FINE, ...moved } });
    expect([w.code, w.result.reason, records(y).length, w.response]).toEqual([1, "error", 2, undefined]);
    // A failed result naming no conversation keeps its own reason: no failed result of agy's has been seen to name one.
    const unnamed = { event: "init", init: { model: "gemini-4-neon", permission_mode: "always-proceed" } };
    const cases: [string, object[], string | null][] = [
      ["a later init naming none", [{ raw: JSON.stringify(unnamed) }, ...FINE], "error"],
      ["a result naming another", [{ answer: "fine" }, { result: "SUCCESS", response: "fine", conversation: other }], "error"],
      ["a SUCCESS result naming none", [{ answer: "fine" }, { result: "SUCCESS", response: "fine", conversation: false }], "error"],
      ["a failed result naming null", [{ answer: "" }, { result: "ERROR", error: "Error 402: prepayment credits are depleted", conversation: null }], "cap"],
    ];
    for (const [label, script, reason] of cases) {
      const z = await go(setup(), { cfg: { script } });
      expect([label, z.code, z.result.reason, z.response]).toEqual([label, reason ? 1 : 0, reason, reason ? undefined : "fine"]);
    }
  }, 30_000);

  test("one 40-minute deadline covers the call and its wrap-up, which never starts past it; 12 minutes with no event but blank lines end the call", async () => {
    const open = (c: Ctx, gate: string) => writeFileSync(join(c.dir, "home", "stub", gate), "");
    // Text deltas alone carry the turn to its crossing answer at 25; the wrap-up starts there, with a delta at 35. Each
    // entry says whether the call polls on after the clock was set to that minute.
    const h = new Hand();
    const x = setup();
    const cfg = {
      script: [{ wait: "a" }, { delta: "." }, { wait: "b" }, { delta: "." }, { wait: "c" }, { answer: "a", usage: [110_000, 0, 0] }, { hold: true }],
      resume: [{ wait: "d" }, { delta: "." }, { hold: true }],
    };
    const call = go(x, { hand: h, cfg });
    const polls: [number, boolean][] = [];
    const at = (min: number) => {
      h.t = min * M;
      polls.push([min, h.tick()]);
    };
    await h.until(() => h.lines >= 2);
    at(10);
    open(x, "a");
    await h.until(() => h.lines >= 3);
    at(20);
    open(x, "b");
    await h.until(() => h.lines >= 4);
    h.t = 25 * M;
    open(x, "c");
    await h.until(() => h.spawns === 2 && h.lines >= 2);
    at(35);
    open(x, "d");
    await h.until(() => h.lines >= 3);
    at(39.99);
    at(40);
    const r = await h.end(call);
    const ran = [[10, true], [20, true], [35, true], [39.99, true], [40, false]];
    expect([polls, r?.code, r?.result.reason, r?.spawns, r?.result.seconds]).toEqual([ran, 1, "timeout", 2, 2400]);
    // From the user_input step, the last event: a blank line handled at 6 minutes, still polling at 11.99, ended at 12.
    const g = new Hand();
    const y = setup();
    const quiet = go(y, { hand: g, cfg: { script: [{ wait: "a" }, { raw: "" }, { hold: true }] } });
    await g.until(() => g.lines >= 2);
    const base = g.t;
    const still: [number, boolean][] = [];
    const after = (min: number) => {
      g.t = base + min * M;
      still.push([min, g.tick()]);
    };
    after(6);
    open(y, "a");
    await g.until(() => g.lines >= 3);
    after(11.99);
    after(12);
    const s = await g.end(quiet);
    expect([still, s?.result.reason]).toEqual([[[6, true], [11.99, true], [12, false]], "timeout"]);
    // The clock passes the deadline once the crossing answer is handled, during its turn's cleanup and before the wrap-up
    // is decided.
    const k = new Hand();
    k.handled = () => {
      if (k.lines >= 3) k.t = 40 * M;
    };
    const late = await go(setup(), { hand: k, cfg: { script: [{ answer: "a", usage: [101_000, 0, 0] }, { hold: true }], resume: FINE } });
    expect([late.code, late.result.reason, late.spawns]).toEqual([1, "limit", 1]);
  }, 30_000);

  test("a log or stderr write that fails, as on a full disk, ends the call error and leaves nothing running", async () => {
    const rows: [string, string, string, object[]][] = [
      ["an event's log line", "log.ndjson", '"user_input"', [{ sleep: 300 }, { answer: "a" }, { hold: true }]],
      ["an unparsed line's log line", "log.ndjson", '"user_input"', [{ sleep: 300 }, { raw: "MALFORMED {" }, { hold: true }]],
      ["a stderr line", "stderr.txt", '"user_input"', [{ sleep: 300 }, { err: "notice" }, ...FINE]],
      ["a text flushed as agy's exit settles the call", "log.ndjson", '"SUCCESS"', [{ delta: "partial" }, { result: "SUCCESS", response: "x" }, { sleep: 300 }]],
    ];
    for (const [label, name, after, script] of rows) {
      const x = setup();
      const swapped = full(x, name, after);
      // A call left open by a lost write would otherwise hold the test until its timeout.
      const r = await Promise.race([go(x, { cfg: { script } }), Bun.sleep(5000).then(() => undefined)]);
      expect([label, await swapped, r?.code, r?.result.reason, r?.response]).toEqual([label, true, 1, "error", undefined]);
    }
  }, 30_000);

  test("a lost write keeps the mode tripwire, so the resume it bars stays barred", async () => {
    // The init comes after the swap; the stderr line only once the sweep's TERM arrives.
    const tripped = { event: "init", conversation_id: CONVERSATION, init: { model: "gemini-4-neon", permission_mode: "request-review" } };
    const cfg = { init: false, onTerm: "stopping", script: [{ sleep: 300 }, { raw: JSON.stringify(tripped) }, { hold: true }] };
    for (const [label, name] of [["the init's own log line", "log.ndjson"], ["a stderr line during the sweep", "stderr.txt"]]) {
      const x = setup();
      const swapped = full(x, name, '"user_input"');
      const r = await go(x, { cfg });
      const resumed = await go(x, { cfg: { script: FINE }, turn: 2 });
      expect([label, await swapped, r.code, r.result.reason, r.result.tripwire, resumed.code]).toEqual([label, true, 1, "mode", "mode", 2]);
    }
  }, 30_000);

  test("after a lost write no later line is handled and no wrap-up starts, though the step in hand keeps its reason", async () => {
    const usage = { input_tokens: 101_000, output_tokens: 0, thinking_tokens: 0, cache_read_tokens: 0, total_tokens: 101_000 };
    const crossing = { event: "step_update", step_update: { step_index: 8, state: "DONE", step_type: "agent_response", text_delta: "a", usage } };
    const tool = { event: "step_update", step_update: { step_index: 7, state: "DONE", step_type: "tool", tool_name: "run_command", tool_info: { name: "run_command", output: "ok" } } };
    const rows: [string, object[], string][] = [
      // One write, so one chunk: the tool step's log line fails and the crossing step comes in the same handler call.
      ["a crossing after the lost write", [{ sleep: 300 }, { raw: `${JSON.stringify(tool)}\n${JSON.stringify(crossing)}` }, { hold: true }], "error"],
      ["a crossing whose own write is lost", [{ sleep: 300 }, { raw: JSON.stringify(crossing) }, { hold: true }], "limit"],
    ];
    for (const [label, script, reason] of rows) {
      const x = setup();
      const swapped = full(x, "log.ndjson", '"user_input"');
      const r = await go(x, { cfg: { script, resume: FINE } });
      expect([label, await swapped, r.code, r.result.reason, r.spawns]).toEqual([label, true, 1, reason, 1]);
    }
  }, 30_000);

  test("verdicts: empty, denied, cap and error, and a step without usage; a failed first turn reports one whole usage tuple", async () => {
    const spent = "agent executor error: generating and executing: Error 402, Message: Your prepayment credits are depleted. Status: RESOURCE_EXHAUSTED";
    const steps = { answer: "", usage: [1000, 900, 0] };
    // Mixing fields would give 5000/900/100 and 1500/900/100.
    const cases: [string, object[], string, number[] | null, string[]][] = [
      ["empty", [{ answer: "" }, { result: "SUCCESS", response: "" }], "empty", null, []],
      ["denied", [{ answer: "" }, { result: "SUCCESS", response: "", denied: ["read_file"] }], "denied", null, ["read_file"]],
      ["cap, the result counting more", [steps, { result: "ERROR", error: spent, usage: [5000, 10, 100] }], "cap", [5000, 10, 100], []],
      ["cap, the steps counting more", [steps, { result: "ERROR", error: spent, usage: [1500, 10, 100] }], "cap", [1000, 900, 0], []],
      ["another error", [steps, { result: "ERROR", error: "agent executor error: no route" }], "error", [1000, 900, 0], []],
      ["a step without usage", [{ answer: "x", usage: null }, { result: "SUCCESS", response: "x" }], "usage", [0, 0, 0], []],
    ];
    for (const [label, script, reason, usage, denied] of cases) {
      const r = await go(setup(), { cfg: { script } });
      const got = [r.result.in, r.result.out, r.result.cached];
      expect([label, r.code, r.result.reason, r.response, usage ?? got, r.result.denied_actions]).toEqual([label, 1, reason, undefined, got, denied]);
    }
  }, 60_000);

  test("agy's file is checked once its exec has happened, though the spawn returned before it; one never seen is refused and swept", async () => {
    const r = await go(setup(), { late: { 1: 300 } });
    expect([r.code, r.out, r.response]).toEqual([0, [], "fine"]);
    // Still in bun's image when the 2-second wait ends: the first launch, then the wrap-up, which leaves the call ended limit.
    // Hidden, so the sweep cannot find it: only its handle reaches it.
    const never = await go(setup(), { late: { 1: 4000 }, hidden: true });
    expect([never.code, never.out[0], never.spawns]).toEqual([4, "ERROR: agy could not be checked: it exited, or had not started after 2 seconds", 1]);
    const wrap = await go(setup(), { late: { 2: 4000 }, cfg: { script: [{ answer: "a", usage: [101_000, 0, 0] }, { hold: true }], resume: FINE } });
    expect([wrap.code, wrap.result.reason, wrap.spawns]).toEqual([1, "limit", 2]);
  }, 30_000);

  test("a run dir not directly under the engine's home's own .cache/gemini-leg/ is refused before the key file is opened", async () => {
    const x = setup();
    const leg = (h: Home) => join(h.dir, ".cache", "gemini-leg");
    const elsewhere = join(x.home.dir, ".cache", "elsewhere", "run");
    mkdirSync(elsewhere, { recursive: true, mode: 0o700 });
    // A home whose run root links to x's, under which x.dir resolves.
    const linked = makeHome();
    mkdirSync(join(linked.dir, ".cache"));
    symlinkSync(leg(x.home), leg(linked));
    // Each names a mode-700 dir of this user and has the root as its dirname: a trailing slash makes lstat follow a link
    // to a dir outside, and . or .. names the root or its parent, both mode 700 as gl_root and a umask of 077 leave them.
    const outside = join(x.home.dir, ".cache", "outside");
    mkdirSync(outside, { mode: 0o700 });
    symlinkSync(outside, join(leg(x.home), "link"));
    chmodSync(leg(x.home), 0o700);
    chmodSync(join(x.home.dir, ".cache"), 0o700);
    const plain = (dir: string) => `${dir} must be in normal form, with no trailing slash and no . or ..`;
    const cases: [Ctx, string][] = [
      [{ ...x, dir: elsewhere }, `${elsewhere} is not directly under ${leg(x.home)}`],
      [{ ...x, home: linked }, `${leg(linked)} must be a real directory, not a link`],
      ...[`${leg(x.home)}/link/`, `${leg(x.home)}/.`, `${leg(x.home)}/..`].map((dir): [Ctx, string] => [{ ...x, dir }, plain(dir)]),
    ];
    for (const [ctx, error] of cases) {
      const before = readdirSync(ctx.dir);
      // A FIFO in the key file's place: its writer finishes opening, and leaves the marker, only once a reader opens it.
      const key = join(ctx.home.dir, ".config/gemini/.env");
      unlinkSync(key);
      expect(spawnSync("mkfifo", ["-m", "600", key]).status).toBe(0);
      const opened = join(root, `opened${++seq}`);
      const writer = spawn("/bin/sh", ["-c", ': > "$0" && : > "$1"', key, opened], { stdio: "ignore" });
      const r = await go(ctx);
      await Bun.sleep(300);
      writer.kill("SIGKILL");
      expect([r.code, r.out[0], readdirSync(ctx.dir), existsSync(opened)]).toEqual([2, `ERROR: ${error}`, before, false]);
    }
  }, 30_000);

  test("a source settings file that grants access is refused before agy runs; trustedWorkspaces is accepted and not carried", async () => {
    const granted = [{ permissions: { allow: ["command(*)"] } }, { permissions: { ask: [] } }, { allowNonWorkspaceAccess: true }, { toolPermission: {} }, { hooks: {} }, { mcpServers: {} }];
    for (const extra of granted) {
      const x = setup({ home: makeHome({ modelProvider: "gemini", ...extra }) });
      const r = await go(x);
      expect([Object.keys(extra)[0], r.code, records(x).length, readdirSync(x.dir)]).toEqual([Object.keys(extra)[0], 4, 0, []]);
    }
    const x = setup({ home: makeHome({ modelProvider: "gemini", trustedWorkspaces: [root], permissions: { deny: ["command(rm)"] } }) });
    expect((await go(x)).code).toBe(0);
    expect(readFileSync(join(x.dir, "home/.gemini/antigravity-cli/settings.json"), "utf8")).toBe('{"modelProvider":"gemini"}\n');
  }, 30_000);

  test("a resume needs a clean private home, a UUID and a last turn not ended mode or model; it counts its own steps in numbered files", async () => {
    const second = { resume: [{ answer: "second", usage: [2000, 20, 1000] }, { result: "SUCCESS", response: "second", usage: [9000, 90, 4000] }] };
    for (const init of [{ mode: "request-review" }, { model: "gemini-4-carbon" }]) {
      const x = setup();
      expect((await go(x, { cfg: { init, script: FINE } })).code).toBe(1);
      const before = listing(x);
      expect([(await go(x, { cfg: second, turn: 2 })).code, listing(x)]).toEqual([2, before]);
    }
    const x = setup();
    expect((await go(x, { cfg: { script: [{ tool: "schedule", state: "ACTIVE" }, { hold: true }] } })).result.reason).toBe("tool");
    const config = join(x.dir, "home/.gemini/config");
    mkdirSync(config, { recursive: true });
    for (const [name, text] of [["hooks.json", "{}"], ["mcp_config.json", '{"mcpServers":{}}']]) {
      writeFileSync(join(config, name), text);
      const before = listing(x);
      expect([name, (await go(x, { cfg: second, turn: 2 })).code, listing(x)]).toEqual([name, 2, before]);
      unlinkSync(join(config, name));
    }
    const before = listing(x);
    expect([(await go(x, { cfg: second, turn: 2, conversation: "not-a-uuid" })).code, listing(x)]).toEqual([2, before]);
    const r = await go(x, { cfg: second, turn: 2 });
    expect([r.code, r.response, r.result.in, r.result.out, r.result.cached, r.result.response]).toEqual([0, "second", 2000, 20, 1000, "response.2.md"]);
    expect(r.result.agy_usage).toEqual({ input_tokens: 9000, output_tokens: 90, thinking_tokens: 0, cache_read_tokens: 4000, total_tokens: 9090 });
    expect(records(x).at(-1)?.args).toEqual([...FLAGS, OPEN, "--conversation", CONVERSATION]);
    const turn2 = readdirSync(x.dir).filter((f) => f.includes(".2."));
    expect(turn2.sort()).toEqual(["log.2.ndjson", "prompt.2.md", "response.2.md", "result.2.json", "stderr.2.txt"]);
    expect(readFileSync(join(x.dir, "session_id"), "utf8")).toBe(`${CONVERSATION}\n`);
  }, 30_000);
});

// Letters, dots and slashes: CANARY holds a digit in every 5 characters, so leaks() never matches these.
const ACCESS = "ya.LoginAccessPieceKiloLima";
const REFRESH = "1//LoginRefreshPieceMikeNovember";
// REFRESH past its slashes, in no other test text.
const REFRESH_BODY = "LoginRefreshPieceMikeNovember";
const LEAF = join(".gemini", "antigravity-cli", "antigravity-oauth-token");
const SUB_ENV = ENV_NAMES.filter((n) => n !== "GEMINI_API_KEY");
const gone = (p: string) => lstatSync(p, { throwIfNoEntry: false }) === undefined;
const private600 = (p: string) => {
  const st = lstatSync(p);
  return st.isFile() && (st.mode & 0o777) === 0o600;
};

// No auth file, a login of mode 600 in the subscription home, and a FIFO in the key file's place whose writer leaves
// the opened marker only once a reader opens it.
function subscribe(home: Home) {
  const sub = join(home.dir, ".gemini-accounts", "sub");
  mkdirSync(join(sub, ".gemini", "antigravity-cli"), { recursive: true, mode: 0o700 });
  const login = join(sub, LEAF);
  writeFileSync(login, `{"access_token":"${ACCESS}","refresh_token":"${REFRESH}"}\n`, { mode: 0o600 });
  unlinkSync(join(home.dir, ".agents", "gemini-auth"));
  const key = join(home.dir, ".config/gemini/.env");
  unlinkSync(key);
  expect(spawnSync("mkfifo", ["-m", "600", key]).status).toBe(0);
  const opened = join(root, `opened${++seq}`);
  const writer = spawn("/bin/sh", ["-c", ': > "$0" && : > "$1"', key, opened], { stdio: "ignore" });
  writers.push(writer);
  const unopened = async () => {
    await Bun.sleep(300);
    writer.kill("SIGKILL");
    return !existsSync(opened);
  };
  return { sub, login, unopened };
}

describe("run on the subscription", () => {
  const SUB_OPEN = '{"permissions":{"deny":["write_file(*)"]}}';

  test("a run and its resume: no key and no modelProvider, the login linked for each turn and gone after it, a planted file replaced", async () => {
    const home = makeHome();
    const s = subscribe(home);
    const x = setup({ home });
    const leaf = join(x.dir, "home", LEAF);
    const first = await go(x, { auth: "subscription" });
    const goneAfterFirst = gone(leaf);
    writeFileSync(leaf, "planted by a command", { mode: 0o600 });
    const second = await go(x, { auth: "subscription", turn: 2 });
    const [a, b] = records(x);
    expect([first.code, second.code, first.result.auth, second.result.auth, second.response]).toEqual([0, 0, "subscription", "subscription", "fine"]);
    expect([a.envNames, b.envNames, a.keyMatches, b.keyMatches]).toEqual([SUB_ENV, SUB_ENV, false, false]);
    expect([a.args, b.args]).toEqual([[...FLAGS, SUB_OPEN], [...FLAGS, SUB_OPEN, "--conversation", CONVERSATION]]);
    expect([a.login, b.login, goneAfterFirst, gone(leaf), private600(s.login)]).toEqual(["link", "link", true, true, true]);
    expect(existsSync(join(x.dir, "home", ".gemini", "antigravity-cli", "settings.json"))).toBe(false);
    expect(await s.unopened()).toBe(true);
  }, 30_000);

  test("a sign-in on agy 1.6.1: agy finds the login under its second name, and an earlier login's pieces are hidden and refused too", async () => {
    const home = makeHome();
    const s = subscribe(home);
    const NEWER = "ya.NewerAccessPieceOscarPapa";
    const second = `${s.login}-unified`;
    writeFileSync(join(s.sub, ".gemini", "antigravity-unified-session"), "");
    writeFileSync(second, `{"access_token":"${NEWER}"}\n`, { mode: 0o600 });
    const x = setup({ home });
    const r = await go(x, { auth: "subscription", cfg: { script: [{ answer: `${NEWER} ${REFRESH}` }, { result: "SUCCESS", response: `${NEWER} ${REFRESH}` }] } });
    expect([r.code, records(x)[0].login, r.response, gone(join(x.dir, "home", LEAF)), gone(join(x.dir, "home", `${LEAF}-unified`)), private600(second)]).toEqual([0, "link", "[redacted] [redacted]", true, true, true]);
    expect(walk(x.dir).filter((f) => [NEWER, REFRESH_BODY].some((p) => readFileSync(f, "utf8").includes(p)))).toEqual([]);
    const p = await go(setup({ home }), { auth: "subscription", prompt: `quoting ${REFRESH}` });
    expect([p.code, p.spawns]).toEqual([2, 0]);
  }, 30_000);

  test("the login's pieces are hidden from the turn's start; a refresh's new piece, in place or by rename, from the answer and result.json", async () => {
    for (const refresh of ["inplace", "rename"]) {
      const home = makeHome();
      const s = subscribe(home);
      const x = setup({ home });
      const r = await go(x, { auth: "subscription", cfg: { refresh } });
      const text = (f: string) => readFileSync(join(x.dir, f), "utf8");
      const echoed = ["response.md", "log.ndjson", "stderr.txt", "result.json"].map((f) => text(f).includes("[redacted]"));
      expect([refresh, r.code, ...echoed]).toEqual([refresh, 0, true, true, true, true]);
      const held = ["response.md", "log.ndjson", "stderr.txt"].flatMap((f) => [ACCESS, REFRESH].map((p) => text(f).includes(p)));
      expect([refresh, ...held, text("response.md").includes(REFRESHED), text("result.json").includes(REFRESHED)]).toEqual([refresh, ...held.map(() => false), false, false]);
      // In place lands in the login itself; a rename leaves the login as it was.
      expect([refresh, gone(join(x.dir, "home", LEAF)), private600(s.login), readFileSync(s.login, "utf8").includes(REFRESHED)]).toEqual([refresh, true, true, refresh === "inplace"]);
    }
    const home = makeHome();
    subscribe(home);
    const y = setup({ home });
    const p = await go(y, { auth: "subscription", prompt: `quoting ${REFRESH}` });
    expect([p.code, p.out, records(y).length, readdirSync(y.dir)]).toEqual([2, ["ERROR: the prompt holds a piece of the subscription login: stop and tell the owner"], 0, []]);
    // The piece with each / written \/, as a JSON encoder may print it: hidden from every file, and refused in a prompt.
    const esc = REFRESH.replaceAll("/", "\\/");
    const e = setup({ home });
    const er = await go(e, { auth: "subscription", cfg: { script: [{ answer: esc }, { err: esc }, { result: "SUCCESS", response: esc, denied: [esc] }] } });
    const kept = walk(e.dir).filter((f) => readFileSync(f, "utf8").includes(REFRESH_BODY)).map((f) => relative(e.dir, f));
    expect([er.code, er.response, kept]).toEqual([0, "[redacted]", []]);
    const ep = await go(setup({ home }), { auth: "subscription", prompt: `quoting ${esc}` });
    expect([ep.code, ep.out, ep.spawns]).toEqual([2, ["ERROR: the prompt holds a piece of the subscription login: stop and tell the owner"], 0]);
  }, 30_000);

  test("a turn's command that swaps a dir above the link for a link leaves the login, or another dir's link, in place; the run keeps its outcome, and the next turn is refused unspawned", async () => {
    const home = makeHome();
    const s = subscribe(home);
    const other = join(root, `other${++seq}`);
    mkdirSync(other);
    symlinkSync(s.login, join(other, "antigravity-oauth-token"));
    const loginDir = (base: string) => join(base, ".gemini", "antigravity-cli");
    // label, the dir under the private home to swap, its new target, and the entry that must survive as what it was
    const swaps: [string, string, string, string, "file" | "link"][] = [
      ["home itself, onto the subscription home", "", s.sub, s.login, "file"],
      ["its login dir, onto the subscription home's", loginDir(""), loginDir(s.sub), s.login, "file"],
      ["its login dir, onto a dir holding a link at the leaf's name", loginDir(""), other, join(other, "antigravity-oauth-token"), "link"],
    ];
    for (const [label, under, target, kept, kind] of swaps) {
      const x = setup({ home });
      const priv = join(x.dir, "home");
      const swapped = join(priv, under);
      // Only ever the private home the engine made: HOME is checked before anything is removed.
      const sh = `[ "$HOME" = '${priv}' ] && rm -rf -- '${swapped}' && ln -s '${target}' '${swapped}'`;
      const r = await go(x, { auth: "subscription", cfg: { script: [{ sh }, ...FINE] } });
      const st = lstatSync(kept);
      const note = r.out.find((l) => l.startsWith("NOTE: "));
      expect([label, r.code, r.response, lstatSync(swapped).isSymbolicLink(), kind === "file" ? private600(kept) : st.isSymbolicLink()]).toEqual([label, 0, "fine", true, true]);
      expect([label, note?.includes("is left in place"), r.log.at(-1)?.left === note?.slice("NOTE: ".length)]).toEqual([label, true, true]);
      const again = await go(x, { auth: "subscription", turn: 2 });
      expect([label, again.code, again.spawns, lstatSync(kept).isSymbolicLink()]).toEqual([label, 2, 0, kind === "link"]);
    }
    expect(readFileSync(s.login, "utf8")).toBe(`{"access_token":"${ACCESS}","refresh_token":"${REFRESH}"}\n`);
  }, 30_000);

  test("a run naming the other auth than the owner's file refuses before any read, the key file unopened", async () => {
    const home = makeHome();
    const s = subscribe(home);
    const x = setup({ home });
    const r = await go(x, { auth: "key" });
    expect([r.code, r.out[0], records(x).length, readdirSync(x.dir), await s.unopened()]).toEqual([
      4, "ERROR: the call names key auth, and the owner's file selects subscription", 0, [], true,
    ]);
    const y = setup();
    const k = await go(y, { auth: "subscription" });
    expect([k.code, k.out[0], records(y).length, readdirSync(y.dir)]).toEqual([4, "ERROR: the call names subscription auth, and the owner's file selects key", 0, []]);
  }, 30_000);
});

describe("consult on the subscription", () => {
  // Written out here, not imported, so the test pins the profile itself: a main agent with no tools.
  const AGENT = "---\nname: consult\ndescription: Answers the user's messages with no tools.\nmainAgent: true\ntools: []\n---\nAnswer the user's messages.\n";
  const DENY = '{"permissions":{"deny":["command(*)","write_file(*)","read_file(*)","read_url(*)","execute_url(*)","mcp(*)"]}}';
  const CARBON = [...FLAGS.map((f) => (f === "gemini-4-neon" ? "gemini-4-carbon" : f)), DENY, "--agent", "consult"];
  const OK = "OK: gemini-4-carbon in=1000 cached=500 thought=? out=10 total=1510";

  // A consult dir as run-gemini.sh leaves it on the subscription, with x naming its agy/ for the run helpers.
  function consultDir(home: Home, effort = "high", model = "") {
    const dir = join(root, `consult${++seq}`);
    mkdirSync(dir, { mode: 0o700 });
    for (const [name, text] of [["effort", effort], ["model", model], ["auth", "subscription"], ["prompt.md", "Judge this.\n"]]) writeFileSync(join(dir, name), text);
    const x: Ctx = { home, top: join(dir, "agy", "cwd"), dir: join(dir, "agy") };
    return { dir, x };
  }

  const held = (text: string) => leaks(text) || [ACCESS, REFRESH, OLD].some((p) => text.includes(p));
  // Turn n, its follow-up written first; after it no file holds a piece of the canary key or the login, or the old key,
  // and nothing the stub started is left.
  async function turn(c: { dir: string; x: Ctx }, n: number, o: { cfg?: object; prompt?: string; auth?: "key" | "subscription"; onHome?: () => void } = {}) {
    writeFileSync(join(c.x.home.dir, "stub.json"), JSON.stringify(o.cfg ?? { script: FINE }));
    if (n > 0 || o.prompt) writeFileSync(join(c.dir, n === 0 ? "prompt.md" : `followup-${n}.md`), o.prompt ?? `Follow-up ${n}.`);
    const out: string[] = [];
    let spawns = 0;
    const deps: RunDeps = {
      get home() {
        o.onHome?.();
        return c.x.home.dir;
      },
      uid: UID, now: () => Date.now(), timers: { set: (fn, ms) => setTimeout(fn, ms), clear: (h) => clearTimeout(h as ReturnType<typeof setTimeout>) },
      limits: { ...LIMITS, grace: 300, poll: POLL }, signals: () => {}, input: () => {}, out: (line) => out.push(line), env: WORKER_ENV,
      spawn: (file, args, opts) => {
        spawns++;
        return spawn(file, args, opts);
      },
      stdin: async () => Buffer.alloc(0), clock: () => performance.now(),
    };
    const code = await consult([c.dir, String(n), o.auth ?? "subscription"], deps);
    for (const f of walk(c.dir)) expect([relative(c.dir, f), held(readFileSync(f, "latin1"))]).toEqual([relative(c.dir, f), false]);
    for (const r of records(c.x)) expect(leftovers(r.env.GEMINI_WORKER_ID, [r.sid, r.child].filter(Boolean))).toEqual([]);
    expect(started(c.x)).toEqual([]);
    const s = n === 0 ? "" : `-${n}`;
    const read = (name: string) => (existsSync(join(c.dir, name)) ? readFileSync(join(c.dir, name), "utf8") : undefined);
    return { code, out, spawns, response: read(`response${s}.md`), ended: read(`ended${s}.txt`) };
  }

  // agy's own step on a resumed conversation, which a tool-free call allows.
  const SYSTEM = { event: "step_update", step_update: { conversation_id: CONVERSATION, step_index: 3, state: "DONE", step_type: "system_message", duration_seconds: 0.0005 } };

  test("a turn and its resume answer in an empty agy/cwd as the tool-less consult agent, all six actions denied, on the login's link, with no key", async () => {
    const home = makeHome();
    const s = subscribe(home);
    const c = consultDir(home);
    const first = await turn(c, 0);
    const second = await turn(c, 1, { cfg: { resume: [{ raw: JSON.stringify(SYSTEM) }, ...FINE] } });
    expect([first.code, second.code, first.response, second.response, first.ended, second.ended]).toEqual([0, 0, "fine", "fine", undefined, undefined]);
    expect([first.out.at(-1), second.out.at(-1), readFileSync(join(c.x.dir, "log.2.ndjson"), "utf8").includes('"system_message"')]).toEqual([OK, OK, true]);
    const [a, b] = records(c.x);
    expect([a.args, b.args]).toEqual([CARBON, [...CARBON, "--conversation", CONVERSATION]]);
    expect([a.cwd, b.cwd, a.login, b.login, a.envNames, b.envNames, a.agents, b.agents]).toEqual([c.x.top, c.x.top, "link", "link", SUB_ENV, SUB_ENV, { "consult.md": AGENT }, { "consult.md": AGENT }]);
    expect(JSON.parse(received(c.x, a.pid)).message.content).toBe("Judge this.\n");
    // A wrap-up is a launch too: the same agent and deny rules.
    const w = consultDir(home);
    const wrapped = await turn(w, 0, { cfg: { script: [{ answer: "a", usage: [4_100_000, 0, 0] }, { hold: true }], resume: FINE } });
    expect([wrapped.code, wrapped.response, records(w.x)[1]?.args]).toEqual([0, "fine", [...CARBON, "--conversation", CONVERSATION]]);
    expect([readdirSync(c.x.top), gone(join(c.x.dir, "home", LEAF)), private600(s.login), await s.unopened()]).toEqual([[], true, true, true]);
  }, 30_000);

  test("a login that fails its check, or changes or goes before its read, ends the turn unsent with the unscanned prompt copy emptied", async () => {
    const inHide = (fn: () => void) => () => {
      if (new Error().stack?.includes("hideLogins")) fn();
    };
    // label, done to the logins before the turn, done as they are read, and the refusal; the prompt holds the first login's token
    const cases: [string, (login: string) => void, (login: string) => () => void, (login: string) => string][] = [
      ["a second login of mode 644", (p) => chmodSync(`${p}-unified`, 0o644), () => () => {}, (p) => `${p}-unified is not mode 600`],
      ["one turned mode 644 after its check", () => {}, (p) => inHide(() => chmodSync(p, 0o644)), (p) => `${p} is not mode 600`],
      ["one gone after its check, a good one left", () => {}, (p) => inHide(() => rmSync(p, { force: true })), (p) => `${p} cannot be opened (ENOENT); it must be a regular file, not a symlink`],
    ];
    for (const [label, before, onHome, says] of cases) {
      const home = makeHome();
      const { login } = subscribe(home);
      writeFileSync(`${login}-unified`, "x".repeat(40), { mode: 0o600 });
      before(login);
      const c = consultDir(home);
      const r = await turn(c, 0, { prompt: `Judge ${ACCESS}.`, onHome: onHome(login) });
      const copy = join(c.dir, "prompt.md");
      const emptied = `NEXT: nothing was sent; ${copy} could not be checked for the login, so it is emptied without being scanned for credentials`;
      expect([label, r.code, r.spawns, r.ended, readFileSync(copy, "utf8"), r.out[0], r.out.at(-1)]).toEqual([label, 4, 0, "not-sent\n", "", `ERROR: ${says(login)}`, emptied]);
    }
  }, 30_000);

  test("a recorded xhigh runs on Neon, at turn 0 and on the follow-up that re-reads it; on the default model the turn ends not-sent unspawned", async () => {
    const home = makeHome();
    subscribe(home);
    const n = consultDir(home, "xhigh", "gemini-4-neon");
    const codes = [(await turn(n, 0)).code, (await turn(n, 1)).code];
    const NEON = [...FLAGS.map((f) => (f === "high" ? "xhigh" : f)), DENY, "--agent", "consult"];
    expect([codes, records(n.x).map((r) => r.args)]).toEqual([[0, 0], [NEON, [...NEON, "--conversation", CONVERSATION]]]);
    const d = consultDir(home, "xhigh");
    const r = await turn(d, 0);
    expect([r.code, r.spawns, r.ended, r.out[0]]).toEqual([
      2, 0, "not-sent\n", `ERROR: ${join(d.dir, "effort")} must hold an effort gemini-4-carbon takes: low, medium or high, or xhigh on gemini-4-neon or gemini-4-hydrogen`,
    ]);
  }, 30_000);

  test("any step but the user's input, a model response or agy's system message, or any other event, ends the turn tool with no answer published", async () => {
    const home = makeHome();
    subscribe(home);
    const unknown = { event: "step_update", step_update: { conversation_id: CONVERSATION, step_index: 4, state: "DONE", step_type: "browser_action" } };
    const listed = { event: "step_update", step_update: { ...SYSTEM.step_update, step_type: ["system_message"] } };
    const cases: [string, object[]][] = [
      ["a tool step", [{ tool: "manage_task" }, ...FINE]],
      ["a step of an unknown type", [{ raw: JSON.stringify(unknown) }, ...FINE]],
      ["a step whose type is a list holding an allowed name", [{ raw: JSON.stringify(listed) }, ...FINE]],
      ["an event of another kind", [{ raw: '{"event":"other","other":{}}' }, ...FINE]],
    ];
    for (const [label, script] of cases) {
      const c = consultDir(home);
      const r = await turn(c, 0, { cfg: { script } });
      const result = JSON.parse(readFileSync(join(c.x.dir, "result.json"), "utf8"));
      expect([label, r.code, r.response, r.ended, result.reason, r.out.slice(-2)]).toEqual([
        label, 1, undefined, "tool\n", "tool",
        [
          "ERROR: turn 0 ended tool, so no answer is kept",
          "NEXT: the model reached for a tool, which may have run before the turn was ended; the answer is withheld, and the conversation keeps the turn: ask again for an answer that needs none",
        ],
      ]);
    }
  }, 30_000);

  test("a prompt holding a piece of the login, or a key-file line, ends the turn not-sent unspawned, its copy emptied in place, a key line also when another check refuses first; a consult naming key under the subscription refuses before any read", async () => {
    const home = makeHome();
    const s = subscribe(home);
    const c = consultDir(home);
    const p = await turn(c, 0, { prompt: `quoting ${REFRESH}` });
    const emptied = (dir: string, name: string) => `NEXT: nothing was sent; ${join(dir, name)} is emptied, and the prompt file passed in still holds it`;
    expect([p.code, p.spawns, p.response, p.ended, p.out]).toEqual([
      2, 0, undefined, "not-sent\n", ["ERROR: the prompt holds a piece of the subscription login: stop and tell the owner", emptied(c.dir, "prompt.md")],
    ]);
    const f = consultDir(home);
    expect((await turn(f, 0)).code).toBe(0);
    const q = await turn(f, 1, { prompt: `see:\nGEMINI_API_KEY=${OLD}\n` });
    expect([q.code, q.spawns, q.ended, q.out, readFileSync(join(f.dir, "followup-1.md"), "utf8")]).toEqual([
      2, 0, "not-sent\n", ["ERROR: the prompt holds the Gemini key: stop and tell the owner", emptied(f.dir, "followup-1.md")], "",
    ]);
    // Refused first by another check, before the prompt is read or before the engine's own check: emptied all the same.
    const bad = makeHome();
    subscribe(bad);
    writeFileSync(join(bad.dir, ".agents", "gemini-agy"), `path=${bad.bin}\nsha256=${"0".repeat(64)}\nversion=1.5.15-stub\n`, { mode: 0o600 });
    for (const [label, e] of [["an effort the model does not take", consultDir(home, "xhigh")], ["a pin the binary no longer matches", consultDir(bad)]] as const) {
      const r = await turn(e, 0, { prompt: `see:\nGEMINI_API_KEY=${OLD}\n` });
      expect([label, r.spawns, r.ended, r.out.slice(-2), readFileSync(join(e.dir, "prompt.md"), "utf8")]).toEqual([
        label, 0, "not-sent\n", ["ERROR: the prompt holds the Gemini key: stop and tell the owner", emptied(e.dir, "prompt.md")], "",
      ]);
    }
    // Over the 2 MiB the engine reads, a prompt is refused unscanned, so its copy is emptied unscanned.
    const big = consultDir(home);
    const o = await turn(big, 0, { prompt: `GEMINI_API_KEY=${OLD}\n${"x".repeat(2 * 1024 * 1024)}` });
    const copy = join(big.dir, "prompt.md");
    expect([o.spawns, o.ended, o.out.at(-1), readFileSync(copy, "utf8")]).toEqual([
      0, "not-sent\n", `NEXT: nothing was sent; ${copy} is over 2097152 bytes, so it is emptied without being scanned for credentials`, "",
    ]);
    const d = consultDir(home);
    const k = await turn(d, 0, { auth: "key" });
    expect([k.code, k.spawns, k.ended, k.out[0], existsSync(d.x.dir), await s.unopened()]).toEqual([
      4, 0, "not-sent\n", "ERROR: the call names key auth, and the owner's file selects subscription", false, true,
    ]);
  }, 30_000);

  // Root writes into a dir of mode 500, so the copy would be emptied after all.
  test.skipIf(UID === 0)("a copy the engine could not empty is reported once, not again as the turn ends", async () => {
    const home = makeHome();
    subscribe(home);
    const c = consultDir(home);
    expect((await turn(c, 0)).code).toBe(0);
    // A key no file check in turn() looks for, since the copy keeps it.
    const prompt = "see:\nGEMINI_API_KEY=kept-key-hhhh-iiii\n";
    writeFileSync(join(c.dir, "followup-1.md"), prompt);
    chmodSync(c.dir, 0o500);
    const r = await turn(c, 1, { prompt });
    chmodSync(c.dir, 0o700);
    const once = (start: string) => r.out.filter((l) => l.startsWith(start)).length;
    expect([r.spawns, once("ERROR: the prompt holds the Gemini key"), once(`NEXT: nothing was sent; ${join(c.dir, "followup-1.md")} could not be emptied`)]).toEqual([0, 1, 1]);
  }, 30_000);

  test("answer, then turns refused unsent (the agent file changed or joined, agy/, home/ or cwd/ not as made), then an answer in the agy turn they left free", async () => {
    const home = makeHome();
    subscribe(home);
    const c = consultDir(home);
    expect((await turn(c, 0)).code).toBe(0);
    const at = (p: string) => join(c.x.dir, p);
    const agent = at("home/.gemini/config/agents/consult.md");
    const cases: [string, number, () => void, () => void][] = [
      ["consult.md given a tool", 4, () => writeFileSync(agent, AGENT.replace("tools: []", "tools: [search_web]")), () => writeFileSync(agent, AGENT)],
      ["another agent beside it", 4, () => writeFileSync(at("home/.gemini/config/agents/other.md"), AGENT), () => unlinkSync(at("home/.gemini/config/agents/other.md"))],
      ["agy/ open to group", 2, () => chmodSync(c.x.dir, 0o750), () => chmodSync(c.x.dir, 0o700)],
      ["home/ a link", 2, () => {
        renameSync(at("home"), at("home.real"));
        symlinkSync(at("home.real"), at("home"));
      }, () => {
        unlinkSync(at("home"));
        renameSync(at("home.real"), at("home"));
      }],
      ["cwd/ holding a file", 2, () => writeFileSync(at("cwd/AGENTS.md"), "steer"), () => unlinkSync(at("cwd/AGENTS.md"))],
    ];
    let n = 1;
    for (const [label, code, change, undo] of cases) {
      change();
      const r = await turn(c, n++);
      undo();
      expect([label, r.code, r.spawns, r.response, r.ended]).toEqual([label, code, 0, undefined, "not-sent\n"]);
    }
    const last = await turn(c, n);
    expect([last.code, last.response, records(c.x).length, records(c.x).at(-1)?.args, existsSync(at("prompt.2.md")), existsSync(at("prompt.3.md"))]).toEqual([
      0, "fine", 2, [...CARBON, "--conversation", CONVERSATION], true, false,
    ]);
  }, 60_000);

  test("answer, then a tool stop, then a follow-up the conversation still takes; a sent turn that leaves no full record gets no outcome file", async () => {
    const home = makeHome();
    const s = subscribe(home);
    const c = consultDir(home);
    expect((await turn(c, 0)).code).toBe(0);
    const stop = await turn(c, 1, { cfg: { script: [{ tool: "search_web" }, ...FINE] } });
    const next = await turn(c, 2);
    expect([stop.code, stop.ended, next.code, next.response, records(c.x).at(-1)?.args]).toEqual([1, "tool\n", 0, "fine", [...CARBON, "--conversation", CONVERSATION]]);
    // The login unreadable at the turn's end: the refresh hook throws, so the call writes no result.
    const cut = await turn(c, 3, { cfg: { script: [{ sh: `chmod 644 '${s.login}'` }, ...FINE] } });
    chmodSync(s.login, 0o600);
    expect([cut.code, cut.response, cut.ended, existsSync(join(c.x.dir, "prompt.4.md")), existsSync(join(c.x.dir, "result.4.json"))]).toEqual([1, undefined, undefined, true, false]);
    expect(cut.out.at(-1)).toBe("NEXT: the turn may have been sent and left no full record, so this conversation cannot go on: start a new one with run-gemini.sh");
  }, 30_000);
});
