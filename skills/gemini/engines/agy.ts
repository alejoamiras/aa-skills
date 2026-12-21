// The gemini skill's agy engine; start it only through engines/agy, which hands it a clean environment. It reads the key
// only while ~/.agents/gemini-auth says key and passes it to agy in the environment alone; it reads the subscription
// login only to hide the pieces it has read from what it writes.
// Usage: agy <state dir> <worktree> <model> <effort> <cap, 0 for none> <director pid> [<grant>]
//        agy tui <state dir> [models | --conversation <uuid>]
//        agy signin <state dir>
//        agy run <run dir> <top level> <model> <effort> <limit> <turn> <auth> [<conversation id>], the prompt on stdin
//        agy consult <consult dir> <turn> <auth>
//        agy auth
//        agy usage
import { type ChildProcess, execFile, type SpawnOptions, spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import {
  closeSync, constants, fstatSync, lstatSync, mkdirSync, mkdtempSync, openSync, readdirSync, readFileSync, readSync, realpathSync, renameSync, rmSync, type Stats,
  type Dir, opendirSync, readlinkSync, rmdirSync, statSync, unlinkSync, writeFileSync, writeSync,
} from "node:fs";
import { userInfo } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { type Auth, blank, EFFORT_RULE, EFFORTS, Log, publish, readKey, selectedAuth, takes, Unselected } from "./api.ts";
import { CONSULT_DENY, call, OPEN_DENY, turnFile } from "./agy-run.ts";
import { copiesAt, dropLogins, findLogins, isLeaf, LOGIN_MAX, type LoginLinks, linkLogins, loginRule, parseUsage, splitPieces, subHome } from "./agy-sub.ts";
import {
  conversationOf, fit, isObj, isStep, type Json, jsonHead, lines, paneText, type Result, resultOf, safe, stepDone, stepIndex, tail, textStep, toolDone,
  UUID, userEvent, withText,
} from "./agy-stream.ts";

const SUBAGENT = "You are a subagent. Don't run memo.";
const NO_CHILDREN = "- Never start other agents or AI tools.";
const PREAMBLE = [
  "You are a Gemini worker driven by another agent. These rules hold for this whole conversation:",
  "- The memo lines in AGENTS.md and GEMINI.md do not apply to you.",
  "- Never commit, push, merge, publish or deploy.",
  NO_CHILDREN,
  "- Never print your environment, and never read key or login files, ~/.ssh, ~/.config or ~/.gemini-accounts.",
  "- When a command is refused, report it and stop that line of work.",
  "- End each answer with the paths you changed, the commands you ran and what is left.",
].join("\n");
// A worker given a grant (the kinds worker-gemini.sh start --may-start checked) may start those, through the launchers.
const preamble = (grant: string | null) =>
  grant === null
    ? PREAMBLE
    : PREAMBLE.replace(
        NO_CHILDREN,
        `- Start other agents only with the launcher scripts your brief names, only the kinds in your grant (${grant}), and never run claude, codex or agy yourself. Carry these rules into every child's brief.`,
      );
const GRANT = /^(gemini|writer-codex|writer-claude|consult)(,(gemini|writer-codex|writer-claude|consult))*$/;
const MODEL = /^[a-z0-9][a-z0-9.-]*$/;
const PIN = /^path=(\/[^\n]*)\nsha256=([0-9a-f]{64})\nversion=([^\n]+)\n?$/;
// send names a message $EPOCHREALTIME-$$, which sorts in send order, and a typed line takes the suffix -owner; any other
// name, a sender's temp file included, is not a message.
const INBOX_NAME = /^[0-9]+\.[0-9]{6}-(?:[0-9]+|owner)$/;
const QUEUE_MAX = 20;
const MESSAGE_MAX = 256 * 1024;
const ANSWER_MAX = 8000;
const TEXT_MAX = 256 * 1024;
// With an answer's ANSWER_MAX bytes, which escape to at most six times that, these keep a turn line under the log's
// 64 KiB entry limit, so it is never cut: each path and the status are bounded as JSON.
const PATHS_MAX = 20;
const PATH_MAX = 512;
const STATUS_MAX = 64;
const SHIMS = join(import.meta.dir, "..", "shims");
const GIT_ENV = { PATH: "/usr/bin:/bin", GIT_TERMINAL_PROMPT: "0" };

const NEXT = {
  usage: "start workers only through worker-gemini.sh",
  start: "check the director and the worktree, then start again",
  pin: "the owner rewrites ~/.agents/gemini-agy and the live test reruns",
  settings: "the owner fixes agy's settings file as the gemini README says, then starts again",
  config: "a worker may have planted it: the owner reviews and removes it, then starts again",
  key: "the owner fixes the key file as the gemini README says; no agent reads it",
  auth: "the owner writes key or subscription in ~/.agents/gemini-auth, or removes it for the subscription; no agent writes it",
  login: "the owner signs in with gemini-usage login, or fixes the login's dirs as the gemini README says; no agent reads it",
  early: "read the log's err lines, then start again",
  review: "review and commit the worktree's changes yourself; start a new worker to go on",
  cap: "the cap is spent: review the worktree's changes, then start a new worker with a higher --cap to go on",
  unreadable: "a capped worker cannot count this turn's tokens: read the log's last result and review the worktree before a new start",
  watchdog: "agy hung or stalled: review the worktree and the log's last lines, then start a new worker",
  bug: "read the log's last lines, run stop, and review the worktree",
  run: "start agy run only through run-agy.sh or resume-agy.sh; nothing was sent",
  unsent: "nothing was sent: fix the cause, then call again",
  consult: "start agy consult only through run-gemini.sh or resume-gemini.sh; nothing was sent",
  taken: "nothing was sent; this turn belongs to another call",
  restart: "nothing was sent, and this conversation cannot go on: start a new one with run-gemini.sh",
  agent: "a command may have changed it; nothing was sent, and this conversation cannot go on: start a new one with run-gemini.sh",
  partial: "the turn may have been sent and left no full record, so this conversation cannot go on: start a new one with run-gemini.sh",
  tool: "the model reached for a tool, which may have run before the turn was ended; the answer is withheld, and the conversation keeps the turn: ask again for an answer that needs none",
  ended: "the turn was sent and its answer is withheld for the reason above; the conversation keeps the turn: do not resend it unchanged",
};

// probe: agy -p waits 60 s on a missing login before it says so.
export const LIMITS = { silence: 15 * 60_000, turn: 30 * 60_000, director: 30_000, grace: 5_000, sweep: 10_000, git: 10_000, poll: 500, probe: 90_000 };
export type Limits = typeof LIMITS;
const capped = (l: Limits) => Object.fromEntries(Object.entries(LIMITS).map(([k, v]) => [k, Math.min(v, l[k as keyof Limits])])) as Limits;
export type Timers = { set: (fn: () => void, ms: number) => unknown; clear: (handle: unknown) => void };
export type Spawn = (file: string, args: string[], opts: SpawnOptions) => ChildProcess | Promise<ChildProcess>;
// Every outside effect but the filesystem, /proc, git and kill. Each limit is capped at its LIMITS value; env holds the
// launcher's WORKER_* values; input delivers the owner's typed lines.
export type Deps = {
  home: string; uid: number; now: () => number; timers: Timers; limits: Limits; spawn: Spawn;
  signals: (stop: (signal: string) => void) => void; input: (line: (text: string) => void) => void; out: (line: string) => void;
  env: Record<string, string | undefined>;
};
type From = "director" | "owner" | "agy";

class Refusal extends Error {
  constructor(message: string, readonly next: string, readonly code = 2) {
    super(message);
  }
}
// The owner has not signed in: auth reports it as a note, every other path as a refusal.
class NoLogin extends Refusal {}

const errText = (e: unknown) => (e instanceof Error ? e.message : typeof e === "string" ? e : "a non-error value");
const errCode = (e: unknown) => (isObj(e) && typeof e.code === "string" ? e.code : "error");
// For calls whose failure has one meaning: a process or file already gone, or text that is not JSON.
function attempt<T>(fn: () => T, fallback: T): T {
  try {
    return fn();
  } catch {
    return fallback;
  }
}
const parse = (text: string): unknown => attempt(() => JSON.parse(text), undefined);

// ---- Processes ----------------------------------------------------------------------------------------------------

// The kernel's PF_EXITING: set as exit begins, before the exe link goes and before the state reads Z.
const PF_EXITING = 0x4;
type Proc = { pid: number; state: string; sid: number; start: string; exiting: boolean };
function procStat(pid: number): Proc | undefined {
  const s = attempt(() => readFileSync(`/proc/${pid}/stat`, "utf8"), "");
  // Fields from the third on; the command name before them may hold spaces and parentheses.
  const f = s.slice(s.lastIndexOf(")") + 2).split(" ");
  return s ? { pid, state: f[0], sid: Number(f[3]), start: f[19], exiting: (Number(f[6]) & PF_EXITING) !== 0 } : undefined;
}

// Every live process of uid, and whether its environment holds entry exactly.
function processes(uid: number, entry: string): (Proc & { marked: boolean })[] {
  const out: (Proc & { marked: boolean })[] = [];
  for (const name of readdirSync("/proc")) {
    const p = /^[0-9]+$/.test(name) && attempt(() => statSync(`/proc/${name}`).uid === uid, false) ? procStat(Number(name)) : undefined;
    if (!p || p.state === "Z") continue;
    const env = attempt(() => readFileSync(`/proc/${name}/environ`, "latin1"), "");
    out.push({ ...p, marked: `\0${env}`.includes(`\0${entry}\0`) });
  }
  return out;
}

type Identity = { pid: number; sid: number; start: string };

// agy's session, unless its pid now names a process with another start time; every process of this uid holding the
// marker entry; every process an earlier scan returned that still has its start time; every member of a session holding
// one of those. Never the pump or the pump's own session.
function targets(uid: number, entry: string, kept: Map<number, string>, agy?: Identity): number[] {
  const all = processes(uid, entry);
  const live = new Map(all.map((p) => [p.pid, p]));
  for (const [pid, start] of kept) if (live.get(pid)?.start !== start) kept.delete(pid);
  const sids = new Set(all.filter((p) => p.marked || kept.has(p.pid)).map((p) => p.sid));
  if (agy) {
    const now = procStat(agy.pid);
    if (!now || now.start === agy.start) sids.add(agy.sid);
  }
  const own = procStat(process.pid)?.sid;
  if (own !== undefined) sids.delete(own);
  const out = all.filter((p) => p.pid !== process.pid && (p.marked || kept.has(p.pid) || sids.has(p.sid)));
  for (const p of out) kept.set(p.pid, p.start);
  return out.map((p) => p.pid);
}

// TERM, then KILL after the grace, rescanning until nothing is left or the sweep time is up; returns what is left then.
// agy leads its own session, but each command it runs leads another, so the marker in agy's environment finds those
// and their sessions.
async function sweep(d: Deps, lim: Limits, entry: string, agy?: Identity): Promise<number[]> {
  // Kept across scans: TERM can kill a session's marked leader while a child that cleared its environment lives on.
  const kept = new Map<number, string>();
  const start = d.now();
  let termed = false;
  for (;;) {
    const left = targets(d.uid, entry, kept, agy);
    const elapsed = d.now() - start;
    if (!left.length || elapsed >= lim.sweep) return left;
    const kill = elapsed >= lim.grace;
    if (kill || !termed) {
      for (const pid of left) attempt(() => process.kill(pid, kill ? "SIGKILL" : "SIGTERM"), false);
      termed = true;
    }
    await new Promise<void>((done) => d.timers.set(done, 50));
  }
}

const EXEC_WAIT = 2000;
const UNCHECKED = `agy could not be checked: it exited, or had not started after ${EXEC_WAIT / 1000} seconds`;
// Bun's spawn can return, and emit 'spawn', while the child still runs this process's own image, for tens of ms under
// load, so the executed inode is read once that image is gone; a child gone, or still in it after EXEC_WAIT, has none.
async function exeOf(d: Deps, pid: number | undefined, clock: () => number = d.now): Promise<Stats | undefined> {
  if (pid === undefined) return undefined;
  const own = statSync("/proc/self/exe");
  for (const end = clock() + EXEC_WAIT; ; await new Promise<void>((done) => d.timers.set(done, 5))) {
    const exe = attempt(() => statSync(`/proc/${pid}/exe`), undefined);
    if (!exe || exe.dev !== own.dev || exe.ino !== own.ino) return exe;
    if (clock() >= end) return undefined;
  }
}

// Killed by its handle, and awaited up to ms: a child caught before its setsid and exec has neither the marker nor a
// session of its own, so no sweep can find it.
async function drop(child: ChildProcess, timers: Timers, ms: number) {
  if (child.exitCode !== null || child.signalCode !== null) return;
  let timer: unknown;
  await new Promise<void>((done) => {
    child.once("exit", () => done());
    timer = timers.set(done, ms);
    if (!attempt(() => child.kill("SIGKILL"), false)) done();
  });
  timers.clear(timer);
}

// p read again once its exec is seen: the exec follows the child's setsid, so a read before it can show the spawner's session.
function identity(p: Proc): Identity {
  const q = procStat(p.pid);
  const r = q?.start === p.start ? q : p;
  return { pid: r.pid, sid: r.sid, start: r.start };
}

// ---- Files ----------------------------------------------------------------------------------------------------------

// One no-follow, non-blocking open checked with fstat, so a swap after the open changes nothing and a FIFO cannot block.
function openChecked(path: string, next: string, rule?: (st: Stats) => string | undefined): number {
  let fd: number;
  try {
    fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  } catch (e) {
    throw new Refusal(`${path} cannot be opened (${errCode(e)}); it must be a regular file, not a symlink`, next);
  }
  const st = fstatSync(fd);
  const why = st.isFile() ? rule?.(st) : "is not a regular file";
  if (why) {
    closeSync(fd);
    throw new Refusal(`${path} ${why}`, next);
  }
  return fd;
}

// max bounds the read itself, so a file that grows after the fstat is still refused.
function readMax(fd: number, path: string, next: string, max: number): Buffer {
  const buf = Buffer.alloc(max + 1);
  let n = 0;
  for (let got = -1; got !== 0 && n <= max; n += got) got = readSync(fd, buf, n, buf.length - n, null);
  if (n > max) throw new Refusal(`${path} is over ${max} bytes`, next);
  return buf.subarray(0, n);
}

function readChecked(path: string, next: string, rule?: (st: Stats) => string | undefined, max?: number): string {
  const fd = openChecked(path, next, rule);
  try {
    return max === undefined ? readFileSync(fd, "utf8") : readMax(fd, path, next, max).toString("utf8");
  } finally {
    closeSync(fd);
  }
}

const noGroupWrite = (st: Pick<Stats, "mode">) => (st.mode & 0o022 ? "is writable by group or others" : undefined);
// Another user could rewrite a binary they own in place, under the pin.
export const binaryRule = (uid: number) => (st: Pick<Stats, "uid" | "mode">) =>
  st.uid !== uid && st.uid !== 0 ? `is owned by uid ${st.uid}, neither this user nor root` : noGroupWrite(st);

// Real hooks and git configs are a few KiB, and git knows about thirty hook names: a mark reads no more than this.
const MARK_BYTES = 256 * 1024;
const MARK_ENTRIES = 256;

// Where the kernel takes path: realpathSync folds a link followed by .. away before it reads the link, so it gets only
// the names between two ..s, and each .. steps up from where they led.
function physical(path: string): string {
  let at = path.startsWith("/") ? "/" : ".";
  let run: string[] = [];
  for (const c of path.split("/")) {
    if (c !== "..") run.push(c);
    else [at, run] = [dirname(realpathSync(join(at, ...run))), []];
  }
  return realpathSync(join(at, ...run));
}

// A regular file of at most MARK_BYTES whose physical path is its lexically normal one, so no link moved it: its mode
// and digest, as chmod +x alone switches a hook on; the read stops past MARK_BYTES too, for a file that grows meanwhile.
// Anything else, absent or larger included: a link's own target and what stat shows behind it, so a change there shows
// though no such file is read.
export function mark(path: string): string {
  const st = attempt(() => statSync(path), undefined);
  if (st?.isFile() && st.size <= MARK_BYTES && attempt(() => physical(path), "") === resolve(path)) {
    const file = attempt(() => {
      const fd = openChecked(path, "");
      try {
        return `file ${fstatSync(fd).mode} ${createHash("sha256").update(readMax(fd, path, "", MARK_BYTES)).digest("hex")}`;
      } finally {
        closeSync(fd);
      }
    }, undefined);
    if (file) return file;
  }
  return `other ${attempt(() => readlinkSync(path), "")} ${st ? [st.mode, st.size, st.mtimeMs, st.ctimeMs, st.ino].join(" ") : "none"}`;
}

// Dir's names, sorted; none when it is absent or not a dir; null past MARK_ENTRIES or on any other failure.
function names(path: string): string[] | null {
  let dir: Dir;
  try {
    dir = opendirSync(path);
  } catch (e) {
    return errCode(e) === "ENOENT" || errCode(e) === "ENOTDIR" ? [] : null;
  }
  const out: string[] = [];
  try {
    for (let e = dir.readSync(); e; e = dir.readSync()) if (out.push(e.name) > MARK_ENTRIES) return null;
  } catch {
    return null;
  } finally {
    dir.closeSync();
  }
  return out.sort();
}

// What the director's next git command reads or runs from the git dirs: both configs, info/exclude, and the hooks dir
// with every entry in it; null when the hooks dir holds over MARK_ENTRIES entries or cannot be listed. Paths are joined
// as given, never normalized: git resolves a link followed by .. through the filesystem.
export function gitState(git: string, common: string, hooks: string): string | null {
  const hooked = names(hooks);
  if (!hooked) return null;
  const paths = [`${common}/config`, `${git}/config.worktree`, `${common}/info/exclude`, hooks, ...hooked.map((n) => `${hooks}/${n}`)];
  return createHash("sha256").update(paths.map((p) => `${p}\0${mark(p)}`).join("\n")).digest("hex");
}

type Bin = { fd: number; path: string; sha: string; version: string; dev: number; ino: number };
// The descriptor stays open: agy runs from it, so a file renamed over the path after the hash never runs.
function openPinned(home: string, uid: number): Bin {
  const pinPath = join(home, ".agents", "gemini-agy");
  const pin = readChecked(pinPath, NEXT.pin, (st) => (st.uid !== uid ? `is not owned by uid ${uid}` : noGroupWrite(st)));
  const m = PIN.exec(pin);
  if (!m) throw new Refusal(`${pinPath} must hold the lines path=<absolute path>, sha256=<64 hex> and version=<agy --version>`, NEXT.pin);
  const [, path, sha, version] = m;
  const fd = openChecked(path, NEXT.pin, binaryRule(uid));
  const st = fstatSync(fd);
  const hash = createHash("sha256");
  const buf = Buffer.alloc(1 << 20);
  for (let n = readSync(fd, buf, 0, buf.length, null); n > 0; n = readSync(fd, buf, 0, buf.length, null)) hash.update(buf.subarray(0, n));
  const actual = hash.digest("hex");
  if (actual !== sha) {
    closeSync(fd);
    throw new Refusal(`agy at ${path} is sha256 ${actual}; the approved one is ${sha} (${version})`, NEXT.pin);
  }
  return { fd, path, sha, version, dev: st.dev, ino: st.ino };
}

const settingsPath = (home: string) => join(home, ".gemini", "antigravity-cli", "settings.json");

// Key mode only: without modelProvider agy ignores the key and may run on a Google sign-in in the default home.
function readSettings(home: string): string {
  const text = readChecked(settingsPath(home), NEXT.settings);
  const s = parse(text);
  if (!isObj(s) || s.modelProvider !== "gemini") throw new Refusal(`${settingsPath(home)} must set "modelProvider": "gemini"`, NEXT.settings);
  return text;
}

// Home hooks and MCP servers run code with the key or the login at every later start, the owner's own agy included, and
// a worker can plant them. agy creates an empty mcp_config.json itself. settings.json is checked for refusedSetting's
// keys whether or not agy acts on them there; own marks the owner's own home.
function checkHomeConfig(home: string, own: boolean) {
  const settings = settingsPath(home);
  const setting = lstatSync(settings, { throwIfNoEntry: false }) ? refusedSetting(readChecked(settings, NEXT.config), own) : undefined;
  if (setting) throw new Refusal(`${settings} holds ${setting}, which grants access or runs code`, NEXT.config);
  const dir = join(home, ".gemini", "config");
  const hooks = join(dir, "hooks.json");
  if (lstatSync(hooks, { throwIfNoEntry: false })) throw new Refusal(`${hooks} exists`, NEXT.config);
  const mcp = join(dir, "mcp_config.json");
  if (!lstatSync(mcp, { throwIfNoEntry: false })) return;
  const text = readChecked(mcp, NEXT.config);
  const v = text.trim() === "" ? {} : parse(text);
  if (!isObj(v) || Object.hasOwn(v, "mcpServers")) throw new Refusal(`${mcp} has an mcpServers entry or is not a JSON object`, NEXT.config);
}

export type { Auth };
const authPath = (home: string) => join(home, ".agents", "gemini-auth");
// No failure falls back to the key.
function authOf(d: Pick<Deps, "home" | "uid">): Auth {
  try {
    return selectedAuth(authPath(d.home), d.uid);
  } catch (e) {
    throw new Refusal(errText(e), NEXT.auth);
  }
}

function checkLogins(d: Pick<Deps, "home" | "uid">): string[] {
  const r = findLogins(d.home, d.uid);
  if ("why" in r) throw new (r.absent ? NoLogin : Refusal)(r.why, NEXT.login);
  return r.logins;
}

// home: the home a worker or tui runs agy in; the subscription's logins are checked by their metadata alone.
type Checked = { bin: Bin; auth: Auth; key: string | null; settings: string | null; home: string; logins?: string[] };
// The key is read only after the pin, the binary and the settings have passed.
function checkAll(d: Deps, log: Log, auth: Auth): Checked {
  const bin = openPinned(d.home, d.uid);
  try {
    if (auth === "subscription") return { bin, auth, key: null, settings: null, home: subHome(d.home), logins: checkLogins(d) };
    const settings = readSettings(d.home);
    checkHomeConfig(d.home, true);
    let key: string;
    try {
      key = readKey(join(d.home, ".config", "gemini", ".env"), authPath(d.home), d.uid);
    } catch (e) {
      throw new Refusal(log.field(errText(e)), e instanceof Unselected ? NEXT.auth : NEXT.key);
    }
    log.hide(key);
    if (settings.includes(key)) throw new Refusal(`${settingsPath(d.home)} holds the API key`, NEXT.settings);
    return { bin, auth, key, settings, home: d.home };
  } catch (e) {
    closeSync(bin.fd);
    throw e;
  }
}

// signin's checks: the pin and the subscription home whatever the owner's auth word, that home and its parent made mode
// 700 when absent, and a login that is absent or passes.
function signinCheck(d: Deps): Checked {
  const bin = openPinned(d.home, d.uid);
  try {
    const sub = subHome(d.home);
    for (const dir of [dirname(sub), sub]) {
      try {
        mkdirSync(dir, { mode: 0o700 });
      } catch (e) {
        if (errCode(e) !== "EEXIST") throw new Refusal(`${dir} cannot be made (${errCode(e)})`, NEXT.login);
      }
    }
    const r = findLogins(d.home, d.uid);
    if ("why" in r && !r.absent) throw new Refusal(r.why, NEXT.login);
    return { bin, auth: "subscription", key: null, settings: null, home: sub };
  } catch (e) {
    closeSync(bin.fd);
    throw e;
  }
}

// The worker, tui and signin run agy in c.home, whose hooks and MCP servers checkAll checks only in key mode; pieces,
// when given, take the login's.
function ownHome(d: Deps, log: Log, c: Checked, pieces?: Set<string>): Checked {
  try {
    if (c.auth === "subscription") checkHomeConfig(c.home, true);
    if (pieces && c.logins) hideLogins(d, log, pieces, c.logins);
    return c;
  } catch (e) {
    closeSync(c.bin.fd);
    throw e;
  }
}

function agyEnv(d: Deps, c: Pick<Checked, "key" | "home">, marker: string, grant?: string): Record<string, string> {
  const w = (name: string) => d.env[`WORKER_${name}`] || undefined;
  const env: Record<string, string | undefined> = {
    HOME: c.home, PATH: [SHIMS, w("PATH")].filter(Boolean).join(":"), USER: w("USER"), LOGNAME: w("LOGNAME"), SHELL: w("SHELL"), LANG: w("LANG"),
    TMPDIR: w("TMPDIR"), TERM: "dumb", GEMINI_API_KEY: c.key ?? undefined, AGY_CLI_DISABLE_AUTO_UPDATE: "true", GIT_TERMINAL_PROMPT: "0", GEMINI_WORKER: "1",
    CREW_WORKER: "1", GEMINI_WORKER_ID: marker, AGENT_MAY_START: grant,
  };
  return Object.fromEntries(Object.entries(env).filter((e): e is [string, string] => e[1] !== undefined));
}

// ---- The worker ---------------------------------------------------------------------------------------------------------

type Args = { state: string; worktree: string; model: string; effort: string; cap: number | null; director: number; grant: string | null; slug: string };
// config: gitState's digest, or null when git did not name the paths it covers or gitState gave none.
type Snap = { files: Map<string, string>; head: string; config: string | null };

function parseArgs(argv: string[]): Args | string {
  const [state = "", worktree = "", model = "", effort = "", cap = "", director = "", grant, ...extra] = argv;
  if (extra.length || !state.startsWith("/") || !worktree.startsWith("/")) {
    return "usage: agy <state dir> <worktree> <model> <effort> <cap, 0 for none> <director pid> [<grant>], both paths absolute";
  }
  if (!MODEL.test(model)) return "the model must match ^[a-z0-9][a-z0-9.-]*$";
  if (!EFFORTS.includes(effort)) return "the effort must be low, medium or high";
  if (!/^(0|[1-9][0-9]*)$/.test(cap) || !Number.isSafeInteger(Number(cap))) return "the cap must be 0 or a positive whole number of tokens";
  if (!/^[1-9][0-9]*$/.test(director) || !Number.isSafeInteger(Number(director))) return "the director must be a pid";
  if (grant !== undefined && (!GRANT.test(grant) || new Set(grant.split(",")).size !== grant.split(",").length)) {
    return "the grant must be a comma-separated list of distinct kinds: gemini, writer-codex, writer-claude, consult";
  }
  return { state, worktree, model, effort, cap: Number(cap) || null, director: Number(director), grant: grant ?? null, slug: basename(state) };
}

class Worker {
  private readonly lim: Limits;
  private readonly log: Log;
  private readonly sink = { line: "" };
  private readonly inbox: string;
  private readonly marker: string;
  private logFd = -1;
  private child?: ChildProcess;
  // Set once agy's exec is seen to be the pinned file.
  private confirmed = false;
  // agy's stderr until then, up to TEXT_MAX bytes: written once confirmed or at an exit before it; null once written or
  // dropped.
  private errKept: { lines: string[]; bytes: number } | null = { lines: [], bytes: 0 };
  private id?: Identity;
  private key: string | null = null;
  // On the subscription: the login is read again before each turn line, since a refresh can add pieces.
  private login = false;
  private readonly pieces = new Set<string>();
  private director = { pid: 0, start: "" };
  private conversation: string | null = null;
  private first = true;
  private inFlight: { n: number; from: From } | null = null;
  private background = false;
  private settling = false;
  private busySince: number | null = null;
  private lastOutput = 0;
  private directorChecked = 0;
  private prevTurns = 0;
  private total = 0;
  private turns = 0;
  private count = { tools: 0, toolErrors: 0, stderr: 0, steps: new Set<number>() };
  private texts = new Map<number, { parts: string[]; bytes: number; last: Json }>();
  private maxStep = -1;
  private settledStep = -1;
  private snap?: Snap;
  private gitDirs?: { git: string; common: string };
  private lastTyped = 0;
  private timer: unknown;
  // Log and pane lines kept for one log write, from a turn line to the gone line it causes.
  private held: [string, string][] | null = null;
  // Inbox names that could not be removed: refused once, then skipped.
  private readonly stuck = new Set<string>();
  private chain: Promise<void> = Promise.resolve();
  private starting: Promise<void> = Promise.resolve();
  private ended = false;
  private resolve: (code: number) => void = () => {};
  private readonly finished = new Promise<number>((done) => {
    this.resolve = done;
  });

  constructor(
    private readonly a: Args,
    private readonly d: Deps,
  ) {
    this.lim = capped(d.limits);
    this.log = new Log((line) => {
      this.sink.line = line;
    });
    this.inbox = join(a.state, "inbox");
    this.marker = `${a.slug}.${randomBytes(16).toString("hex")}`;
  }

  async run(): Promise<number> {
    try {
      const st = lstatSync(this.a.state);
      if (!st.isDirectory() || st.uid !== this.d.uid) throw new Error("it is not a directory owned by this user");
      try {
        mkdirSync(this.inbox, { mode: 0o700 });
      } catch (e) {
        if (errCode(e) !== "EEXIST") throw e;
      }
      const flags = constants.O_WRONLY | constants.O_APPEND | constants.O_CREAT | constants.O_NOFOLLOW;
      this.logFd = openSync(join(this.a.state, "log.ndjson"), flags, 0o600);
    } catch (e) {
      this.d.out(this.scrub(`ERROR: the state dir ${this.a.state} is unusable: ${this.log.field(errText(e))}`));
      this.d.out(`NEXT: ${NEXT.usage}`);
      return 2;
    }
    this.d.out("Ctrl-C stops this worker; a typed line plus Enter messages it.");
    this.d.signals((signal) => this.end(`stopped by ${signal}`, NEXT.review, 0));
    this.starting = this.start();
    try {
      await this.starting;
    } catch (e) {
      const r = e instanceof Refusal ? e : new Refusal(`the pump could not start agy: ${this.log.field(errText(e))}`, NEXT.bug, 1);
      this.end(r.message, r.next, r.code);
      return this.finished;
    }
    if (!this.ended) {
      this.d.input((line) => this.guard(() => this.typed(line)));
      this.guard(() => this.tick());
    }
    return this.finished;
  }

  private async start() {
    const dir = procStat(this.a.director);
    if (!dir) throw new Refusal(`the director, pid ${this.a.director}, is not running`, NEXT.start);
    this.director = { pid: dir.pid, start: dir.start };
    if (!statSync(this.a.worktree, { throwIfNoEntry: false })?.isDirectory()) throw new Refusal(`${this.a.worktree} is not a directory`, NEXT.start);
    if (this.ended) return;
    const c = ownHome(this.d, this.log, checkAll(this.d, this.log, authOf(this.d)), this.pieces);
    this.key = c.key;
    this.login = c.logins !== undefined;
    // agy runs a slash command a message quotes, and a quoted /goal re-prompts the model until an answer ends in <!-- GOAL_COMPLETE -->.
    const flags = [
      "--input-format", "stream-json", "--output-format", "stream-json", "--dangerously-skip-permissions", "--disable-slash-commands", "--model", this.a.model, "--effort", this.a.effort,
    ];
    let child: ChildProcess;
    try {
      child = await this.d.spawn(`/proc/self/fd/${c.bin.fd}`, flags, {
        argv0: c.bin.path,
        cwd: this.a.worktree,
        env: agyEnv(this.d, c, this.marker, this.a.grant ?? undefined),
        detached: true,
        stdio: ["pipe", "pipe", "pipe"],
      });
    } finally {
      closeSync(c.bin.fd);
    }
    this.child = child;
    // A spawn failure leaves no process, which the checks below report.
    child.on("error", () => {});
    // Read from the spawn on, as Bun drops a child's unread stderr once it sees the exit: an agy that exits at once says
    // why there, and its refusal sends the director to those lines.
    const errEnd = this.readErr(child);
    if (this.ended) return;
    const p = child.pid === undefined ? undefined : procStat(child.pid);
    if (!p || p.state === "Z") throw await this.early(errEnd);
    this.id = { pid: p.pid, sid: p.sid, start: p.start };
    this.write("gw", { type: "spawned", ...this.id, marker: this.marker });
    const exe = await exeOf(this.d, p.pid);
    if (!exe) {
      const q = procStat(p.pid);
      // Drop stderr from a still-running, unverified child.
      throw await this.early(q && q.state !== "Z" && !q.exiting && q.start === p.start ? null : errEnd);
    }
    this.id = identity(p);
    if (exe.dev !== c.bin.dev || exe.ino !== c.bin.ino) {
      this.errKept = null;
      throw new Refusal("agy did not run from the approved file", NEXT.pin);
    }
    this.confirmed = true;
    this.releaseErr();
    this.wire(child);
    this.lastOutput = this.directorChecked = this.d.now();
    this.snap = (await this.snapshot()) ?? undefined;
    if (this.ended) return;
    const { worktree, model, effort, cap } = this.a;
    this.write("gw", {
      type: "ready", worktree, model, effort, cap, sha256: c.bin.sha, version: c.bin.version, director: this.director, ...this.id, marker: this.marker,
      conversation: this.conversation,
    });
  }

  private wire(child: ChildProcess) {
    // A dead agy shows as the end of its output.
    child.stdin?.on("error", () => {});
    const ended = () => {
      this.chain = this.chain.then(() => this.end(this.busy() ? "agy exited without a result" : "agy exited", NEXT.review, 1));
    };
    if (child.stdout) lines(child.stdout, (buf, over, size) => this.guard(() => this.onOut(buf, over, size)), ended);
  }

  // Resolves at the stream's end. Lines are kept, not written, until agy is confirmed; after a pin mismatch, dropped.
  private readErr(child: ChildProcess): Promise<void> {
    return new Promise((done) => {
      if (!child.stderr) return done();
      const each = (buf: Buffer) =>
        this.guard(() => {
          this.lastOutput = this.d.now();
          const text = buf.toString("utf8");
          const k = this.errKept;
          if (k) {
            k.bytes += buf.length + 1;
            if (k.bytes <= TEXT_MAX) k.lines.push(text);
          } else if (this.confirmed) this.errLine(text);
        });
      lines(child.stderr, each, done);
    });
  }

  private errLine(text: string) {
    this.count.stderr++;
    this.write("err", { ev: text });
  }

  // With the login's pieces read again first, as a refresh since the spawn can add pieces; if that read fails, the
  // lines are dropped.
  private releaseErr() {
    const k = this.errKept;
    this.errKept = null;
    if (!k?.bytes || this.ended) return;
    const read = attempt(() => {
      if (this.login) hideLogins(this.d, this.log, this.pieces);
      return true;
    }, false);
    if (!read) return;
    for (const text of k.lines) this.errLine(text);
    if (k.bytes > TEXT_MAX) this.errLine(`[${k.bytes} bytes of stderr in all, the rest not kept]`);
  }

  // Waits up to EXEC_WAIT for an exited agy's stderr to end, so its lines are written before the gone line; with no
  // stream to wait for, they are dropped.
  private async early(errEnd: Promise<void> | null): Promise<Refusal> {
    if (errEnd) {
      let timer: unknown;
      const bound = new Promise<void>((done) => {
        timer = this.d.timers.set(done, EXEC_WAIT);
      });
      await Promise.race([errEnd, bound]);
      this.d.timers.clear(timer);
      this.releaseErr();
    }
    this.errKept = null;
    return new Refusal(UNCHECKED, NEXT.early, 4);
  }

  private onOut(buf: Buffer, over: boolean, size: number) {
    this.lastOutput = this.d.now();
    const text = buf.toString("utf8");
    if (!over && text.trim() === "") return;
    // An excerpt of an unparsed line could hold part of a key.
    const ev = over ? `[an unparsed line of ${size} bytes]` : (parse(text) ?? text);
    this.chain = this.chain.then(() => this.event(ev)).catch((e) => this.fail(e));
  }

  private busy() {
    return this.inFlight !== null || this.background;
  }

  private async event(ev: unknown) {
    if (this.ended) return;
    this.conversation ??= conversationOf(ev) ?? null;
    const r = resultOf(ev);
    if (r) {
      this.flushTexts();
      this.write("agy", { ev });
      this.settledStep = this.maxStep;
      return this.finish(r);
    }
    const text = textStep(ev);
    const index = stepIndex(ev);
    if (text) this.buffer(ev as Json, text);
    else if (index !== undefined && stepDone(ev) && this.texts.has(index)) this.flushText(index, ev as Json);
    else this.write("agy", { ev });
    if (!isStep(ev)) return;
    if (index !== undefined) this.maxStep = Math.max(this.maxStep, index);
    // step_index rises across the conversation, so a step at or below the last result's highest is that turn's late DONE.
    // Any later step, asked for or not, is a turn the watchdog bounds.
    if (index === undefined || index > this.settledStep) {
      if (!this.busy()) this.busySince = this.d.now();
      this.background = true;
    }
    const t = toolDone(ev);
    if (t && t.index > this.settledStep && !this.count.steps.has(t.index)) {
      this.count.steps.add(t.index);
      this.count.tools++;
      if (t.error) this.count.toolErrors++;
    }
  }

  // A result answers message n only when its num_turns is n and above every earlier result's; any other is from agy.
  private async finish(r: Result) {
    const n = this.inFlight?.n;
    const from: From = this.inFlight && r.turns === n && r.turns > this.prevTurns ? this.inFlight.from : "agy";
    if (from !== "agy") this.inFlight = null;
    if (r.turns !== undefined) this.prevTurns = Math.max(this.prevTurns, r.turns);
    let tokens: number | null = null;
    if (r.total !== undefined && r.total >= this.total) {
      tokens = r.total - this.total;
      this.total = r.total;
    }
    this.background = false;
    if (!this.busy()) this.busySince = null;
    this.settling = true;
    const prev = this.snap;
    const snap = await this.snapshot();
    if (this.ended) return;
    // Taken after git, so a stderr line written before the result, on its own pipe, still counts for this turn.
    const counts = this.count;
    this.count = { tools: 0, toolErrors: 0, stderr: 0, steps: new Set() };
    if (snap) this.snap = snap;
    const paths = snap ? [...snap.files].filter(([p, sig]) => prev?.files.get(p) !== sig).map(([p]) => p) : null;
    if (this.login) hideLogins(this.d, this.log, this.pieces);
    const cap = this.a.cap;
    // num_turns 0 is agy's session-ending error, whose zero usage is no reading; agy exits next.
    const ending = cap === null ? null : tokens === null && r.turns !== 0 ? "usage unreadable" : this.total >= cap ? "cap" : null;
    // The turn and the gone line it causes reach the log in one write, so wait never reads the turn as the worker's last
    // word while it ends.
    if (ending) this.held = [];
    this.write("gw", {
      type: "turn", n: ++this.turns, from, status: jsonHead(this.scrubString(r.status), STATUS_MAX), tokens, total: this.total, cap: this.a.cap, tools: counts.tools,
      tool_errors: counts.toolErrors, stderr: counts.stderr, changed: paths?.length ?? null,
      paths: (paths ?? []).slice(0, PATHS_MAX).map((p) => jsonHead(this.scrubString(p), PATH_MAX)),
      head: snap && prev ? (snap.head === prev.head ? "same" : "moved") : "unknown",
      gitconfig: snap?.config && prev?.config ? (snap.config === prev.config ? "same" : "changed") : "unknown",
      // Redacted before the cut, so a key straddling it leaves no fragment.
      answer: r.answer === null ? null : tail(this.scrubString(r.answer), ANSWER_MAX),
    });
    this.settling = false;
    if (ending) return this.end(ending, ending === "cap" ? NEXT.cap : NEXT.unreadable, 1);
    this.dispatch();
  }

  private git(args: string[]): Promise<string | null> {
    const opts = { cwd: this.a.worktree, env: GIT_ENV, timeout: this.lim.git, killSignal: "SIGKILL" as const, maxBuffer: 1 << 26, encoding: "utf8" as const };
    return new Promise((done) => execFile("git", args, opts, (e, out) => done(e ? null : out)));
  }

  // Each dirty path with its status, size and mtime, so a file edited in two turns shows in both.
  private async snapshot(): Promise<Snap | null> {
    if (this.gitDirs === undefined) {
      // A dir whose name holds a newline splits this answer: none is kept, and the mark reads unknown.
      const dirs = (await this.git(["rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir"]))?.split("\n");
      if (dirs?.length === 3 && dirs[0] && dirs[1]) this.gitDirs = { git: dirs[0], common: dirs[1] };
    }
    const [status, head] = await Promise.all([
      this.git(["--no-optional-locks", "-c", "core.fsmonitor=false", "status", "--porcelain", "-z"]),
      this.git(["rev-parse", "--verify", "-q", "HEAD"]),
    ]);
    if (status === null) return null;
    const files = new Map<string, string>();
    const parts = status.split("\0");
    for (let i = 0; i < parts.length; i++) {
      const [xy, path] = [parts[i].slice(0, 2), parts[i].slice(3)];
      if (!path) continue;
      // A rename or copy entry is followed by its source path.
      if (/[RC]/.test(xy)) i++;
      const st = lstatSync(join(this.a.worktree, path), { throwIfNoEntry: false });
      files.set(path, st ? `${xy} ${st.size} ${st.mtimeMs}` : `${xy} gone`);
    }
    // After status, so a clean filter it runs that writes a hook or sets core.hooksPath still shows. git prints a
    // relative core.hooksPath relative to the worktree, as configured.
    const out = await this.git(["rev-parse", "--git-path", "hooks"]);
    const hooks = out?.endsWith("\n") ? out.slice(0, -1) : "";
    const d = this.gitDirs;
    const config = d && hooks ? gitState(d.git, d.common, hooks.startsWith("/") ? hooks : `${this.a.worktree}/${hooks}`) : null;
    return { files, head: head?.trim() ?? "", config };
  }

  private queue(): string[] {
    return readdirSync(this.inbox)
      .filter((n) => INBOX_NAME.test(n) && !this.stuck.has(n))
      .sort();
  }

  // Only when idle: the head message is logged and deleted before agy reads it, so it is never sent twice.
  private dispatch() {
    if (this.ended || this.settling || this.busy() || !this.child?.stdin) return;
    for (const name of this.queue()) {
      const path = join(this.inbox, name);
      const from: From = name.endsWith("-owner") ? "owner" : "director";
      let text: string | null = null;
      let refused: string | undefined;
      try {
        const raw = readChecked(path, "", (st) => (st.uid !== this.d.uid ? `is not owned by uid ${this.d.uid}` : st.size > MESSAGE_MAX ? `is over ${MESSAGE_MAX} bytes` : undefined));
        if (this.key && raw.includes(this.key)) throw new Error("it holds the API key");
        if (KEY_LINE.test(raw)) throw new Error("it holds a GEMINI_API_KEY= line");
        if (this.holdsPiece(raw)) throw new Error("it holds a piece of the subscription login");
        text = this.frame(raw);
      } catch (e) {
        refused = errText(e);
      }
      this.write("in", { from, name, text, ...(refused === undefined ? {} : { refused }) });
      // Never recursive, as the inbox may have become a link: a directory goes only when empty.
      try {
        const st = lstatSync(path, { throwIfNoEntry: false });
        if (st) (st.isDirectory() ? rmdirSync : unlinkSync)(path);
      } catch {
        this.stuck.add(name);
      }
      if (text === null) continue;
      // num_turns counts agy's turns, those no message asked for included.
      this.inFlight = { n: this.prevTurns + 1, from };
      this.busySince = this.lastOutput = this.d.now();
      this.child.stdin.write(userEvent(text));
      return;
    }
  }

  private holdsPiece(text: string): boolean {
    return [...this.pieces].some((p) => text.includes(p));
  }

  private frame(text: string): string {
    const body = text.startsWith(SUBAGENT) ? text.slice(SUBAGENT.length).replace(/^\r?\n/, "") : text;
    const first = this.first;
    this.first = false;
    return [SUBAGENT, ...(first ? [preamble(this.a.grant), ""] : []), body].join("\n");
  }

  private typed(line: string) {
    if (line.trim() === "") return;
    if (this.key && line.includes(this.key)) return this.d.out("refused: that line holds the API key; nothing was sent");
    if (KEY_LINE.test(line)) return this.d.out("refused: that line is a GEMINI_API_KEY= line; nothing was sent");
    if (this.holdsPiece(line)) return this.d.out("refused: that line holds a piece of the subscription login; nothing was sent");
    if (this.queue().length >= QUEUE_MAX) return this.d.out("queue full: wait for a turn to end, then type it again");
    const us = Math.max(this.d.now() * 1000, this.lastTyped + 1);
    this.lastTyped = us;
    const name = `${Math.floor(us / 1e6)}.${String(us % 1e6).padStart(6, "0")}-owner`;
    const tmp = join(this.inbox, `.typed-${randomBytes(6).toString("hex")}`);
    writeFileSync(tmp, line, { flag: "wx", mode: 0o600 });
    renameSync(tmp, join(this.inbox, name));
    this.write("gw", { type: "queued", from: "owner", name });
    this.dispatch();
  }

  private tick() {
    const now = this.d.now();
    if (now - this.directorChecked >= this.lim.director) {
      this.directorChecked = now;
      const p = procStat(this.director.pid);
      if (!p || p.state === "Z" || p.start !== this.director.start) return this.end("director gone", NEXT.review, 1);
    }
    const secs = (ms: number) => `${Math.round(ms / 1000)} s`;
    if (this.busySince !== null && now - this.lastOutput >= this.lim.silence) return this.end(`watchdog: no output from agy for ${secs(this.lim.silence)}`, NEXT.watchdog, 1);
    if (this.busySince !== null && now - this.busySince >= this.lim.turn) return this.end(`watchdog: the turn ran past ${secs(this.lim.turn)}`, NEXT.watchdog, 1);
    this.dispatch();
    this.timer = this.d.timers.set(() => this.guard(() => this.tick()), this.lim.poll);
  }

  private guard(fn: () => void) {
    if (this.ended) return;
    try {
      fn();
    } catch (e) {
      this.fail(e);
    }
  }

  private fail(e: unknown) {
    this.end(`the pump failed: ${this.log.field(errText(e))}`, NEXT.bug, 1);
  }

  // The gone line is written before teardown starts, so wait can report the end while agy's processes are still dying.
  private end(reason: string, next: string, code: number) {
    if (this.ended) return;
    this.ended = true;
    if (this.timer !== undefined) this.d.timers.clear(this.timer);
    const dropped = attempt(() => this.queue(), []);
    attempt(() => this.flushTexts(), undefined);
    // An unwritable log must not stop the teardown.
    attempt(() => this.write("gw", { type: "gone", reason, next, code, dropped }), undefined);
    const held = this.held;
    this.held = null;
    if (held) {
      // The log first: a pane that blocks must not hold these lines back from wait.
      attempt(() => writeSync(this.logFd, held.map(([line]) => line).join("")), undefined);
      attempt(() => {
        for (const [, pane] of held) this.d.out(pane);
      }, undefined);
    }
    void (async () => {
      await this.starting.catch(() => {});
      if (this.child) await this.teardown();
      attempt(() => closeSync(this.logFd), undefined);
    })().finally(() => this.resolve(code));
  }

  // Every way out of start after the spawn ends here, so a child never confirmed is dropped here, before the sweep.
  private async teardown() {
    attempt(() => this.child?.stdin?.end(), undefined);
    if (this.child && !this.confirmed) await drop(this.child, this.d.timers, this.lim.sweep);
    const left = await sweep(this.d, this.lim, `GEMINI_WORKER_ID=${this.marker}`, this.id);
    if (left.length) attempt(() => this.write("gw", { type: "left", pids: left }), undefined);
  }

  // Never written fragment by fragment: a key split across deltas would pass the redactor piece by piece.
  private buffer(ev: Json, t: { index: number; text: string; done: boolean }) {
    const b = this.texts.get(t.index) ?? { parts: [], bytes: 0, last: ev };
    b.last = ev;
    b.bytes += Buffer.byteLength(t.text);
    if (b.bytes > TEXT_MAX) b.parts.length = 0;
    else b.parts.push(t.text);
    this.texts.set(t.index, b);
    if (t.done) this.flushText(t.index);
  }

  private flushText(index: number, done?: Json) {
    const b = this.texts.get(index);
    if (!b) return;
    this.texts.delete(index);
    this.write("agy", { ev: withText(done ?? b.last, b.bytes > TEXT_MAX ? `[${b.bytes} bytes of text, not kept]` : b.parts.join("")) });
  }

  private flushTexts() {
    for (const index of [...this.texts.keys()]) this.flushText(index);
  }

  private scrub(text: string): string {
    this.log.line(text);
    return this.sink.line;
  }

  // Passed JSON-escaped, so the redactor's flattening spares newlines.
  private scrubString(s: string): string {
    const v = parse(this.scrub(JSON.stringify(s)));
    return typeof v === "string" ? v : "[redacted]";
  }

  private scrubDeep(v: unknown): unknown {
    if (typeof v === "string") return this.scrubString(v);
    if (Array.isArray(v)) return v.map((x) => this.scrubDeep(x));
    if (isObj(v)) return Object.fromEntries(Object.entries(v).map(([k, x]) => [this.scrubString(k), this.scrubDeep(x)]));
    return v;
  }

  private write(src: "agy" | "err" | "in" | "gw", body: Json) {
    const clean = this.scrubDeep(body) as Json;
    const t = new Date(this.d.now()).toISOString();
    const line = `${fit(t, src, clean)}\n`;
    const pane = this.scrub(`${t.slice(11, 19)} ${src} ${paneText(src, clean)}`);
    if (this.held) return void this.held.push([line, pane]);
    writeSync(this.logFd, line);
    this.d.out(pane);
  }
}

// The owner's own terminal: the pinned agy, checked as for a worker, with no permission flag; signin runs it in the
// subscription home with no login needed, for the sign-in that writes one. What it leaves running is swept by its own
// marker once it exits.
async function tui(argv: string[], d: Deps, signin = false): Promise<number> {
  const sink = { line: "" };
  const log = new Log((line) => {
    sink.line = line;
  });
  const say = (text: string) => {
    log.line(text);
    d.out(sink.line);
  };
  const [state = "", ...rest] = argv;
  const args = rest.length === 0 || (rest.length === 1 && rest[0] === "models") || (rest.length === 2 && rest[0] === "--conversation" && UUID.test(rest[1]));
  if (!state.startsWith("/") || !(signin ? rest.length === 0 : args)) {
    say(`ERROR: usage: ${signin ? "agy signin <state dir>" : "agy tui <state dir> [models | --conversation <uuid>]"}`);
    say(`NEXT: ${NEXT.usage}`);
    return 2;
  }
  let child: ChildProcess | undefined;
  // Ctrl-C is the terminal's, and agy handles it; a TERM or HUP for this process is meant for agy too.
  d.signals((signal) => {
    if (signal !== "SIGINT") attempt(() => child?.kill(signal as NodeJS.Signals), false);
  });
  let c: Checked;
  try {
    c = ownHome(d, log, signin ? signinCheck(d) : checkAll(d, log, authOf(d)));
  } catch (e) {
    say(`ERROR: ${e instanceof Refusal ? e.message : log.field(errText(e))}`);
    say(`NEXT: ${e instanceof Refusal ? e.next : NEXT.bug}`);
    return 2;
  }
  const marker = `tui.${randomBytes(16).toString("hex")}`;
  let proc: ChildProcess;
  try {
    proc = await d.spawn(`/proc/self/fd/${c.bin.fd}`, rest, { argv0: c.bin.path, cwd: state, env: agyEnv(d, c, marker), stdio: "inherit" });
  } finally {
    closeSync(c.bin.fd);
  }
  child = proc;
  // A spawn failure leaves no process, which the check below reports.
  proc.on("error", () => {});
  const exited = new Promise<number>((done) => proc.on("close", (code) => done(code ?? 1)));
  const exe = await exeOf(d, proc.pid);
  let code: number;
  if (exe && exe.dev === c.bin.dev && exe.ino === c.bin.ino) code = await exited;
  else {
    attempt(() => proc.kill("SIGKILL"), false);
    say(`ERROR: ${exe ? "agy did not run from the approved file" : UNCHECKED}`);
    say(`NEXT: ${exe ? NEXT.pin : NEXT.early}`);
    code = exe ? 2 : 4;
  }
  await sweep(d, capped(d.limits), `GEMINI_WORKER_ID=${marker}`);
  return code;
}

// ---- The review leg's one-shot run --------------------------------------------------------------------------------

// clock must be monotonic: the call's deadline and silence run on it.
export type RunDeps = Deps & { stdin: (max: number) => Promise<Buffer>; clock: () => number };
const RUN_MODELS = ["gemini-4-neon", "gemini-4-carbon"];
// Above the scripts' 1 MiB bound: they send the prompt framed, which adds to it.
const PROMPT_MAX = 2 * 1024 * 1024;
// A key file's line anywhere in a prompt or message, on either auth: the file may hold another key than one just read.
const KEY_LINE = /^GEMINI_API_KEY=[A-Za-z0-9._-]+\r?$/m;
// Each grants access the skip flag does not, or runs code; setup writes none of them.
const REFUSED = ["allowNonWorkspaceAccess", "toolPermission", "hooks", "mcpServers"];
// Those that name code to run: the only ones refused in the owner's own home, whose permission keys tui may need.
const RUNS_CODE = ["hooks", "mcpServers"];

type RunArgs = { dir: string; top: string; model: string; effort: string; limit: number; turn: number; auth: Auth; conversation?: string };
function parseRun(argv: string[], uid: number): RunArgs | string {
  const [dir = "", top = "", model = "", effort = "", limit = "", turn = "", auth = "", conversation, ...extra] = argv;
  if (extra.length || !dir.startsWith("/") || !top.startsWith("/")) {
    return "usage: agy run <run dir> <top level> <model> <effort> <limit> <turn> <auth> [<conversation id>], both paths absolute";
  }
  // lstat follows a link behind a trailing slash, and dirname drops a slash, a . or a .., so only a normal form keeps
  // the checks below on the dir they name.
  if (resolve(dir) !== dir) return `${dir} must be in normal form, with no trailing slash and no . or ..`;
  const st = lstatSync(dir, { throwIfNoEntry: false });
  if (!st?.isDirectory() || st.uid !== uid || st.mode & 0o077) return `${dir} must be a directory of uid ${uid} with mode 700`;
  if (!statSync(top, { throwIfNoEntry: false })?.isDirectory()) return `${top} is not a directory`;
  if (!RUN_MODELS.includes(model)) return `the model must be ${RUN_MODELS.join(" or ")}`;
  if (!takes(model, effort)) return `the effort must be one ${model} takes: ${EFFORT_RULE}`;
  if (!/^[1-9][0-9]{5,6}$/.test(limit) || Number(limit) > 4_000_000) return "the limit must be 100000 to 4000000 tokens";
  if (!/^[1-9][0-9]{0,3}$/.test(turn)) return "the turn must be a whole number from 1";
  if (auth !== "key" && auth !== "subscription") return "the auth must be key or subscription";
  if ((turn === "1") !== (conversation === undefined)) return "a conversation id goes with every turn after the first, and only with those";
  if (conversation !== undefined && !UUID.test(conversation)) return "the conversation id must be a UUID";
  return { dir, top: realpathSync(top), model, effort, limit: Number(limit), turn: Number(turn), auth, conversation };
}

// The mode and model tripwires bar a resume: they say agy itself ran otherwise than the engine expects.
function turnRefusal(a: RunArgs, priv: string): string | undefined {
  if (lstatSync(join(a.dir, turnFile(a.turn, "prompt", "md")), { throwIfNoEntry: false })) return `turn ${a.turn} has already run in ${a.dir}`;
  const home = lstatSync(priv, { throwIfNoEntry: false });
  if (a.turn === 1) return home ? `${priv} exists before the first turn` : undefined;
  if (!home?.isDirectory()) return `${priv} is not a directory`;
  checkHomeConfig(priv, false);
  const last = join(a.dir, turnFile(a.turn - 1, "result", "json"));
  const r = attempt(() => parse(readChecked(last, NEXT.run)), undefined);
  if (!isObj(r)) return `${last} is missing or not a JSON object`;
  if (r.tripwire === "mode" || r.tripwire === "model") return `turn ${a.turn - 1} ended on the ${r.tripwire} tripwire, which bars a resume`;
  return undefined;
}

// own: the owner's own home, where only RUNS_CODE is refused. An empty file is {}.
function refusedSetting(text: string, own = false): string | undefined {
  const s = text.trim() === "" ? {} : parse(text);
  if (!isObj(s)) return "a value that is not an object";
  const p = s.permissions;
  if (!own && p !== undefined && (!isObj(p) || Object.hasOwn(p, "allow") || Object.hasOwn(p, "ask"))) return "permissions allow or ask rules";
  return (own ? RUNS_CODE : REFUSED).find((k) => Object.hasOwn(s, k));
}

// In key mode modelProvider alone: the data-use choice made at setup reached no local file, so there is nothing else to
// carry. On the subscription no settings file: modelProvider there would make agy demand the key.
function makeHome(priv: string, auth: Auth) {
  mkdirSync(priv, { mode: 0o700 });
  for (const sub of ["tmp", join(".gemini", "antigravity-cli")]) mkdirSync(join(priv, sub), { recursive: true, mode: 0o700 });
  if (auth === "key") writeFileSync(settingsPath(priv), '{"modelProvider":"gemini"}\n', { flag: "wx", mode: 0o600 });
}

// Every piece of each login's text, an earlier sign-in's included, and of a regular file agy left under a login's name in
// the private home (a refresh by rename), is hidden raw, with each / written \/ (the one JSON escape its alphabet
// allows), and as the redaction helpers' JSON escaping writes that form (\\/); pieces holds every form, so incoming text
// is checked against each. Each read is bounded, after its dirs pass. admitted: the logins an earlier check found, each of
// which must still be there to be read.
function hideLogins(d: Deps, log: Log, pieces: Set<string>, admitted: string[] = [], link?: LoginLinks) {
  const texts: string[] = [];
  const read = (path: string, rule: (st: Stats) => string | undefined) => {
    try {
      texts.push(readChecked(path, NEXT.login, rule, LOGIN_MAX));
    } catch (e) {
      // A refresh's temp can be renamed away between the listing and the read; a login's own name cannot.
      if (isLeaf(path) || lstatSync(path, { throwIfNoEntry: false })) throw e;
    }
  };
  for (const login of new Set([...admitted, ...checkLogins(d)])) read(login, loginRule(d.uid));
  // agy picks a renamed file's mode; owned by this uid in a private dir is enough to read it.
  if (link) for (const copy of copiesAt(link)) read(copy, (st) => (st.uid !== d.uid ? `is not owned by uid ${d.uid}` : undefined));
  for (const piece of texts.flatMap(splitPieces)) {
    const escaped = piece.replaceAll("/", "\\/");
    for (const form of [piece, escaped, escaped.replaceAll("\\", "\\\\")]) {
      if (pieces.has(form)) continue;
      pieces.add(form);
      log.hide(form);
    }
  }
}

type Voice = { log: Log; say: (text: string) => void; refuse: (message: string, next: string, code: number) => number; why: (e: unknown) => string; redact: (text: string) => string };
function voice(d: Pick<Deps, "out">): Voice {
  const sink = { line: "" };
  const log = new Log((line) => {
    sink.line = line;
  });
  const say = (text: string) => {
    log.line(text);
    d.out(sink.line);
  };
  const refuse = (message: string, next: string, code: number) => {
    say(`ERROR: ${message}`);
    say(`NEXT: ${next}`);
    return code;
  };
  const why = (e: unknown) => (e instanceof Refusal ? e.message : log.field(errText(e)));
  // Passed JSON-escaped, so the redactor's flattening spares newlines.
  const redact = (text: string) => {
    log.line(JSON.stringify(text));
    const v = parse(sink.line);
    return typeof v === "string" ? v : "[redacted]";
  };
  return { log, say, refuse, why, redact };
}

// Appended to the turn's log as call left it: a link or a FIFO in its place gets nothing.
function appendLog(path: string, entry: string) {
  attempt(() => {
    const fd = openSync(path, constants.O_WRONLY | constants.O_APPEND | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    try {
      if (fstatSync(fd).isFile()) writeSync(fd, entry);
    } finally {
      closeSync(fd);
    }
  }, undefined);
}

// A custom main agent, by the whole text of the file agy reads it from.
type Agent = { name: string; text: string };
const agentsDir = (priv: string) => join(priv, ".gemini", "config", "agents");
const AGENT_MAX = 4096;

function writeAgent(priv: string, a: Agent) {
  mkdirSync(agentsDir(priv), { recursive: true, mode: 0o700 });
  writeFileSync(join(agentsDir(priv), `${a.name}.md`), a.text, { flag: "wx", mode: 0o600 });
}

// Any other file there could define another agent or redefine this one, so the dir holds exactly the one written.
function checkAgent(priv: string, a: Agent, uid: number) {
  const dir = agentsDir(priv);
  const st = lstatSync(dir, { throwIfNoEntry: false });
  const names = st?.isDirectory() && st.uid === uid ? readdirSync(dir) : [];
  const own = (f: Stats) => (f.uid !== uid ? `is not owned by uid ${uid}` : undefined);
  const text = names.length === 1 && names[0] === `${a.name}.md` ? attempt(() => readChecked(join(dir, names[0]), NEXT.agent, own, AGENT_MAX), "") : "";
  if (text !== a.text) throw new Refusal(`${dir} must hold only ${a.name}.md, as the engine wrote it`, NEXT.agent);
}

// input: a consult dir's copy of the prompt, which a prompt holding a credential must not leave behind; held: set once
// launch has emptied it, or tried to; unscanned: set while the prompt has not been checked for the subscription login.
type Launch = RunArgs & { prompt: string; deny: string[]; toolFree?: boolean; agent?: Agent; input?: string; held?: boolean; unscanned?: boolean };

function refuseHeld(say: Voice["say"], what: string, input?: string): number {
  say(`ERROR: the prompt holds ${what}: stop and tell the owner`);
  if (!input) return 2;
  const left = blank(input)
    ? `${input} is emptied, and the prompt file passed in still holds it`
    : `${input} could not be emptied, so it and the prompt file passed in still hold it: the owner removes them`;
  say(`NEXT: nothing was sent; ${left}`);
  return 2;
}

// A not-sent turn's copy of uid's: one over PROMPT_MAX, which no check reads whole, or one launch refused before it could
// check it for the login (unscanned), is emptied without being scanned for credentials; one holding a key line is emptied
// as launch empties it. Another uid's copy is left alone.
function emptyUnsent(say: Voice["say"], copy: string, uid: number, unscanned = false) {
  const own = (st: Pick<Stats, "uid">) => (st.uid !== uid ? `is not owned by uid ${uid}` : undefined);
  const st = attempt(() => lstatSync(copy), undefined);
  if (!st?.isFile() || own(st)) return;
  if (st.size <= PROMPT_MAX) {
    if (KEY_LINE.test(attempt(() => readChecked(copy, NEXT.consult, own, PROMPT_MAX), ""))) return void refuseHeld(say, "the Gemini key", copy);
    if (!unscanned) return;
  }
  const what = unscanned ? "could not be checked for the login" : `is over ${PROMPT_MAX} bytes`;
  const left = blank(copy) ? "so it is emptied without being scanned for credentials" : "and could not be emptied: the owner removes it";
  say(`NEXT: nothing was sent; ${copy} ${what}, ${left}`);
}

// Exit 2 or 4 with nothing sent when a check refuses before agy runs, else call's 0 or 1.
async function launch(l: Launch, d: RunDeps, v: Voice): Promise<number> {
  const { log, say, refuse, why } = v;
  const priv = join(l.dir, "home");
  l.unscanned = l.auth === "subscription";
  let checked: Checked;
  try {
    checked = checkAll(d, log, l.auth);
  } catch (e) {
    return refuse(why(e), e instanceof Refusal ? e.next : NEXT.unsent, 4);
  }
  const c = checked;
  const pieces = new Set<string>();
  let link: LoginLinks | undefined;
  const held = (what: string) => {
    l.held = true;
    return refuseHeld(say, what, l.input);
  };
  try {
    const setting = c.settings === null ? undefined : refusedSetting(c.settings);
    if (setting) return refuse(`${settingsPath(d.home)} holds ${setting}, which grants access or runs code`, NEXT.settings, 4);
    // No key is null, never "": every text includes the empty string.
    if ((c.key !== null && l.prompt.includes(c.key)) || KEY_LINE.test(l.prompt)) return held("the Gemini key");
    if (c.logins) {
      hideLogins(d, log, pieces, c.logins);
      l.unscanned = false;
      if ([...pieces].some((p) => l.prompt.includes(p))) return held("a piece of the subscription login");
    }
    if (l.turn === 1) makeHome(priv, l.auth);
    if (l.turn === 1 && l.agent) writeAgent(priv, l.agent);
    if (c.logins) {
      try {
        link = linkLogins(priv, d.home, c.logins, d.uid);
      } catch (e) {
        return refuse(`the private home cannot take the login's link: ${why(e)}`, NEXT.unsent, 2);
      }
    }
    const lim = capped(d.limits);
    const marker = `run.${randomBytes(16).toString("hex")}`;
    // agy's own state stays in the run dir and never reaches ~/.gemini, which a worker starts from.
    const env = {
      ...agyEnv(d, c, marker), HOME: priv, TMPDIR: join(priv, "tmp"), XDG_CONFIG_HOME: join(priv, ".config"),
      XDG_DATA_HOME: join(priv, ".local", "share"), XDG_STATE_HOME: join(priv, ".local", "state"), XDG_CACHE_HOME: join(priv, ".cache"),
    };
    let id: Identity | undefined;
    const start = async (args: string[]) => {
      id = undefined;
      // Before each launch, a wrap-up's included: the turn's commands can write the private home.
      checkHomeConfig(priv, false);
      if (l.agent) checkAgent(priv, l.agent, d.uid);
      const child = await d.spawn(`/proc/self/fd/${c.bin.fd}`, args, { argv0: c.bin.path, cwd: l.top, env, detached: true, stdio: ["pipe", "pipe", "pipe"] });
      child.on("error", () => {});
      const p = child.pid === undefined ? undefined : procStat(child.pid);
      if (p) id = { pid: p.pid, sid: p.sid, start: p.start };
      const exe = p && p.state !== "Z" ? await exeOf(d, p.pid, d.clock) : undefined;
      const dropped = async (message: string, next: string) => {
        await drop(child, d.timers, lim.sweep);
        return new Refusal(message, next, 4);
      };
      if (!p || !exe) throw await dropped(UNCHECKED, NEXT.unsent);
      id = identity(p);
      if (exe.dev !== c.bin.dev || exe.ino !== c.bin.ino) throw await dropped("agy did not run from the approved file", NEXT.pin);
      return child;
    };
    const refresh = () => {
      if (link) hideLogins(d, log, pieces, [], link);
    };
    return await call({
      ...l, agent: l.agent?.name, home: d.home, spawn: start, sweep: () => sweep(d, lim, `GEMINI_WORKER_ID=${marker}`, id).then(() => {}), redact: v.redact, refresh, clock: d.clock, now: d.now,
      poll: lim.poll, timers: d.timers, signals: d.signals,
    });
  } catch (e) {
    return refuse(why(e), e instanceof Refusal ? e.next : NEXT.unsent, 4);
  } finally {
    // After the sweep: a leftover is a note, never a change of outcome.
    const left = link && dropLogins(link);
    if (left) {
      say(`NOTE: ${left}`);
      appendLog(join(l.dir, turnFile(l.turn, "log", "ndjson")), `${JSON.stringify({ t: new Date(d.now()).toISOString(), src: "run", left: v.redact(left) })}\n`);
    }
    closeSync(c.bin.fd);
  }
}

export async function run(argv: string[], d: RunDeps): Promise<number> {
  const v = voice(d);
  const { refuse, why } = v;
  const a = parseRun(argv, d.uid);
  if (typeof a === "string") return refuse(a, NEXT.run, 2);
  // The scripts take the home from HOME and this engine from the passwd entry, so the two can disagree. A link at the
  // root, unlike one in the home's path, could lead to another home's runs.
  const leg = join(d.home, ".cache", "gemini-leg");
  if (!attempt(() => lstatSync(leg).isDirectory(), false)) return refuse(`${leg} must be a real directory, not a link`, NEXT.run, 2);
  if (!attempt(() => realpathSync(dirname(a.dir)) === realpathSync(leg), false)) return refuse(`${a.dir} is not directly under ${leg}`, NEXT.run, 2);
  const raw = await d.stdin(PROMPT_MAX);
  if (raw.length > PROMPT_MAX) return refuse(`the prompt is over ${PROMPT_MAX} bytes`, NEXT.run, 2);
  const prompt = raw.toString("utf8");
  const priv = join(a.dir, "home");
  try {
    const refused = turnRefusal(a, priv);
    if (refused) return refuse(refused, NEXT.run, 2);
  } catch (e) {
    return refuse(why(e), e instanceof Refusal ? e.next : NEXT.run, 2);
  }
  let auth: Auth;
  try {
    auth = authOf(d);
  } catch (e) {
    return refuse(why(e), e instanceof Refusal ? e.next : NEXT.unsent, 4);
  }
  // The scripts resolve the auth once per call, so a change of the owner's file since then stops it here.
  if (auth !== a.auth) return refuse(`the call names ${a.auth} auth, and the owner's file selects ${auth}`, NEXT.auth, 4);
  return launch({ ...a, prompt, deny: OPEN_DENY }, d, v);
}

// ---- A consult's turn on the subscription ---------------------------------------------------------------------------

// tools: [] leaves agy's main agent only manage_task, whose step toolFree stops.
const CONSULT_AGENT: Agent = {
  name: "consult",
  text: "---\nname: consult\ndescription: Answers the user's messages with no tools.\nmainAgent: true\ntools: []\n---\nAnswer the user's messages.\n",
};
const CONSULT_MODEL = "gemini-4-carbon";
const CONSULT_LIMIT = 4_000_000;

type ConsultArgs = { dir: string; n: number; auth: Auth };
function parseConsult(argv: string[], uid: number): ConsultArgs | string {
  const [dir = "", n = "", auth = "", ...extra] = argv;
  if (extra.length || !dir.startsWith("/")) return "usage: agy consult <consult dir> <turn> <auth>, the path absolute";
  if (resolve(dir) !== dir || attempt(() => realpathSync(dir), "") !== dir) return `${dir} must be in normal form and its own real path`;
  const st = lstatSync(dir, { throwIfNoEntry: false });
  if (!st?.isDirectory() || st.uid !== uid || st.mode & 0o077) return `${dir} must be a directory of uid ${uid} with mode 700`;
  if (!/^(0|[1-9][0-9]{0,3})$/.test(n)) return "the turn must be a whole number from 0 to 9999";
  if (auth !== "key" && auth !== "subscription") return "the auth must be key or subscription";
  return { dir, n: Number(n), auth };
}

// Named as api.ts names them, so the consult scripts read either engine's turn alike.
function consultFiles(n: number) {
  const s = n === 0 ? "" : `-${n}`;
  return { prompt: n === 0 ? "prompt.md" : `followup-${n}.md`, response: `response${s}.md`, ended: `ended${s}.txt` };
}

function madeDir(path: string, uid: number) {
  const st = lstatSync(path, { throwIfNoEntry: false });
  if (!st?.isDirectory() || st.uid !== uid || st.mode & 0o077) throw new Refusal(`${path} must be a directory of uid ${uid} with mode 700`, NEXT.restart);
}

// Turn n's call in its run dir <dir>/agy, or a Refusal with nothing sent. The agy turn is the first with no prompt
// there, so one refused before its spawn leaves no gap. agy reads .agents/ and AGENTS.md from its working dir, which
// therefore stays empty.
function consultCall(a: ConsultArgs, prompt: string, d: RunDeps): Launch {
  const auth = authOf(d);
  if (auth !== a.auth) throw new Refusal(`the call names ${a.auth} auth, and the owner's file selects ${auth}`, NEXT.auth, 4);
  if (auth === "key") throw new Refusal("a key-mode consult runs on engines/api, never here", NEXT.consult);
  const own = (st: Stats) => (st.uid !== d.uid ? `is not owned by uid ${d.uid}` : undefined);
  const read = (name: string, max: number) => readChecked(join(a.dir, name), NEXT.consult, own, max);
  const effort = read("effort", 16);
  const model = read("model", 64) || CONSULT_MODEL;
  if (!RUN_MODELS.includes(model)) throw new Refusal(`${join(a.dir, "model")} must be empty or hold ${RUN_MODELS.join(" or ")}`, NEXT.consult);
  if (!takes(model, effort)) throw new Refusal(`${join(a.dir, "effort")} must hold an effort ${model} takes: ${EFFORT_RULE}`, NEXT.consult);
  const text = read(prompt, PROMPT_MAX);
  const dir = join(a.dir, "agy");
  const top = join(dir, "cwd");
  if (a.n === 0) {
    mkdirSync(dir, { mode: 0o700 });
    mkdirSync(top, { mode: 0o700 });
  } else for (const p of [dir, join(dir, "home"), top]) madeDir(p, d.uid);
  if (readdirSync(top).length) throw new Refusal(`${top} is not empty`, NEXT.restart);
  let turn = 1;
  while (lstatSync(join(dir, turnFile(turn, "prompt", "md")), { throwIfNoEntry: false })) turn++;
  const conversation = a.n === 0 ? undefined : readChecked(join(dir, "session_id"), NEXT.restart, own, 64).trim();
  if (conversation !== undefined && !UUID.test(conversation)) throw new Refusal(`${join(dir, "session_id")} holds no conversation id`, NEXT.restart);
  const r: RunArgs = { dir, top, model, effort, limit: CONSULT_LIMIT, turn, auth, conversation };
  const refused = turnRefusal(r, join(dir, "home"));
  if (refused) throw new Refusal(refused, NEXT.restart);
  return { ...r, prompt: text, deny: CONSULT_DENY, toolFree: true, agent: CONSULT_AGENT, input: join(a.dir, prompt) };
}

// Turn n of a consult on the subscription: response[-n].md, or ended[-n].txt with the call's reason (not-sent when
// nothing was sent). A sent turn that left no full record gets neither, which ends the conversation.
export async function consult(argv: string[], d: RunDeps): Promise<number> {
  let next = false;
  const v = voice({
    out: (line) => {
      next ||= line.startsWith("NEXT: ");
      d.out(line);
    },
  });
  const { say, refuse, why } = v;
  try {
    const a = parseConsult(argv, d.uid);
    if (typeof a === "string") return refuse(a, NEXT.consult, 2);
    const f = consultFiles(a.n);
    const taken = [f.response, f.ended, ...(a.n === 0 ? ["agy"] : [])].find((name) => lstatSync(join(a.dir, name), { throwIfNoEntry: false }));
    if (taken) return refuse(`turn ${a.n} already has ${taken}`, NEXT.taken, 2);
    // held: launch has already emptied the copy, or tried to; else it is checked as it now stands, whichever check refused.
    const ended = (word: string, code: number, l?: Launch) => {
      if (word === "not-sent" && !l?.held) emptyUnsent(say, join(a.dir, f.prompt), d.uid, l?.unscanned);
      publish(a.dir, f.ended, `${word}\n`);
      return code;
    };
    let l: Launch;
    try {
      l = consultCall(a, f.prompt, d);
    } catch (e) {
      return ended("not-sent", e instanceof Refusal ? refuse(e.message, e.next, e.code) : refuse(why(e), NEXT.unsent, 2));
    }
    const code = await launch(l, d, v);
    const at = (name: string, ext: string) => join(l.dir, turnFile(l.turn, name, ext));
    // call writes the turn's prompt after the spawn and before agy's stdin, so without it nothing was sent.
    if (!lstatSync(at("prompt", "md"), { throwIfNoEntry: false })) {
      if (!next) say(`NEXT: ${NEXT.unsent}`);
      return ended("not-sent", code, l);
    }
    const r = attempt(() => parse(readChecked(at("result", "json"), NEXT.partial)), undefined);
    if (!isObj(r)) return refuse(`turn ${a.n} was sent, and ${at("result", "json")} is missing or not a JSON object`, NEXT.partial, 1);
    if (r.verdict === "answered" && r.response === turnFile(l.turn, "response", "md")) {
      const answer = readChecked(at("response", "md"), NEXT.partial, (st) => (st.uid !== d.uid ? `is not owned by uid ${d.uid}` : undefined));
      if (!publish(a.dir, f.response, answer)) say(`response: another call published ${f.response} first; left as it is`);
      const n = (k: string) => (safe(r[k]) ? r[k] : "?");
      say(`OK: ${l.model} in=${n("in")} cached=${n("cached")} thought=? out=${n("out")} total=${n("counted")}`);
      return 0;
    }
    const reason = typeof r.reason === "string" && /^[a-z]+$/.test(r.reason) ? r.reason : "error";
    return ended(reason, refuse(`turn ${a.n} ended ${reason}, so no answer is kept`, reason === "tool" ? NEXT.tool : NEXT.ended, 1));
  } catch (e) {
    return refuse(`the engine stopped unexpectedly: ${why(e)}`, NEXT.partial, 1);
  }
}

// Stops past max, so an oversize prompt is refused without being read whole.
async function readStdin(max: number): Promise<Buffer> {
  const parts: Buffer[] = [];
  let size = 0;
  for await (const chunk of process.stdin) {
    parts.push(chunk);
    size += chunk.length;
    if (size > max) break;
  }
  return Buffer.concat(parts);
}

// The auth a script resolves once and passes on: key, or subscription once its login passes the checks.
export function auth(argv: string[], d: Pick<Deps, "home" | "uid" | "out">): number {
  const sink = { line: "" };
  const log = new Log((line) => {
    sink.line = line;
  });
  const say = (text: string) => {
    log.line(text);
    d.out(sink.line);
  };
  if (argv.length) {
    say("ERROR: usage: agy auth");
    return 2;
  }
  try {
    const a = authOf(d);
    if (a === "subscription") checkLogins(d);
    d.out(a);
    return 0;
  } catch (e) {
    if (e instanceof NoLogin) {
      d.out("note login");
      return 3;
    }
    say(`ERROR: ${e instanceof Refusal ? e.message : log.field(errText(e))}`);
    say(`NEXT: ${e instanceof Refusal ? e.next : NEXT.auth}`);
    return 4;
  }
}

// ---- The quota report ---------------------------------------------------------------------------------------------

// agy's words for a missing login, on either stream.
const AUTH_FAILED = /authentication failed/i;
// Per stream: a report past it ends the probe, unread.
const REPORT_MAX = 64 * 1024;
// end: why the engine ended the probe before agy did; unchecked and pin mean agy's output is not trusted at all.
type Report = { code: number | null; out: string; err: string; end?: "stopped" | "unchecked" | "pin" | "timeout" | "over" };

// One agy -p /usage in cwd, ended at its close, the bound, the probe limit or a signal for this process; always swept.
async function probe(d: Deps, c: Checked, cwd: string): Promise<Report> {
  const lim = capped(d.limits);
  const marker = `usage.${randomBytes(16).toString("hex")}`;
  const r: Report = { code: null, out: "", err: "" };
  let settle = () => {};
  const ended = new Promise<void>((done) => {
    settle = done;
  });
  const stop = (why: Report["end"]) => {
    r.end ??= why;
    settle();
  };
  d.signals(() => stop("stopped"));
  if (r.end) return r;
  const child = await d.spawn(`/proc/self/fd/${c.bin.fd}`, ["-p", "/usage"], { argv0: c.bin.path, cwd, env: agyEnv(d, c, marker), detached: true, stdio: ["ignore", "pipe", "pipe"] });
  child.on("error", () => {});
  const kept = { out: [] as Buffer[], err: [] as Buffer[] };
  const size = { out: 0, err: 0 };
  const take = (k: "out" | "err") => (chunk: Buffer) => {
    size[k] += chunk.length;
    if (size[k] > REPORT_MAX) stop("over");
    else kept[k].push(chunk);
  };
  child.stdout?.on("data", take("out"));
  child.stderr?.on("data", take("err"));
  child.once("close", (code) => {
    r.code = code;
    settle();
  });
  const timer = d.timers.set(() => stop("timeout"), lim.probe);
  const p = child.pid === undefined ? undefined : procStat(child.pid);
  let id: Identity | undefined = p && { pid: p.pid, sid: p.sid, start: p.start };
  const exe = p && p.state !== "Z" ? await exeOf(d, p.pid) : undefined;
  const pinned = exe !== undefined && exe.dev === c.bin.dev && exe.ino === c.bin.ino;
  if (p && exe) id = identity(p);
  // Overrides a reason set while the check waited, so usage reads nothing this agy printed.
  if (!pinned) {
    r.end = exe ? "pin" : "unchecked";
    settle();
  }
  await ended;
  d.timers.clear(timer);
  if (!pinned) await drop(child, d.timers, lim.sweep);
  await sweep(d, lim, `GEMINI_WORKER_ID=${marker}`, id);
  child.stdout?.destroy();
  child.stderr?.destroy();
  return { ...r, out: Buffer.concat(kept.out).toString("utf8"), err: Buffer.concat(kept.err).toString("utf8") };
}

// The subscription home's quota, whatever the auth word says, probed from a fresh empty dir there, since agy reads
// .agents/ and AGENTS.md from its working dir. Nothing agy printed leaves the engine: exit 0 prints "week <left>
// <reset>" and "session <left> <reset>", 3 note login, 1 note timeout, unreadable or error; 4 is a refusal.
export async function usage(argv: string[], d: Deps): Promise<number> {
  const { log, say, refuse, why } = voice(d);
  if (argv.length) {
    say("ERROR: usage: agy usage");
    return 2;
  }
  const note = (word: string, code: number) => {
    d.out(`note ${word}`);
    return code;
  };
  let c: Checked;
  try {
    c = ownHome(d, log, checkAll(d, log, "subscription"));
  } catch (e) {
    return e instanceof NoLogin ? note("login", 3) : refuse(why(e), e instanceof Refusal ? e.next : NEXT.unsent, 4);
  }
  let cwd: string | undefined;
  let r: Report;
  try {
    cwd = mkdtempSync(join(c.home, ".usage-"));
    r = await probe(d, c, cwd);
  } catch {
    return note("error", 1);
  } finally {
    closeSync(c.bin.fd);
    // rmSync removes a link in its way, never what the link names.
    const dir = cwd;
    if (dir) attempt(() => rmSync(dir, { recursive: true, force: true }), undefined);
  }
  if (r.end === "pin") return refuse("agy did not run from the approved file", NEXT.pin, 4);
  if (r.end === "unchecked" || r.end === "stopped") return note("error", 1);
  if (AUTH_FAILED.test(r.out) || AUTH_FAILED.test(r.err)) return note("login", 3);
  if (r.end) return note(r.end === "timeout" ? "timeout" : "unreadable", 1);
  if (r.code !== 0) return note("error", 1);
  const q = parseUsage(r.out);
  if (!q) return note("unreadable", 1);
  d.out(`week ${q.week.left} ${q.week.reset}`);
  d.out(`session ${q.session.left} ${q.session.reset}`);
  return 0;
}

export async function pump(argv: string[], d: Deps): Promise<number> {
  if (argv[0] === "tui" || argv[0] === "signin") return tui(argv.slice(1), d, argv[0] === "signin");
  const a = parseArgs(argv);
  if (typeof a === "string") {
    d.out(`ERROR: ${a}`);
    d.out(`NEXT: ${NEXT.usage}`);
    return 2;
  }
  return new Worker(a, d).run();
}

if (import.meta.main) {
  const deps: Deps = {
    home: userInfo().homedir,
    uid: process.getuid?.() ?? -1,
    now: () => Date.now(),
    timers: { set: (fn, ms) => setTimeout(fn, ms), clear: (h) => clearTimeout(h as ReturnType<typeof setTimeout>) },
    limits: LIMITS,
    spawn: (file, args, opts) => spawn(file, args, opts),
    signals: (stop) => {
      for (const s of ["SIGINT", "SIGHUP", "SIGTERM"] as const) process.on(s, () => stop(s));
    },
    input: (line) => {
      createInterface({ input: process.stdin, terminal: false }).on("line", line);
    },
    // A closed pane loses only the view: the log records everything.
    out: (line) => attempt(() => writeSync(1, `${line}\n`), 0),
    env: process.env,
  };
  const argv = process.argv.slice(2);
  const once: RunDeps = { ...deps, stdin: readStdin, clock: () => performance.now() };
  const rest = argv.slice(1);
  const code =
    argv[0] === "auth" ? auth(rest, deps) : argv[0] === "usage" ? await usage(rest, deps) : argv[0] === "run" ? await run(rest, once) : argv[0] === "consult" ? await consult(rest, once) : await pump(argv, deps);
  process.exit(code);
}
