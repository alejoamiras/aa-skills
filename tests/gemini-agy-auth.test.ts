// The engine's auth resolution (engines/agy.ts auth), the login's per-turn link (engines/agy-sub.ts) and the quota
// report (engines/agy.ts usage), in-process, against temp homes holding a fake login and a fake key file, and a
// stand-in agy compiled from tests/fixtures/agy-stub.ts: no real agy, login or key, no network.
import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { type ChildProcess, type SpawnOptions, spawn, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  chmodSync, copyFileSync, existsSync, linkSync, lstatSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, readlinkSync, realpathSync, renameSync, rmdirSync, rmSync,
  symlinkSync, unlinkSync, writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, join } from "node:path";
import { auth, LIMITS, usage } from "../skills/gemini/engines/agy.ts";
import { copiesAt, dropLogins, LEAVES, linkLogins, loginsIn, parseUsage, subHome, UNIFIED } from "../skills/gemini/engines/agy-sub.ts";
import { USAGE } from "./fixtures/agy-stub.ts";

const UID = process.getuid?.() ?? 0;
const root = realpathSync(mkdtempSync(join(tmpdir(), "gemini-auth-test-")));
afterAll(() => rmSync(root, { recursive: true, force: true }));

const LOGIN_DIR = join(".gemini", "antigravity-cli");
let seq = 0;
function makeHome(): string {
  const home = join(root, `home${++seq}`);
  mkdirSync(join(subHome(home), ".gemini", "antigravity-cli"), { recursive: true, mode: 0o700 });
  for (const d of [".agents", ".config/gemini"]) mkdirSync(join(home, d), { recursive: true });
  writeFileSync(join(subHome(home), LOGIN_DIR, LEAVES[0]), "fake-login-token\n", { mode: 0o600 });
  writeFileSync(join(home, ".config/gemini/.env"), "GEMINI_API_KEY=fake-key-aaaa-bbbb\n", { mode: 0o600 });
  return home;
}
// What a sign-in on agy 1.6.1 adds: an empty marker, and the login under a second name.
const second = (home: string) => join(subHome(home), LOGIN_DIR, LEAVES[1]);
const signInAgain = (home: string) => {
  writeFileSync(join(subHome(home), UNIFIED), "", { mode: 0o600 });
  writeFileSync(second(home), "newer-fake-login-token\n", { mode: 0o600 });
};
const authFile = (home: string) => join(home, ".agents", "gemini-auth");
const login = (home: string) => join(subHome(home), LOGIN_DIR, LEAVES[0]);
// Moves path aside to <home>/<name> and leaves a link to it in its place.
const linked = (home: string, path: string, name: string) => {
  renameSync(path, join(home, name));
  symlinkSync(join(home, name), path);
};

describe("auth", () => {
  test("one resolution table: the subscription unless the owner wrote key, never the key on a missing login", () => {
    const rows: [string, (h: string) => void, number, string][] = [
      ["no file plus the login", () => {}, 0, "subscription"],
      ["the word subscription plus the login", (h) => writeFileSync(authFile(h), "subscription\n", { mode: 0o600 }), 0, "subscription"],
      ["no login plus a key file", (h) => unlinkSync(login(h)), 3, "note login"],
      ["key", (h) => writeFileSync(authFile(h), "key\n", { mode: 0o600 }), 0, "key"],
      ["a bad word", (h) => writeFileSync(authFile(h), "api\n", { mode: 0o600 }), 4, "must hold one line, key or subscription"],
      ["a linked auth file", (h) => {
        writeFileSync(join(h, "word"), "key\n", { mode: 0o600 });
        symlinkSync(join(h, "word"), authFile(h));
      }, 4, "it must be a regular file, not a symlink"],
      ["a group-writable auth file", (h) => {
        writeFileSync(authFile(h), "key\n");
        chmodSync(authFile(h), 0o664);
      }, 4, "is writable by group or others"],
      ["the login under agy 1.6.1's second name, no first", (h) => {
        unlinkSync(login(h));
        signInAgain(h);
      }, 0, "subscription"],
      ["a login under a name no agy has used yet", (h) => renameSync(login(h), join(subHome(h), LOGIN_DIR, "antigravity-oauth-token-v9")), 0, "subscription"],
      ["a refresh's temp of another mode beside the login", (h) => writeFileSync(`${login(h)}.tmp`, "half", { mode: 0o644 }), 0, "subscription"],
      ["a refresh's temp and no login", (h) => renameSync(login(h), `${login(h)}.tmp`), 3, "note login"],
      ["the second name of mode 644 beside a good first", (h) => {
        signInAgain(h);
        chmodSync(second(h), 0o644);
      }, 4, "is not mode 600"],
      ["a login dir that cannot be listed", (h) => chmodSync(join(subHome(h), LOGIN_DIR), 0o300), UID === 0 ? 0 : 4, UID === 0 ? "subscription" : "cannot be listed"],
      ["a linked login", (h) => linked(h, login(h), "token"), 4, "is a link"],
      ["a login of mode 644", (h) => chmodSync(login(h), 0o644), 4, "is not mode 600"],
      ["a sub of mode 755", (h) => chmodSync(subHome(h), 0o755), 4, "is open to group or others"],
      ["a login whose parent is a link", (h) => linked(h, join(subHome(h), ".gemini", "antigravity-cli"), "elsewhere"), 4, "is not a real directory"],
    ];
    for (const [label, change, code, says] of rows) {
      const home = makeHome();
      change(home);
      const out: string[] = [];
      const got = auth([], { home, uid: UID, out: (line) => out.push(line) });
      // So the unlistable dir can be removed at the end.
      chmodSync(join(subHome(home), LOGIN_DIR), 0o700);
      const said = code === 4 ? [out.length, out[0].startsWith("ERROR: ") && out[0].includes(says), out[1].startsWith("NEXT: ")] : out;
      expect([label, got, said]).toEqual([label, code, code === 4 ? [2, true, true] : [says]]);
    }
  });
});

describe("the logins' links", () => {
  const priv = () => {
    const p = join(root, `priv${++seq}`);
    mkdirSync(join(p, LOGIN_DIR), { recursive: true, mode: 0o700 });
    return p;
  };
  const gone = (p: string) => lstatSync(p, { throwIfNoEntry: false }) === undefined;
  const at = (p: string, name: string) => join(p, LOGIN_DIR, name);
  const link = (p: string, home: string) => linkLogins(p, home, loginsIn(subHome(home)), UID);

  test("a private home mirrors the marker and every login name, for whichever agy runs there; drop clears links, files and a refresh's temp", () => {
    const home = makeHome();
    const p = priv();
    writeFileSync(at(p, LEAVES[0]), "left by a killed turn");
    const h = link(p, home);
    expect([loginsIn(p), readlinkSync(at(p, LEAVES[0])), gone(join(p, UNIFIED))]).toEqual([[at(p, LEAVES[0])], login(home), true]);
    expect([dropLogins(h), loginsIn(p)]).toEqual([undefined, []]);
    signInAgain(home);
    const both = link(p, home);
    expect([LEAVES.map((n) => readlinkSync(at(p, n))), gone(join(p, UNIFIED))]).toEqual([[login(home), second(home)], false]);
    // A refresh by rename leaves a file at the name, and one cut short its temp.
    unlinkSync(at(p, LEAVES[1]));
    for (const n of [LEAVES[1], `${LEAVES[1]}.new`]) writeFileSync(at(p, n), "renamed", { mode: 0o600 });
    expect(copiesAt(both)).toEqual([at(p, LEAVES[1]), at(p, `${LEAVES[1]}.new`)]);
    expect([dropLogins(both), loginsIn(p)]).toEqual([undefined, []]);
    // A temp in the subscription home is never linked, and a link that fails takes the ones before it along.
    writeFileSync(`${login(home)}.new`, "cut short", { mode: 0o600 });
    dropLogins(link(p, home));
    const some = link(p, home);
    expect([loginsIn(p), dropLogins(some)]).toEqual([LEAVES.map((n) => at(p, n)), undefined]);
    unlinkSync(`${login(home)}.new`);
    expect(() => linkLogins(p, home, [login(home), second(home), login(home)], UID)).toThrow("EEXIST");
    expect(loginsIn(p)).toEqual([]);
    // A dir a command closed to listing still loses every link, one under a name not known here included, and says so.
    if (UID !== 0) {
      const third = at(subHome(home), "antigravity-oauth-token-third");
      writeFileSync(third, "fake-third-token\n", { mode: 0o600 });
      const closed = link(p, home);
      expect(readlinkSync(at(p, basename(third)))).toBe(third);
      chmodSync(join(p, LOGIN_DIR), 0o300);
      expect(dropLogins(closed)).toContain("cannot be listed (EACCES)");
      chmodSync(join(p, LOGIN_DIR), 0o700);
      expect(loginsIn(p)).toEqual([]);
      unlinkSync(third);
    }
    // Signed out of 1.6: its marker goes from the private home too.
    unlinkSync(join(subHome(home), UNIFIED));
    unlinkSync(second(home));
    dropLogins(link(p, home));
    expect([gone(join(p, UNIFIED)), readFileSync(login(home), "utf8")]).toEqual([true, "fake-login-token\n"]);
    mkdirSync(at(p, LEAVES[0]));
    expect(() => link(p, home)).toThrow("it is neither a link nor a file");
    rmdirSync(at(p, LEAVES[0]));
    const q = priv();
    linked(q, join(q, ".gemini"), "aside");
    expect(() => link(q, home)).toThrow("is not a real directory");
  });

  test("a dir above the names swapped for a link after the links: drop removes nothing, the real login or another dir's link alike", () => {
    const home = makeHome();
    const other = join(root, `other${++seq}`);
    mkdirSync(other);
    symlinkSync(login(home), join(other, LEAVES[0]));
    const loginDir = (p: string) => join(p, LOGIN_DIR);
    const onto = (dir: string, target: string) => {
      rmSync(dir, { recursive: true });
      symlinkSync(target, dir);
    };
    // label, the swap, the entry that must survive it, and what it must still be
    const swaps: [string, (p: string) => void, string, "file" | "link"][] = [
      ["home itself, onto the subscription home", (p) => onto(p, subHome(home)), login(home), "file"],
      ["its login dir, onto the subscription home's", (p) => onto(loginDir(p), loginDir(subHome(home))), login(home), "file"],
      ["its login dir, onto a dir holding a link at a login's name", (p) => onto(loginDir(p), other), join(other, LEAVES[0]), "link"],
    ];
    for (const [label, swap, kept, kind] of swaps) {
      const p = priv();
      const h = link(p, home);
      swap(p);
      const st = lstatSync(kept);
      expect([label, dropLogins(h)?.includes("is left in place"), copiesAt(h), kind === "file" ? st.isFile() : st.isSymbolicLink()]).toEqual([label, true, [], true]);
    }
  });
});

describe("the quota report", () => {
  const epoch = (iso: string) => Date.parse(iso) / 1000;
  const rows = USAGE.split("\n");

  test("parseUsage reads the Gemini group's two windows, a window not started as 0; a missing row or a percentage over 100 is no reading", () => {
    const notStarted = USAGE.replace("2026-11-30T03:04:16Z", "1970-01-01T00:00:00Z");
    const cases: [string, string, unknown][] = [
      ["agy's report", USAGE, { week: { left: 99, reset: epoch("2026-12-06T22:04:16Z") }, session: { left: 99, reset: epoch("2026-11-30T03:04:16Z") } }],
      ["a window not started", notStarted, { week: { left: 99, reset: epoch("2026-12-06T22:04:16Z") }, session: { left: 99, reset: 0 } }],
      ["the five-hour row missing", rows.filter((r) => !r.startsWith("Gemini Models\tFive")).join("\n"), undefined],
      ["101%", USAGE.replace("Weekly Limit Remaining\t99%", "Weekly Limit Remaining\t101%"), undefined],
    ];
    for (const [label, text, want] of cases) expect([label, parseUsage(text)]).toEqual([label, want]);
  });

  let stubBin = "";
  let stubSha = "";
  beforeAll(() => {
    stubBin = join(root, "agy-stub");
    const r = spawnSync(process.execPath, ["build", "--compile", "--outfile", stubBin, join(import.meta.dir, "fixtures", "agy-stub.ts")], { encoding: "utf8" });
    if (r.status !== 0) throw new Error(`the stub did not compile: ${r.stderr}`);
    stubSha = createHash("sha256").update(readFileSync(stubBin)).digest("hex");
  }, 120_000);

  // One probe of a home holding the pinned stub and the auth word key: usage ignores the word. as replaces the spawn.
  type As = { spawn?: (home: string, args: string[], opts: SpawnOptions) => ChildProcess; limits?: Partial<typeof LIMITS> };
  async function probe(change: (home: string) => void, stub: object = {}, as: As = {}) {
    const home = makeHome();
    // The stub reads stub.json two dirs above its own path.
    mkdirSync(join(home, "bin"));
    linkSync(stubBin, join(home, "bin", "agy"));
    writeFileSync(join(home, ".agents", "gemini-agy"), `path=${join(home, "bin", "agy")}\nsha256=${stubSha}\nversion=1.5.15-stub\n`, { mode: 0o600 });
    writeFileSync(authFile(home), "key\n", { mode: 0o600 });
    writeFileSync(join(home, "stub.json"), JSON.stringify(stub));
    change(home);
    const out: string[] = [];
    let spawns = 0;
    const code = await usage([], {
      home, uid: UID, now: () => Date.now(), timers: { set: (fn, ms) => setTimeout(fn, ms), clear: (h) => clearTimeout(h as ReturnType<typeof setTimeout>) },
      limits: { ...LIMITS, grace: 300, ...as.limits }, signals: () => {}, input: () => {}, out: (line) => out.push(line), env: { WORKER_PATH: "/usr/bin:/bin" },
      spawn: (file, args, opts) => {
        spawns++;
        return as.spawn ? as.spawn(home, args, opts) : spawn(file, args, opts);
      },
    });
    const dir = join(subHome(home), "stub");
    const recs = existsSync(dir) ? readdirSync(dir).filter((f) => /^[0-9]+\.json$/.test(f)) : [];
    return { code, out, spawns, rec: recs.length === 1 ? JSON.parse(readFileSync(join(dir, recs[0]), "utf8")) : undefined, sub: subHome(home) };
  }

  test("usage probes the subscription home from a fresh dir it then removes: two lines and exit 0, or note login and exit 3, or a refusal and exit 4", async () => {
    const ok = await probe(() => {});
    expect([ok.code, ok.out]).toEqual([0, [`week 99 ${epoch("2026-12-06T22:04:16Z")}`, `session 99 ${epoch("2026-11-30T03:04:16Z")}`]]);
    const r = ok.rec;
    expect([r.args, r.env.HOME, dirname(r.cwd), r.cwd.startsWith(join(ok.sub, ".usage-")), existsSync(r.cwd), r.login, r.envNames.includes("GEMINI_API_KEY")]).toEqual([
      ["-p", "/usage"], ok.sub, ok.sub, true, false, "file", false,
    ]);
    const failed = await probe(() => {}, { usage: "login" });
    const absent = await probe((h) => unlinkSync(login(h)));
    const hooks = await probe((h) => {
      mkdirSync(join(subHome(h), ".gemini", "config"));
      writeFileSync(join(subHome(h), ".gemini", "config", "hooks.json"), "{}");
    });
    expect([failed.code, failed.out, failed.spawns]).toEqual([3, ["note login"], 1]);
    expect([absent.code, absent.out, absent.spawns]).toEqual([3, ["note login"], 0]);
    expect([hooks.code, hooks.out.length, hooks.out[0]?.startsWith("ERROR: ") && hooks.out[0].includes("hooks.json exists"), hooks.out[1]?.startsWith("NEXT: "), hooks.spawns]).toEqual([4, 2, true, true, 0]);
  }, 60_000);

  test("a probe ended first by its bound or its limit still gets the exec check's verdict, and reads nothing an unchecked or unpinned agy printed", async () => {
    // Still in bun's image, so the exec check waits it out: agy's sign-in failure, then a report past the bound.
    const loud = `const fs = require("node:fs"); fs.writeSync(2, "error: authentication failed or timed out\\n"); fs.writeSync(1, "x".repeat(${70 * 1024})); setTimeout(() => {}, 5000);`;
    const unchecked = await probe(() => {}, {}, { spawn: (_h, _a, opts) => spawn(process.execPath, ["-e", loud], { ...opts, argv0: process.execPath }) });
    // A copy of the stub is another file than the pinned one; it is exec'd only after the probe limit has ended the probe.
    const later = join(import.meta.dir, "fixtures", "exec-later.ts");
    const copied = await probe((h) => {
      copyFileSync(stubBin, join(h, "bin", "agy-copy"));
      chmodSync(join(h, "bin", "agy-copy"), 0o755);
    }, { usage: "login" }, {
      limits: { probe: 100 },
      spawn: (h, args, opts) => spawn(process.execPath, [later, "300", join(h, "bin", "agy-copy"), ...args], { ...opts, argv0: process.execPath }),
    });
    expect([unchecked.code, unchecked.out, copied.code, copied.out[0], copied.out[1]?.startsWith("NEXT: ")]).toEqual([
      1, ["note error"], 4, "ERROR: agy did not run from the approved file", true,
    ]);
  }, 60_000);
});
