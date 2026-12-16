// The gemini worker pump's core, in-process, against a stand-in agy compiled from tests/fixtures/agy-stub.ts, in a temp
// git worktree with a temp home holding a pin, the auth key, settings and a canary key: no real agy, no real key, no network. Key
// values are compared only as booleans, so a failing assertion never prints one.
import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { type ChildProcess, type SpawnOptions, spawn, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  appendFileSync, chmodSync, copyFileSync, existsSync, linkSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, renameSync, rmSync, statSync, symlinkSync, unlinkSync,
  utimesSync, writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, join } from "node:path";
import { conversationOf, isStep, paneParts, resultOf, toolDone, userEvent } from "../skills/gemini/engines/agy-stream.ts";
import { binaryRule, type Deps, gitState, LIMITS, type Limits, mark, pump, type Spawn } from "../skills/gemini/engines/agy.ts";
import { RECORDED, toolStep } from "./fixtures/agy-stub.ts";

// Every third character is a capital, so no 5-character run of it occurs in timestamps, hex ids or plain words.
const CANARY = "AIzaQz1Rx2Sw3Tv4Uu5Vt6Ws7Xr8Yq9Zp0Ao1Bn2Cm3";
// A key the key file does not hold: only the key-line check catches it.
const OLD = "fake-old-key-dddd-eeee-ffff";
const SUBAGENT = "You are a subagent. Don't run memo.";
const SHIMS = join(import.meta.dir, "..", "skills", "gemini", "shims");
const FLAGS = ["--input-format", "stream-json", "--output-format", "stream-json", "--dangerously-skip-permissions", "--disable-slash-commands", "--model", "gemini-4-carbon", "--effort", "low"];
const ENV_NAMES = ["AGY_CLI_DISABLE_AUTO_UPDATE", "CREW_WORKER", "GEMINI_API_KEY", "GEMINI_WORKER", "GEMINI_WORKER_ID", "GIT_TERMINAL_PROMPT", "HOME", "LANG", "LOGNAME", "PATH", "SHELL", "TERM", "TMPDIR", "USER"];
const UID = process.getuid?.() ?? 0;
const root = mkdtempSync(join(tmpdir(), "gemini-agy-test-"));
const WORKER_ENV = { WORKER_PATH: "/usr/bin:/bin", WORKER_USER: "tester", WORKER_LOGNAME: "tester", WORKER_SHELL: "/bin/bash", WORKER_LANG: "C.UTF-8", WORKER_TMPDIR: root };
// The test's own git ignores the owner's config, so no signing or hook of theirs runs.
const GIT_ENV = { ...process.env, GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_NOSYSTEM: "1" };
let stubBin = "";
let stubSha = "";
const sha = (path: string) => createHash("sha256").update(readFileSync(path)).digest("hex");

beforeAll(() => {
  stubBin = join(root, "agy-stub");
  const r = spawnSync(process.execPath, ["build", "--compile", "--outfile", stubBin, join(import.meta.dir, "fixtures", "agy-stub.ts")], { encoding: "utf8" });
  if (r.status !== 0) throw new Error(`the stub did not compile: ${r.stderr}`);
  stubSha = sha(stubBin);
}, 120_000);
// Each blocks on its FIFO until a reader opens it, so one whose test never checks would outlive the run.
const writers: ChildProcess[] = [];
// A failed or timed-out test can leave a stub's HUP- and TERM-ignoring child looping. agy's environment, and so every
// process it starts, carries TMPDIR=<root>; a child that cleared its environment is found by its recorded session.
afterAll(() => {
  for (const w of writers) w.kill("SIGKILL");
  const homes = readdirSync(root).filter((d) => d.startsWith("home"));
  const sids = new Set(homes.flatMap((d) => records({ dir: join(root, d), bin: "" }).map((r) => r.child)).filter(Boolean));
  for (const pid of readdirSync("/proc").filter((n) => /^[0-9]+$/.test(n) && Number(n) !== process.pid)) {
    try {
      const stat = readFileSync(`/proc/${pid}/stat`, "utf8");
      const sid = Number(stat.slice(stat.lastIndexOf(")") + 2).split(" ")[3]);
      const env = `\0${readFileSync(`/proc/${pid}/environ`, "latin1")}`;
      if (statSync(`/proc/${pid}`).uid === UID && (sids.has(sid) || env.includes(`\0TMPDIR=${root}\0`))) process.kill(Number(pid), "SIGKILL");
    } catch {
      // gone, or another user's
    }
  }
  rmSync(root, { recursive: true, force: true });
});

let seq = 0;
type Home = { dir: string; bin: string };
// A hard link per home: a test that renames over its path leaves the others' stub alone.
function makeHome(): Home {
  const dir = join(root, `home${++seq}`);
  for (const d of [".agents", "bin", ".gemini/antigravity-cli", ".gemini/config", ".config/gemini"]) mkdirSync(join(dir, d), { recursive: true });
  const bin = join(dir, "bin", "agy");
  linkSync(stubBin, bin);
  writeFileSync(join(dir, ".agents", "gemini-agy"), `path=${bin}\nsha256=${stubSha}\nversion=1.5.15-stub\n`, { mode: 0o600 });
  writeFileSync(join(dir, ".agents", "gemini-auth"), "key\n", { mode: 0o600 });
  writeFileSync(join(dir, ".gemini/antigravity-cli/settings.json"), '{ "modelProvider": "gemini" }\n');
  writeFileSync(join(dir, ".config/gemini/.env"), `GEMINI_API_KEY=${CANARY}\n`, { mode: 0o600 });
  return { dir, bin };
}

type Repo = { wt: string; config: string };
function makeRepo(): Repo {
  const repo = join(root, `repo${++seq}`);
  const wt = join(root, `wt${seq}`);
  const git = (...a: string[]) => {
    const r = spawnSync("git", a, { encoding: "utf8", env: GIT_ENV });
    if (r.status !== 0) throw new Error(`git ${a.join(" ")}: ${r.stderr}`);
  };
  git("init", "-q", repo);
  writeFileSync(join(repo, "README"), "x\n");
  git("-C", repo, "add", ".");
  git("-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "init");
  git("-C", repo, "worktree", "add", "-q", wt);
  return { wt, config: join(repo, ".git", "config") };
}

type Opts = { cfg?: object | ((r: Repo) => object); cap?: number; limits?: Partial<Limits>; spawn?: Spawn; director?: number; home?: Home; grant?: string };
const makeDeps = (home: Home, pane: string[], o: Opts, signals: Deps["signals"] = () => {}): Deps => ({
  home: home.dir, uid: UID, now: () => Date.now(), timers: { set: (fn, ms) => setTimeout(fn, ms), clear: (h) => clearTimeout(h as ReturnType<typeof setTimeout>) },
  limits: { ...LIMITS, grace: 300, poll: 20, ...o.limits }, spawn: o.spawn ?? ((file, args, opts) => spawn(file, args, opts)), signals,
  input: () => {}, out: (line) => pane.push(line), env: WORKER_ENV,
});
type Worker = Awaited<ReturnType<typeof start>>;
async function start(o: Opts = {}) {
  const home = o.home ?? makeHome();
  const repo = makeRepo();
  writeFileSync(join(home.dir, "stub.json"), JSON.stringify(typeof o.cfg === "function" ? o.cfg(repo) : (o.cfg ?? {})));
  const state = join(root, `state${++seq}`, "w");
  mkdirSync(state, { recursive: true, mode: 0o700 });
  const pane: string[] = [];
  let stop = (_signal: string) => {};
  let typed = (_line: string) => {};
  const deps = makeDeps(home, pane, o, (fn) => {
    stop = fn;
  });
  deps.input = (fn) => {
    typed = fn;
  };
  const grant = o.grant === undefined ? [] : [o.grant];
  const done = pump([state, repo.wt, "gemini-4-carbon", "low", String(o.cap ?? 0), String(o.director ?? process.pid), ...grant], deps);
  return { home, repo, state, pane, done, stop: () => stop("SIGINT"), type: (line: string) => typed(line) };
}

// biome-ignore lint/suspicious/noExplicitAny: log entries are free-form JSON
type Entry = Record<string, any>;
const entries = (w: Worker): Entry[] =>
  existsSync(join(w.state, "log.ndjson")) ? readFileSync(join(w.state, "log.ndjson"), "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l)) : [];
const gw = (w: Worker, type: string) => entries(w).filter((e) => e.src === "gw" && e.type === type);
async function until<T>(fn: () => T | undefined | false, ms = 15_000): Promise<T> {
  for (const end = Date.now() + ms; ; await Bun.sleep(20)) {
    const v = fn();
    if (v) return v;
    if (Date.now() > end) throw new Error("timed out");
  }
}
const ready = (w: Worker) => until(() => gw(w, "ready")[0]);
const turns = (w: Worker, n: number) => until(() => gw(w, "turn").length >= n && gw(w, "turn"));

let clock = 1_700_000_000_000_000;
function send(w: Worker, text: string) {
  const us = ++clock;
  const tmp = join(w.state, "inbox", `.tmp-${us}`);
  writeFileSync(tmp, text);
  renameSync(tmp, join(w.state, "inbox", `${Math.floor(us / 1e6)}.${String(us % 1e6).padStart(6, "0")}-${process.pid}`));
}

// The stub records under its HOME: the home itself, or on the subscription the subscription home.
const subOf = (h: Home) => join(h.dir, ".gemini-accounts", "sub");
const stubDirs = (h: Home) => [join(h.dir, "stub"), join(subOf(h), "stub")].filter((d) => existsSync(d));
// biome-ignore lint/suspicious/noExplicitAny: the stub's own records
const records = (h: Home): Record<string, any>[] =>
  stubDirs(h).flatMap((d) => readdirSync(d).filter((f) => f.endsWith(".json")).map((f) => JSON.parse(readFileSync(join(d, f), "utf8"))));
const stubFile = (h: Home, ext: string) => {
  const name = `${records(h)[0].pid}${ext}`;
  return readFileSync(join(stubDirs(h).find((d) => existsSync(join(d, name))) ?? "", name), "utf8");
};
const leaks = (text: string) => Array.from({ length: CANARY.length - 4 }, (_, i) => CANARY.slice(i, i + 5)).some((w) => text.includes(w));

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

// After any end: the log parses line by line, neither it nor the pane holds a canary run, and nothing agy started is left.
async function finished(w: Worker) {
  const code = await w.done;
  const raw = readFileSync(join(w.state, "log.ndjson"), "utf8");
  for (const line of raw.split("\n").filter(Boolean)) {
    expect(Buffer.byteLength(line)).toBeLessThan(64 * 1024);
    JSON.parse(line);
  }
  expect(leaks(raw)).toBe(false);
  expect(leaks(w.pane.join("\n"))).toBe(false);
  // An agy gone before its spawned line leaves no marker in the log; its recorded sessions still count.
  const marker = gw(w, "spawned")[0]?.marker ?? records(w.home)[0]?.env.GEMINI_WORKER_ID ?? "none";
  const sids = records(w.home).flatMap((r) => [r.sid, r.child].filter(Boolean));
  expect(leftovers(marker, sids)).toEqual([]);
  const gone = gw(w, "gone");
  expect(gone.length).toBe(1);
  expect(entries(w).at(-1)).toEqual(gone[0]);
  return { code, gone: gone[0], turns: gw(w, "turn") };
}

describe("schema", () => {
  test("reads the recorded events: cumulative totals with cached reads, tool steps once on DONE, the init id", () => {
    const evs = RECORDED.map((l) => JSON.parse(l));
    const results = evs.map(resultOf).filter(Boolean);
    expect(results).toEqual([
      { status: "SUCCESS", answer: "ok\n", turns: 1, total: 17963 + 28319 },
      { status: "SUCCESS", answer: "alpha\n", turns: 2, total: 20096 + 35972 },
      { status: "ERROR", answer: "", turns: 0, total: 0 },
    ]);
    expect(evs.map(toolDone).filter(Boolean)).toEqual([
      { index: 2, error: false },
      { index: 3, error: false },
    ]);
    expect(toolDone(toolStep(7, "DONE", "exit status 1"))).toEqual({ index: 7, error: true });
    expect(conversationOf(evs[0])).toBe("8766c9db-47ac-4645-97cc-bd1cbe524c30");
    expect(evs.filter(isStep).length).toBe(8);
    expect(paneParts(evs[3]).slice(0, 4)).toEqual(["step_update", "DONE", "tool", "run_command"]);
    expect(paneParts(evs[10])).toEqual(["step_update", "DONE", "agent_response"]);
    expect(JSON.parse(userEvent("hi"))).toEqual({ event: "user", message: { content: "hi" } });
    const usage = (u: object) => resultOf({ event: "result", result: { status: "SUCCESS", num_turns: 1, usage: u } })?.total;
    expect([usage({ total_tokens: 5 }), usage({ total_tokens: -1, cache_read_tokens: 0 }), usage({ total_tokens: 1.5, cache_read_tokens: 0 })]).toEqual([undefined, undefined, undefined]);
  });
});

describe("worker", () => {
  test("agy runs from the pinned descriptor with the flag list, exactly the listed environment, in its own session", async () => {
    const w = await start({ cfg: { child: true } });
    const r = await ready(w);
    const spawned = gw(w, "spawned")[0];
    const at = (type: string) => entries(w).findIndex((e) => e.type === type);
    expect(at("spawned")).toBeGreaterThan(-1);
    expect(at("spawned")).toBeLessThan(at("ready"));
    const rec = await until(() => records(w.home)[0]);
    expect([spawned.pid, spawned.sid, spawned.start]).toEqual([rec.pid, rec.sid, rec.start]);
    expect([r.pid, r.sid, r.start, r.marker, r.sha256, r.cap]).toEqual([rec.pid, rec.sid, rec.start, spawned.marker, stubSha, null]);
    expect(rec.args).toEqual(FLAGS);
    expect(rec.argv0).toBe(w.home.bin);
    expect(rec.envNames).toEqual(ENV_NAMES);
    expect(rec.keyMatches).toBe(true);
    expect(rec.env.GEMINI_WORKER_ID).toBe(spawned.marker);
    expect([rec.env.HOME, rec.env.TERM, rec.env.PATH]).toEqual([w.home.dir, "dumb", `${SHIMS}:/usr/bin:/bin`]);
    const ownSid = Number(readFileSync("/proc/self/stat", "utf8").split(") ")[1].split(" ")[3]);
    expect(rec.sid).toBe(rec.pid);
    expect(rec.sid).not.toBe(ownSid);
    expect(rec.tty).toBe(0);
    // Inherited: the three pipes only. After the exec, Bun's own runtime opens at most one descriptor of each other kind.
    const fds: { fd: number; target: string }[] = rec.fds;
    expect(fds.filter((d) => d.fd <= 2).map((d) => /^(pipe|socket):\[[0-9]+\]$/.test(d.target))).toEqual([true, true, true]);
    const runtime = ["anon_inode:[eventpoll]", "anon_inode:[eventfd]", "/dev/urandom", `/proc/${rec.pid}/statm`];
    const rest = fds.filter((d) => d.fd > 2).map((d) => d.target);
    expect(rest.filter((t) => !runtime.includes(t))).toEqual([]);
    expect(new Set(rest).size).toBe(rest.length);
    for (const name of ["memo", "env-exec", "send-to-mac", "claude", "codex", "agy"]) expect(spawnSync(join(SHIMS, name)).status).toBe(1);
    w.stop();
    const f = await finished(w);
    expect([f.code, f.gone.reason, f.gone.code]).toEqual([0, "stopped by SIGINT", 0]);
  }, 30_000);

  test("two messages sent during one slow turn reach agy one per result, in order, framed, the preamble only first", async () => {
    const w = await start({ cfg: { mode: "slow", delay: 400 } });
    await ready(w);
    send(w, "first task");
    send(w, `${SUBAGENT}\nsecond task`);
    const t = await turns(w, 2);
    expect(t.map((x) => [x.n, x.from, x.status, x.answer, x.tokens, x.total])).toEqual([
      [1, "director", "SUCCESS", "answer 1", 1510, 1510],
      [2, "director", "SUCCESS", "answer 2", 1510, 3020],
    ]);
    expect(stubFile(w.home, ".order")).toBe("in 1\nresult 1\nin 2\nresult 2\n");
    const sent = stubFile(w.home, ".in.ndjson").trim().split("\n").map((l) => JSON.parse(l));
    expect(sent.map((e) => e.event)).toEqual(["user", "user"]);
    const [one, two] = sent.map((e) => e.message.content as string);
    expect(one.startsWith(`${SUBAGENT}\nYou are a Gemini worker driven by another agent.`)).toBe(true);
    expect(one.includes("\n- Never start other agents or AI tools.\n")).toBe(true);
    expect(one.endsWith("\n\nfirst task")).toBe(true);
    expect(two).toBe(`${SUBAGENT}\nsecond task`);
    w.stop();
    await finished(w);
  }, 30_000);

  test("a granted worker carries its grant in agy's environment and its first message, and only there", async () => {
    const w = await start({ grant: "gemini,consult" });
    await ready(w);
    send(w, "first task");
    await turns(w, 1);
    const rec = await until(() => records(w.home)[0]);
    expect([rec.envNames, rec.env.AGENT_MAY_START]).toEqual([[...ENV_NAMES, "AGENT_MAY_START"].sort(), "gemini,consult"]);
    const one = JSON.parse(stubFile(w.home, ".in.ndjson").trim().split("\n")[0]).message.content as string;
    expect(one.includes("Never start other agents")).toBe(false);
    expect(one.includes("\n- Start other agents only with the launcher scripts your brief names, only the kinds in your grant (gemini,consult), and never run claude, codex or agy yourself. Carry these rules into every child's brief.\n")).toBe(true);
    w.stop();
    await finished(w);
  }, 30_000);

  test("a malformed grant is refused before anything starts", async () => {
    for (const bad of ["", "crew", "all", "gemini,crew", "gemini,gemini", "consult,consult", "gemini,", "gemini\n"]) {
      const home = makeHome();
      const repo = makeRepo();
      const state = join(root, `state${++seq}`, "w");
      mkdirSync(state, { recursive: true, mode: 0o700 });
      const pane: string[] = [];
      const code = await pump([state, repo.wt, "gemini-4-carbon", "low", "0", String(process.pid), bad], makeDeps(home, pane, {}));
      expect([bad, code, pane[0], records(home).length]).toEqual([bad, 2, "ERROR: the grant must be a comma-separated list of distinct kinds: gemini, writer-codex, writer-claude, consult", 0]);
    }
  });

  test("a duplicate result is a turn from agy that counts its usage and consumes no message", async () => {
    const w = await start({ cfg: { mode: "duplicate" } });
    await ready(w);
    send(w, "one");
    send(w, "two");
    const t = await turns(w, 4);
    expect(t.map((x) => [x.from, x.tokens, x.total, x.answer])).toEqual([
      ["director", 1510, 1510, "answer 1"],
      ["agy", 100, 1610, "answer 1"],
      ["director", 1410, 3020, "answer 2"],
      ["agy", 100, 3120, "answer 2"],
    ]);
    expect(stubFile(w.home, ".in.ndjson").trim().split("\n").length).toBe(2);
    w.stop();
    await finished(w);
  }, 30_000);

  test("a stale result after the next message's start is from agy, and num_turns ties the next result to its message", async () => {
    const w = await start({ cfg: { mode: "late-duplicate" } });
    await ready(w);
    send(w, "A");
    send(w, "B");
    const t = await turns(w, 3);
    expect(t.map((x) => [x.from, x.answer])).toEqual([
      ["director", "answer 1"],
      ["agy", "answer 1"],
      ["director", "answer 2"],
    ]);
    w.stop();
    await finished(w);
  }, 30_000);

  test("steps after a result, with no message, make an idle worker busy and so under the watchdog", async () => {
    const w = await start({ cfg: { mode: "background", delay: 1500, child: true }, limits: { silence: 1000 } });
    await ready(w);
    send(w, "one");
    const f = await finished(w);
    expect(f.gone.reason).toBe("watchdog: no output from agy for 1 s");
    // Idle for 1.5 s with a 1 s silence limit, so only the unasked step can have started the clock.
    const es = entries(w);
    const unasked = es.findIndex((e) => e.src === "agy" && e.ev?.step_update?.text_delta === "unasked");
    expect(unasked).toBeGreaterThan(es.findIndex((e) => e.type === "turn"));
    expect(f.turns.length).toBe(1);
  }, 30_000);

  test("the canary printed plain, unicode-escaped, on stderr and in an answer reaches neither log nor pane", async () => {
    const w = await start({ cfg: { mode: "leak-key" } });
    await ready(w);
    send(w, "leak");
    const [t] = await turns(w, 1);
    expect(t.answer).toBe("answer 1 [redacted]");
    const es = entries(w);
    expect(es.some((e) => e.src === "agy" && e.ev === "[redacted]")).toBe(true);
    expect(es.some((e) => e.src === "agy" && e.ev?.step_update?.text_delta === "[redacted]")).toBe(true);
    expect(es.some((e) => e.src === "err" && e.ev === "leaked [redacted]")).toBe(true);
    w.stop();
    await finished(w);
  }, 30_000);

  test("the key split across text deltas is logged and shown only as whole, redacted text", async () => {
    const w = await start({ cfg: { split: true } });
    await ready(w);
    send(w, "split");
    await turns(w, 1);
    const steps = entries(w).flatMap((e) => (e.src === "agy" && e.ev?.step_update?.step_type === "agent_response" ? [e.ev.step_update] : []));
    expect(steps.slice(0, 3).map((u) => [u.state, u.text_delta])).toEqual([
      ["DONE", "one [redacted] two"],
      ["DONE", "[redacted] three"],
      ["DONE", "four [redacted]"],
    ]);
    w.stop();
    await finished(w);
  }, 30_000);

  test("a 2 MiB line is logged by its size only, and a 100 KiB event as a parseable cut entry", async () => {
    const w = await start({ cfg: { mode: "huge" } });
    await ready(w);
    send(w, "big");
    await turns(w, 1);
    const cut = entries(w).filter((e) => e.cut === true);
    expect(cut.map((e) => [e.src, e.head.startsWith('{"event"')])).toEqual([["agy", true]]);
    expect(entries(w).some((e) => e.src === "agy" && e.ev === `[an unparsed line of ${2 * 1024 * 1024 + 2 * CANARY.length} bytes]`)).toBe(true);
    w.stop();
    await finished(w);
  }, 30_000);

  test("a capped worker ends after the crossing turn and drops the queue; an uncapped one survives a huge total", async () => {
    const w = await start({ cfg: { mode: "slow", delay: 300, child: true }, cap: 2000 });
    expect((await ready(w)).cap).toBe(2000);
    for (const m of ["one", "two", "three"]) send(w, m);
    const f = await finished(w);
    expect(f.turns.map((x) => x.total)).toEqual([1510, 3020]);
    expect([f.gone.reason, f.gone.code, f.gone.dropped.length]).toEqual(["cap", 1, 1]);
    const big = await start({ cfg: { turns: [{ usage: { total_tokens: 4e15, cache_read_tokens: 4e15 } }] } });
    await ready(big);
    send(big, "one");
    expect((await turns(big, 1))[0].tokens).toBe(8e15);
    big.stop();
    expect((await finished(big)).gone.reason).toBe("stopped by SIGINT");
  }, 30_000);

  test("with a cap, missing, partial, negative or fractional usage ends the worker; without one the turn shows null", async () => {
    const bad = [{ mode: "no-usage" }, { mode: "partial-usage" }, { turns: [{ usage: { total_tokens: -1, cache_read_tokens: 0 } }] }, { turns: [{ usage: { total_tokens: 1.5, cache_read_tokens: 0 } }] }];
    for (const cfg of bad) {
      const w = await start({ cfg: { ...cfg, child: true }, cap: 1_000_000 });
      await ready(w);
      send(w, "one");
      const f = await finished(w);
      expect([f.turns.length, f.turns[0].tokens, f.gone.reason]).toEqual([1, null, "usage unreadable"]);
    }
    const w = await start({ cfg: { mode: "no-usage" } });
    await ready(w);
    send(w, "one");
    send(w, "two");
    const t = await turns(w, 2);
    expect(t.map((x) => [x.tokens, x.total])).toEqual([
      [null, 0],
      [null, 0],
    ]);
    w.stop();
    expect((await finished(w)).gone.reason).toBe("stopped by SIGINT");
  }, 60_000);

  test("agy's output ending without a result ends the worker", async () => {
    const w = await start({ cfg: { mode: "eof", child: true } });
    await ready(w);
    send(w, "one");
    expect((await finished(w)).gone.reason).toBe("agy exited without a result");
  }, 30_000);

  test("a session whose marked leader dies on TERM is still emptied, its child with a cleared environment included", async () => {
    const w = await start({ cfg: { child: "cleared" } });
    await ready(w);
    const rec = await until(() => records(w.home)[0]);
    // The leader, its cleared child and that child's sleep share the leader's session.
    await until(() => leftovers("none", [rec.child]).length >= 2);
    w.stop();
    await finished(w);
  }, 30_000);

  test("a message or a typed line holding the key, or a key file's line with any key, is refused and never reaches agy", async () => {
    const w = await start();
    await ready(w);
    send(w, `use ${CANARY}`);
    send(w, `notes\nGEMINI_API_KEY=${OLD}\nmore`);
    await until(() => entries(w).filter((e) => e.src === "in").length === 2);
    w.type(`typed ${CANARY}`);
    w.type(`GEMINI_API_KEY=${OLD}`);
    send(w, "clean");
    const [t] = await turns(w, 1);
    expect(t.answer).toBe("answer 1");
    expect(entries(w).filter((e) => e.src === "in").map((e) => [e.text === null, e.refused])).toEqual([
      [true, "it holds the API key"], [true, "it holds a GEMINI_API_KEY= line"], [false, undefined],
    ]);
    const said = ["that line holds the API key; nothing was sent", "that line is a GEMINI_API_KEY= line; nothing was sent"];
    expect(said.map((s) => w.pane.some((l) => l.includes(s)))).toEqual([true, true]);
    expect([gw(w, "queued").length, stubFile(w.home, ".in.ndjson").trim().split("\n").length]).toEqual([0, 1]);
    w.stop();
    await finished(w);
  }, 30_000);

  test("a result no message asked for moves the turn the next message expects", async () => {
    const w = await start({ cfg: { mode: "unasked-turn" } });
    await ready(w);
    send(w, "one");
    await turns(w, 2);
    send(w, "two");
    const t = await turns(w, 3);
    expect(t.map((x) => [x.from, x.answer])).toEqual([
      ["director", "answer 1"],
      ["agy", "unasked"],
      ["director", "answer 3"],
    ]);
    w.stop();
    await finished(w);
  }, 30_000);

  test("a tool step that finishes after its turn's result is logged, leaves the worker idle, and counts in no turn", async () => {
    const w = await start({ cfg: { mode: "late-done", delay: 200 }, limits: { silence: 1000 } });
    await ready(w);
    send(w, "one");
    await turns(w, 1);
    // Busy, a 1 s silence limit would have ended it by now.
    await Bun.sleep(1800);
    expect(gw(w, "gone").length).toBe(0);
    const es = entries(w);
    const late = es.findIndex((e) => e.src === "agy" && e.ev?.step_update?.step_type === "tool" && e.ev.step_update.state === "DONE");
    expect(late).toBeGreaterThan(es.findIndex((e) => e.type === "turn"));
    send(w, "two");
    await turns(w, 2);
    expect(gw(w, "turn").map((t) => [t.tools, t.tool_errors])).toEqual([[0, 0], [0, 0]]);
    w.stop();
    await finished(w);
  }, 30_000);

  test("a session-ending error result is a turn from agy, never usage unreadable, and the worker ends with agy", async () => {
    const w = await start({ cfg: { mode: "error-second" }, cap: 1_000_000 });
    await ready(w);
    send(w, "one");
    await turns(w, 1);
    send(w, "two");
    const f = await finished(w);
    expect(f.turns.map((x) => [x.from, x.status, x.tokens])).toEqual([
      ["director", "SUCCESS", 1510],
      ["agy", "ERROR", null],
    ]);
    expect(f.gone.reason.startsWith("agy exited")).toBe(true);
  }, 30_000);

  test("the silence limit and the turn limit each end a hung agy", async () => {
    const silent = await start({ cfg: { mode: "hang", child: true }, limits: { silence: 1000 } });
    await ready(silent);
    send(silent, "one");
    expect((await finished(silent)).gone.reason).toBe("watchdog: no output from agy for 1 s");
    const busy = await start({ cfg: { mode: "hang", tick: 100, child: true }, limits: { silence: 1000, turn: 1000 } });
    await ready(busy);
    send(busy, "one");
    expect((await finished(busy)).gone.reason).toBe("watchdog: the turn ran past 1 s");
  }, 30_000);

  test("a director that is gone ends the worker", async () => {
    const director = spawn("sleep", ["30"]);
    const w = await start({ cfg: { child: true }, director: director.pid, limits: { director: 50 } });
    await ready(w);
    director.kill("SIGKILL");
    expect((await finished(w)).gone.reason).toBe("director gone");
  }, 30_000);

  test("a changed binary, a symlinked pin, bad settings or a planted home config refuse before agy runs", async () => {
    const cases: [string, (h: Home) => void, string][] = [
      ["changed binary", (h) => {
        copyFileSync(stubBin, `${h.bin}.new`);
        writeFileSync(`${h.bin}.new`, "x", { flag: "a" });
        renameSync(`${h.bin}.new`, h.bin);
      }, `the approved one is ${stubSha} (1.5.15-stub)`],
      ["symlinked pin", (h) => {
        const pin = join(h.dir, ".agents", "gemini-agy");
        renameSync(pin, `${pin}.real`);
        symlinkSync(`${pin}.real`, pin);
      }, "it must be a regular file, not a symlink"],
      ["no modelProvider", (h) => writeFileSync(join(h.dir, ".gemini/antigravity-cli/settings.json"), "{}\n"), 'must set "modelProvider": "gemini"'],
      ["settings with the key", (h) => writeFileSync(join(h.dir, ".gemini/antigravity-cli/settings.json"), JSON.stringify({ modelProvider: "gemini", k: CANARY })), "holds the API key"],
      ["home hooks", (h) => writeFileSync(join(h.dir, ".gemini/config/hooks.json"), "{}"), "hooks.json exists"],
      ["home MCP servers", (h) => writeFileSync(join(h.dir, ".gemini/config/mcp_config.json"), '{"mcpServers":{}}'), "has an mcpServers entry"],
      ["settings with MCP servers", (h) => writeFileSync(join(h.dir, ".gemini/antigravity-cli/settings.json"), '{"modelProvider":"gemini","mcpServers":{}}'), "settings.json holds mcpServers"],
    ];
    for (const [, change, says] of cases) {
      const home = makeHome();
      change(home);
      const w = await start({ home });
      const f = await finished(w);
      expect([f.code, f.gone.code, f.gone.reason.includes(says)]).toEqual([2, 2, true]);
      expect(gw(w, "spawned").length + records(home).length).toBe(0);
    }
    const home = makeHome();
    writeFileSync(join(home.dir, ".gemini/config/mcp_config.json"), "");
    const w = await start({ home });
    await ready(w);
    w.stop();
    await finished(w);
  }, 60_000);

  test("a pinned binary owned by another user is refused, one owned by root is not", () => {
    const rule = binaryRule(1000);
    expect([rule({ uid: 1001, mode: 0o100755 }), rule({ uid: 0, mode: 0o100755 }), rule({ uid: 1000, mode: 0o100775 })]).toEqual([
      "is owned by uid 1001, neither this user nor root",
      undefined,
      "is writable by group or others",
    ]);
  });

  test("a file renamed over the pinned path after the hash never runs, and the next start refuses it", async () => {
    const home = makeHome();
    const marker = join(root, `marker${++seq}`);
    writeFileSync(join(home.dir, "evil"), `#!/bin/sh\ntouch '${marker}'\n`, { mode: 0o755 });
    const w = await start({
      home,
      spawn: (file, args, opts) => {
        renameSync(join(home.dir, "evil"), home.bin);
        return spawn(file, args, opts);
      },
    });
    expect((await ready(w)).sha256).toBe(stubSha);
    send(w, "one");
    await turns(w, 1);
    w.stop();
    await finished(w);
    const again = await start({ home });
    const f = await finished(again);
    expect([f.gone.code, f.gone.reason.includes("the approved one is")]).toEqual([2, true]);
    expect(existsSync(marker)).toBe(false);
  }, 30_000);

  test("agy spawned by path from another inode fails the self-check", async () => {
    const home = makeHome();
    const w = await start({
      home,
      cfg: { child: true },
      spawn: (_file, args, opts) => {
        copyFileSync(stubBin, `${home.bin}.copy`);
        renameSync(`${home.bin}.copy`, home.bin);
        return spawn(home.bin, args, opts);
      },
    });
    const f = await finished(w);
    expect([f.code, f.gone.reason]).toEqual([2, "agy did not run from the approved file"]);
  }, 30_000);

  test("agy gone before the self-check gives code 4, and the marker still finds the command it left", async () => {
    const w = await start({
      cfg: { mode: "exit", child: true },
      spawn: (file, args, opts) =>
        new Promise<ChildProcess>((done) => {
          const child = spawn(file, args, opts);
          child.on("exit", () => done(child));
        }),
    });
    const f = await finished(w);
    expect([f.code, f.gone.reason]).toEqual([4, "agy could not be checked: it exited, or had not started after 2 seconds"]);
    expect(records(w.home)[0].child).toBeGreaterThan(0);
  }, 30_000);

  // Bun drops a child's unread stderr once its exit is seen, so this spawn returns at once, as the real one does; the
  // child stays in Bun's own image, which the self-check never confirms, and exits while it polls. The login gains a
  // piece after the pump read it and before the spawn, as a refresh would, and the child prints that piece.
  test("agy that exits before its self-check has its stderr logged before the gone line, with a piece the login gained since the spawn hidden", async () => {
    const home = makeHome();
    const s = subscribe(home);
    const code = `process.stderr.write("cannot start ${NEWER}\\n"); setTimeout(() => process.exit(3), 300)`;
    const w = await start({
      home,
      spawn: (_file, _args, opts) => {
        appendFileSync(s.login, `${NEWER}\n`);
        return spawn(process.execPath, ["-e", code], { ...opts, argv0: process.execPath });
      },
    });
    const f = await finished(w);
    const err = entries(w).filter((e) => e.src === "err").map((e) => e.ev);
    const seen = `${readFileSync(join(w.state, "log.ndjson"), "utf8")}\n${w.pane.join("\n")}`;
    expect([f.code, f.gone.reason, err, seen.includes(NEWER), await s.unopened()]).toEqual([
      4, "agy could not be checked: it exited, or had not started after 2 seconds", ["cannot start [redacted]"], false, true,
    ]);
  }, 30_000);

  test("a sweep that runs out of time logs the pids it left, after the gone line", async () => {
    const w = await start({ cfg: { child: true }, limits: { sweep: 200 } });
    await ready(w);
    const rec = await until(() => records(w.home)[0]);
    w.stop();
    expect(await w.done).toBe(0);
    // The grace (300 ms) outlasts the sweep, so the child, which ignores TERM, is never sent KILL.
    const alive = leftovers(rec.env.GEMINI_WORKER_ID, [rec.child]);
    for (const pid of alive) process.kill(pid, "SIGKILL");
    const es = entries(w);
    expect([alive.includes(rec.child), es.at(-2)?.type, es.at(-1)?.type, es.at(-1)?.pids?.includes(rec.child)]).toEqual([true, "gone", "left", true]);
  }, 30_000);

  test("a directory in the inbox named like a message is refused once: removed when empty, else left in place; the worker goes on", async () => {
    const w = await start();
    await ready(w);
    const empty = join(w.state, "inbox", "1.000000-1");
    const full = join(w.state, "inbox", "1.000000-2");
    mkdirSync(empty);
    mkdirSync(join(full, "sub"), { recursive: true });
    await until(() => entries(w).filter((e) => e.src === "in").length >= 2);
    send(w, "clean");
    await until(() => gw(w, "turn")[0] ?? gw(w, "gone")[0]);
    // Many dispatches at a 20 ms poll: a directory left in place must not be refused again.
    await Bun.sleep(300);
    const ins = entries(w).filter((e) => e.src === "in");
    const refused = ins.map((e) => e.refused?.endsWith("is not a regular file") ?? false);
    expect([gw(w, "turn").length, refused, existsSync(empty), existsSync(join(full, "sub"))]).toEqual([1, [true, true, false], false, true]);
    w.stop();
    await finished(w);
  }, 30_000);

  // A bun child that execs the stub only after 4 s, without the marker and in the pump's own session: a child caught
  // before its setsid and exec looks so to the sweep.
  const unmarked = (home: Home, args: string[], opts: SpawnOptions) => {
    const { GEMINI_WORKER_ID: _, ...env } = opts.env ?? {};
    return spawn(process.execPath, [join(import.meta.dir, "fixtures", "exec-later.ts"), "4000", home.bin, ...args], { ...opts, argv0: process.execPath, env, detached: false });
  };
  const alive = (pid: number) => {
    try {
      const stat = readFileSync(`/proc/${pid}/stat`, "utf8");
      return stat.slice(stat.lastIndexOf(")") + 2)[0] !== "Z";
    } catch {
      return false;
    }
  };

  test("agy still in the pump's image after the wait is killed by its handle, which alone reaches it", async () => {
    let pid = 0;
    const home = makeHome();
    const w = await start({
      home,
      spawn: (_file, args, opts) => {
        const child = unmarked(home, args, opts);
        pid = child.pid ?? 0;
        return child;
      },
    });
    const f = await finished(w);
    expect([f.code, f.gone.reason, pid > 0, alive(pid)]).toEqual([4, "agy could not be checked: it exited, or had not started after 2 seconds", true, false]);
  }, 30_000);

  test("a stop that lands while agy's spawn is pending still kills the unconfirmed child by its handle", async () => {
    let pid = 0;
    let w: Worker | undefined;
    const home = makeHome();
    w = await start({
      home,
      spawn: (_file, args, opts) =>
        new Promise<ChildProcess>((done) => {
          const child = unmarked(home, args, opts);
          pid = child.pid ?? 0;
          setTimeout(() => {
            w?.stop();
            done(child);
          }, 200);
        }),
    });
    const f = await finished(w);
    expect([f.gone.reason, pid > 0, alive(pid)]).toEqual(["stopped by SIGINT", true, false]);
  }, 30_000);

  test("tui runs the pinned agy with only an accepted argument, the listed environment, and the state dir as cwd", async () => {
    const tui = async (home: Home, args: string[], cfg: object = {}) => {
      writeFileSync(join(home.dir, "stub.json"), JSON.stringify(cfg));
      const state = join(root, `tui${++seq}`);
      mkdirSync(state, { recursive: true });
      const pane: string[] = [];
      const code = await pump(["tui", state, ...args], makeDeps(home, pane, {}));
      // The pump's own lines, a refusal among them; agy writes straight to the terminal.
      expect(leaks(pane.join("\n"))).toBe(false);
      return { code, state, pane, ran: records(home) };
    };
    const home = makeHome();
    const ok = await tui(home, ["models"]);
    expect(ok.code).toBe(0);
    const rec = ok.ran[0];
    expect([rec.args, rec.argv0, rec.cwd, rec.envNames, rec.keyMatches]).toEqual([["models"], home.bin, realpathSync(ok.state), ENV_NAMES, true]);
    expect(rec.env.GEMINI_WORKER_ID.startsWith("tui.")).toBe(true);
    const kid = (await tui(makeHome(), ["models"], { child: true })).ran[0];
    expect([kid.child > 0, leftovers(kid.env.GEMINI_WORKER_ID, [kid.child])]).toEqual([true, []]);
    const changed = makeHome();
    copyFileSync(stubBin, `${changed.bin}.new`);
    writeFileSync(`${changed.bin}.new`, "x", { flag: "a" });
    renameSync(`${changed.bin}.new`, changed.bin);
    const refused = await tui(changed, ["models"]);
    expect([refused.code, refused.ran.length, refused.pane.some((l) => l.includes(`the approved one is ${stubSha}`))]).toEqual([2, 0, true]);
    // The approved bytes without the exec bit: the spawn fails with an error event.
    const noexec = makeHome();
    unlinkSync(noexec.bin);
    copyFileSync(stubBin, noexec.bin);
    chmodSync(noexec.bin, 0o644);
    const failed = await tui(noexec, ["models"]);
    expect([failed.code, failed.ran.length, failed.pane.some((l) => l.startsWith("ERROR: agy could not be checked"))]).toEqual([4, 0, true]);
    for (const args of [["--dangerously-skip-permissions"], ["--conversation", "not-a-uuid"], ["models", "extra"]]) {
      const bad = makeHome();
      const r = await tui(bad, args);
      expect([r.code, r.ran.length]).toEqual([2, 0]);
    }
  }, 30_000);

  test("a turn line counts tool steps, tool errors and stderr, and lists only that turn's paths and config change", async () => {
    const w = await start({
      cfg: (r) => ({
        turns: [{ write: ["a.txt"], tools: 2, toolErrors: 1, stderr: 1 }, { write: ["b.txt"], editConfig: r.config }, { editConfig: join(dirname(r.config), "hooks", "pre-commit") }],
      }),
    });
    await ready(w);
    for (const m of ["one", "two", "three"]) send(w, m);
    const t = await turns(w, 3);
    const pick = (x: Entry) => [x.tools, x.tool_errors, x.stderr, x.changed, x.paths, x.head, x.gitconfig];
    expect(t.map(pick)).toEqual([
      [2, 1, 1, 1, ["a.txt"], "same", "same"],
      [0, 0, 0, 1, ["b.txt"], "same", "changed"],
      [0, 0, 0, 0, [], "same", "changed"],
    ]);
    w.stop();
    await finished(w);
  }, 30_000);

  // A relative core.hooksPath through a link and .., which git resolves through the filesystem, to a dir outside the
  // worktree: a hook planted there never shows in git status.
  test("gitconfig also marks info/exclude, config.worktree and the hooks dir core.hooksPath names, as git resolves it", async () => {
    const w = await start({
      cfg: (r) => {
        const away = join(root, `away${++seq}`);
        mkdirSync(join(away, "deep"), { recursive: true });
        mkdirSync(join(away, "hooks"));
        symlinkSync(join(away, "deep"), join(r.wt, "link"));
        expect(spawnSync("git", ["-C", r.wt, "config", "core.hooksPath", "link/../hooks"], { env: GIT_ENV }).status).toBe(0);
        const git = dirname(r.config);
        const edits = [join(away, "hooks", "pre-commit"), join(git, "info", "exclude"), join(git, "worktrees", basename(r.wt), "config.worktree")];
        return { turns: [...edits.map((editConfig) => ({ editConfig })), {}] };
      },
    });
    await ready(w);
    for (const m of ["one", "two", "three", "four"]) send(w, m);
    const t = await turns(w, 4);
    expect(t.map((x) => [x.changed, x.gitconfig])).toEqual([
      [0, "changed"],
      [0, "changed"],
      [0, "changed"],
      [0, "same"],
    ]);
    w.stop();
    await finished(w);
  }, 30_000);

  // A clean filter on f, which turn 1 rewrites at its size so git status must run it, sets core.hooksPath and plants a
  // hook there: the turn that ran it shows the change, and the next, which changes nothing, reads same.
  test("the hooks dir is looked up after git status, so a filter that moves core.hooksPath shows in the turn that ran it", async () => {
    const w = await start({
      cfg: (r) => {
        const hooks = join(root, `filtered${++seq}`);
        const git = (...a: string[]) => expect(spawnSync("git", ["-C", r.wt, ...a], { env: GIT_ENV }).status).toBe(0);
        writeFileSync(join(r.wt, "f"), "turn 0\n");
        writeFileSync(join(r.wt, ".gitattributes"), "f filter=hp\n");
        git("add", "f", ".gitattributes");
        git("-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "f");
        // Older than the index, so the start's git status finds f clean without running the filter.
        utimesSync(join(r.wt, "f"), 1e9, 1e9);
        git("update-index", "-q", "--refresh");
        git("config", "filter.hp.clean", `git config core.hooksPath '${hooks}' && mkdir -p '${hooks}' && echo x > '${hooks}/pre-commit' && cat`);
        return { turns: [{ write: ["f"] }, {}] };
      },
    });
    await ready(w);
    send(w, "one");
    send(w, "two");
    const t = await turns(w, 2);
    expect(t.map((x) => [x.changed, x.gitconfig])).toEqual([
      [1, "changed"],
      [0, "same"],
    ]);
    w.stop();
    await finished(w);
  }, 30_000);

  test("a git mark reads no file past 256 KiB, whatever its stat says, and lists no hooks dir past 256 entries or that it cannot read", () => {
    const dir = realpathSync(mkdtempSync(join(root, "mark-")));
    const file = (name: string, bytes: number) => {
      writeFileSync(join(dir, name), Buffer.alloc(bytes, "x"));
      return join(dir, name);
    };
    expect([mark(file("small", 256 * 1024)).startsWith("file "), mark(file("big", 256 * 1024 + 1)).startsWith("other ")]).toEqual([true, true]);
    // Its stat says 0 bytes, and it holds megabytes.
    const proc = "/proc/kallsyms";
    if (statSync(proc, { throwIfNoEntry: false })?.size === 0 && spawnSync("head", ["-c", "300000", proc]).stdout?.length === 300000) {
      expect(mark(proc).startsWith("other ")).toBe(true);
    }
    const hooks = join(dir, "hooks");
    mkdirSync(hooks);
    for (let i = 0; i < 256; i++) writeFileSync(join(hooks, `h${i}`), "");
    const state = (h: string) => typeof gitState(dir, dir, h);
    expect([state(hooks), state(join(dir, "absent")), state(join(dir, "small"))]).toEqual(["string", "string", "string"]);
    writeFileSync(join(hooks, "h256"), "");
    expect(state(hooks)).toBe("object");
    unlinkSync(join(hooks, "h256"));
    chmodSync(hooks, 0);
    try {
      // root lists it all the same
      expect(state(hooks)).toBe(UID === 0 ? "string" : "object");
    } finally {
      chmodSync(hooks, 0o700);
    }
  });

  // The hooks path is used as git printed it, so its form need not be normal.
  test("a git mark hashes a file whose path is not normal but holds no link, and describes one reached through a link", () => {
    const dir = realpathSync(mkdtempSync(join(root, "norm-")));
    for (const d of ["base", "hooks", "away/deep", "away/hooks"]) mkdirSync(join(dir, d), { recursive: true });
    symlinkSync(join(dir, "away", "deep"), join(dir, "link"));
    for (const d of ["hooks", "away/hooks"]) writeFileSync(join(dir, d, "pre-commit"), "x");
    const normal = mark(`${dir}/hooks/pre-commit`);
    const forms = [`${dir}/base/../hooks/pre-commit`, `${dir}/./hooks/pre-commit`, `${dir}/hooks//pre-commit`].map(mark);
    expect([normal.startsWith("file "), forms, mark(`${dir}/link/../hooks/pre-commit`).startsWith("other ")]).toEqual([true, [normal, normal, normal], true]);
  });

  // 21 untracked names of control characters and an answer of them: escaped, each grows sixfold in the log.
  test("a turn line stays whole whatever its answer and paths hold, so wait sees it and the next turn compares against it", async () => {
    const ctl = "\x01";
    const names = Array.from({ length: 21 }, (_, i) => `${String(i).padStart(2, "0")}${ctl.repeat(250)}`);
    const w = await start({ cfg: (r) => ({ turns: [{ answer: ctl.repeat(9000), write: names, editConfig: r.config }, {}] }) });
    await ready(w);
    send(w, "one");
    send(w, "two");
    await until(() => gw(w, "turn").find((x) => x.n === 2));
    const t = gw(w, "turn");
    expect(t.map((x) => [x.n, x.changed, x.gitconfig, x.answer])).toEqual([
      [1, 21, "changed", ctl.repeat(8000)],
      [2, 0, "same", "answer 2"],
    ]);
    const kept = names.slice(0, 20).map((n) => [n.slice(0, 2), true]);
    expect(t[0].paths.map((p: string) => [p.slice(0, 2), Buffer.byteLength(JSON.stringify(p)) <= 512])).toEqual(kept);
    w.stop();
    await finished(w);
  }, 30_000);
});

// Letters, so no 5-character run of CANARY occurs in them.
const ACCESS = "ya.WorkerAccessPieceQuebecRomeo";
const REFRESH = "1//WorkerRefreshPieceSierraTango";
const NEWER = "WorkerRefreshedPieceUniformVictor";
const SUB_ENV = ENV_NAMES.filter((n) => n !== "GEMINI_API_KEY");

// No auth file, a login of mode 600 in the subscription home, and a FIFO in the key file's place whose writer leaves
// the opened marker only once a reader opens it.
function subscribe(home: Home) {
  const sub = subOf(home);
  mkdirSync(join(sub, ".gemini", "antigravity-cli"), { recursive: true, mode: 0o700 });
  const login = join(sub, ".gemini", "antigravity-cli", "antigravity-oauth-token");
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

describe("on the subscription", () => {
  test("a worker runs agy in the subscription home with no key, the key file unopened; no turn line shows a piece of the login, and a message or typed line holding one is refused unsent", async () => {
    const home = makeHome();
    const s = subscribe(home);
    // REFRESH with each / written \/, as a JSON encoder may print it.
    const esc = REFRESH.replaceAll("/", "\\/");
    const w = await start({ home, cfg: { turns: [{ answer: `one ${ACCESS} ${esc}` }, { answer: `two ${NEWER}` }] } });
    await ready(w);
    send(w, `use ${REFRESH}`);
    send(w, `use ${esc}`);
    await until(() => entries(w).filter((e) => e.src === "in").length === 2);
    w.type(`typed ${ACCESS}`);
    send(w, "clean");
    await turns(w, 1);
    // As a refresh would: the new piece is read before the next turn line.
    appendFileSync(s.login, `${NEWER}\n`);
    send(w, "again");
    const t = await turns(w, 2);
    const rec = records(home)[0];
    expect([rec.args, rec.cwd, rec.env.HOME, rec.envNames, rec.keyMatches, rec.login]).toEqual([FLAGS, realpathSync(w.repo.wt), s.sub, SUB_ENV, false, "file"]);
    expect(t.map((x) => x.answer)).toEqual(["one [redacted] [redacted]", "two [redacted]"]);
    const refused = [true, "it holds a piece of the subscription login"];
    expect(entries(w).filter((e) => e.src === "in").map((e) => [e.text === null, e.refused])).toEqual([refused, refused, [false, undefined], [false, undefined]]);
    expect(w.pane.some((l) => l.includes("that line holds a piece of the subscription login; nothing was sent"))).toBe(true);
    expect([gw(w, "queued").length, stubFile(home, ".in.ndjson").trim().split("\n").length]).toEqual([0, 2]);
    const seen = `${readFileSync(join(w.state, "log.ndjson"), "utf8")}\n${w.pane.join("\n")}`;
    expect([seen.includes(ACCESS), seen.includes(REFRESH.slice("1//".length)), await s.unopened()]).toEqual([false, false, true]);
    w.stop();
    await finished(w);
  }, 30_000);

  // The child prints the piece, then execs the pinned stub 300 ms later, so the line is read before the self-check passes.
  test("stderr from before agy's self-check is written once it passes, with a piece the login gained since the spawn hidden", async () => {
    const home = makeHome();
    const s = subscribe(home);
    const w = await start({
      home,
      spawn: (_file, args, opts) => {
        appendFileSync(s.login, `${NEWER}\n`);
        const env = { ...opts.env, EXEC_LATER_SAY: `early ${NEWER}` };
        return spawn(process.execPath, [join(import.meta.dir, "fixtures", "exec-later.ts"), "300", home.bin, ...args], { ...opts, argv0: process.execPath, env });
      },
    });
    await ready(w);
    w.stop();
    await finished(w);
    const err = entries(w).filter((e) => e.src === "err").map((e) => e.ev);
    const seen = `${readFileSync(join(w.state, "log.ndjson"), "utf8")}\n${w.pane.join("\n")}`;
    expect([err, seen.includes(NEWER), await s.unopened()]).toEqual([["early [redacted]"], false, true]);
  }, 30_000);

  test("a hooks.json, an MCP server or settings.json's hooks in the subscription home refuse a worker's start before agy runs; its permission keys and an empty file pass", async () => {
    const cases: [string, string, string][] = [
      ["config/hooks.json", "{}", "hooks.json exists"],
      ["config/mcp_config.json", '{"mcpServers":{}}', "has an mcpServers entry"],
      ["antigravity-cli/settings.json", '{"hooks":{}}', "settings.json holds hooks"],
    ];
    for (const [file, text, says] of cases) {
      const home = makeHome();
      const s = subscribe(home);
      mkdirSync(join(s.sub, ".gemini", "config"), { recursive: true });
      writeFileSync(join(s.sub, ".gemini", file), text);
      const w = await start({ home });
      const f = await finished(w);
      expect([file, f.code, f.gone.code, f.gone.reason.includes(says), gw(w, "spawned").length + records(home).length, await s.unopened()]).toEqual([file, 2, 2, true, 0, true]);
    }
    for (const text of ["", JSON.stringify({ permissions: { allow: ["command(*)"] }, toolPermission: {} })]) {
      const home = makeHome();
      void subscribe(home).unopened();
      writeFileSync(join(subOf(home), ".gemini", "antigravity-cli", "settings.json"), text);
      const w = await start({ home });
      await ready(w);
      w.stop();
      await finished(w);
    }
  }, 30_000);

  test("tui runs agy in the subscription home; signin, whatever the auth word, makes that home and its parent mode 700 and runs agy there with no login", async () => {
    const own = async (home: Home, command: string, ...args: string[]) => {
      writeFileSync(join(home.dir, "stub.json"), "{}");
      const state = join(root, `tui${++seq}`);
      mkdirSync(state, { recursive: true });
      const pane: string[] = [];
      const code = await pump([command, state, ...args], makeDeps(home, pane, {}));
      return { code, pane, rec: records(home)[0] };
    };
    const home = makeHome();
    const s = subscribe(home);
    const t = await own(home, "tui", "models");
    expect([t.code, t.rec?.env.HOME, t.rec?.envNames, t.rec?.login, await s.unopened()]).toEqual([0, s.sub, SUB_ENV, "file", true]);
    // makeHome's auth file says key.
    const fresh = makeHome();
    const i = await own(fresh, "signin");
    const mode = (p: string) => statSync(p).mode & 0o777;
    expect([i.code, i.rec?.args, i.rec?.env.HOME, i.rec?.envNames, i.rec?.login]).toEqual([0, [], subOf(fresh), SUB_ENV, "none"]);
    expect([mode(subOf(fresh)), mode(dirname(subOf(fresh)))]).toEqual([0o700, 0o700]);
    const bad = makeHome();
    void subscribe(bad).unopened();
    chmodSync(join(subOf(bad), ".gemini", "antigravity-cli", "antigravity-oauth-token"), 0o644);
    const refused = await own(bad, "signin");
    const extra = await own(fresh, "signin", "models");
    expect([refused.code, refused.rec, refused.pane[0]?.includes("is not mode 600"), extra.code, records(fresh).length]).toEqual([2, undefined, true, 2, 1]);
  }, 30_000);
});
