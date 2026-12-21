// Nothing here reads a file: agy.ts reads the login only through its own checked open.
import { existsSync, lstatSync, readdirSync, rmSync, type Stats, symlinkSync, unlinkSync, writeFileSync } from "node:fs";
import { basename, join } from "node:path";

export const LOGIN_MAX = 64 * 1024;
const LOGIN_DIR = join(".gemini", "antigravity-cli");
export const subHome = (home: string) => join(home, ".gemini-accounts", "sub");
// agy keeps the login as antigravity-oauth-token, or, where a sign-in on 1.6.1 left the empty UNIFIED in the home, as
// antigravity-oauth-token-unified. It has renamed it before and may again, so every name like it holds a login's text,
// and a private home gets the subscription home's names and marker, for whichever agy runs there to choose from.
export const LEAVES = ["antigravity-oauth-token", "antigravity-oauth-token-unified"];
export const UNIFIED = join(".gemini", "antigravity-unified-session");
export const loginsIn = (base: string) => readdirSync(join(base, LOGIN_DIR)).filter((n) => n.includes("oauth-token")).sort().map((n) => join(base, LOGIN_DIR, n));

export const loginRule = (uid: number) => (st: Pick<Stats, "uid" | "mode" | "size">) =>
  st.uid !== uid ? `is not owned by uid ${uid}` : (st.mode & 0o777) !== 0o600 ? "is not mode 600" : st.size < 1 || st.size > LOGIN_MAX ? `is empty or over ${LOGIN_MAX} bytes` : undefined;

type Dir = { path: string; dev: number; ino: number; mode: number };
// absent: the owner has not signed in, which callers report apart from a refusal.
export type Miss = { why: string; absent: boolean };

function realDir(path: string, uid: number): Dir | Miss {
  const st = lstatSync(path, { throwIfNoEntry: false });
  if (!st) return { why: `${path} does not exist`, absent: true };
  if (!st.isDirectory()) return { why: `${path} is not a real directory`, absent: false };
  if (st.uid !== uid) return { why: `${path} is not owned by uid ${uid}`, absent: false };
  return { path, dev: st.dev, ino: st.ino, mode: st.mode };
}

// base and the two dirs that hold its login, each a real dir of uid: a link among them would aim the engine's unlink
// or read at the real login. Hardening against the engine deleting the login; a process of this uid can still race it.
function loginDirs(base: string, uid: number): Dir[] | Miss {
  const dirs: Dir[] = [];
  for (const sub of ["", ".gemini", LOGIN_DIR]) {
    const d = realDir(join(base, sub), uid);
    if ("why" in d) return d;
    dirs.push(d);
  }
  return dirs;
}

// The subscription home's logins once its dirs and files pass: ~/.gemini-accounts and sub are real dirs of uid, sub is
// closed to group and others, and each of LEAVES there is a regular file under loginRule. A file of another such name,
// a refresh's temp or a later agy's login, counts when it passes too, and is passed over when it does not; temps alone
// are no login.
export function findLogins(home: string, uid: number): { logins: string[] } | Miss {
  const sub = subHome(home);
  const accounts = realDir(join(home, ".gemini-accounts"), uid);
  if ("why" in accounts) return accounts;
  const top = realDir(sub, uid);
  if ("why" in top) return top;
  if (top.mode & 0o077) return { why: `${sub} is open to group or others`, absent: false };
  const dirs = loginDirs(sub, uid);
  if ("why" in dirs) return dirs;
  let found: string[];
  try {
    found = loginsIn(sub);
  } catch (e) {
    return { why: `${join(sub, LOGIN_DIR)} cannot be listed (${(e as { code?: string }).code ?? "error"})`, absent: false };
  }
  const logins: string[] = [];
  for (const path of found) {
    const st = lstatSync(path, { throwIfNoEntry: false });
    if (!st) continue;
    const why = st.isSymbolicLink() ? "is a link" : st.isFile() ? loginRule(uid)(st) : "is not a regular file";
    if (!why) logins.push(path);
    else if (LEAVES.includes(basename(path))) return { why: `${path} ${why}`, absent: false };
  }
  return logins.some(isLeaf) ? { logins } : { why: `${join(sub, LOGIN_DIR)} holds no login`, absent: true };
}

// A refresh's temp has a dot and a suffix. It is never linked: a refresh writing through that link would leave its new
// login in the subscription home.
export const isLeaf = (path: string) => !basename(path).includes(".");

// names: every one linked, which a drop removes even where it cannot list the dir.
export type LoginLinks = { base: string; uid: number; dirs: Dir[]; names: string[] };

// The first of the three dirs that is no longer the real dir the links were made in: through it a login's name reaches
// another dir, where even a link is not ours and a file can be the login itself.
const moved = (h: LoginLinks) =>
  h.dirs.find((d) => {
    const now = realDir(d.path, h.uid);
    return "why" in now || now.dev !== d.dev || now.ino !== d.ino;
  });

// Each login name that is a regular file under the links' own dirs, as a refresh by rename would leave it.
export const copiesAt = (h: LoginLinks) => (moved(h) ? [] : loginsIn(h.base).filter((p) => lstatSync(p, { throwIfNoEntry: false })?.isFile()));

// Every login name in the private home goes, a link or a file, unless one of the three dirs moved. Never throws;
// anything it leaves comes back as a note.
export function dropLogins(h: LoginLinks): string | undefined {
  const at = join(h.base, LOGIN_DIR);
  const code = (e: unknown) => (e as { code?: string }).code ?? "error";
  const drop = (path: string) => {
    try {
      const m = moved(h);
      if (m) return `${path} is left in place: ${m.path} is no longer the real dir the link was made in`;
      const st = lstatSync(path, { throwIfNoEntry: false });
      if (!st) return undefined;
      if (!st.isSymbolicLink() && !st.isFile()) return `${path} is left in place: it is neither a link nor a file`;
      unlinkSync(path);
      return undefined;
    } catch (e) {
      return `${path} is left in place: ${code(e)}`;
    }
  };
  const notes: (string | undefined)[] = [];
  let paths: string[];
  try {
    const m = moved(h);
    if (m) return `a login under ${at} is left in place: ${m.path} is no longer the real dir the link was made in`;
    paths = loginsIn(h.base);
  } catch (e) {
    // A command can close the dir to listing and leave it writable: every link made and the known names go anyway.
    notes.push(`${at} cannot be listed (${code(e)}), so a file agy left there under another name may remain`);
    paths = [...new Set([...LEAVES, ...h.names])].map((n) => join(at, n));
  }
  return [...notes, ...paths.map(drop)].filter(Boolean).join("; ") || undefined;
}

// Before a turn's spawn: priv's three dirs must be real dirs of uid, and what a killed turn left there goes by
// dropLogins' rule, so a throw here refuses the turn with nothing sent.
export function linkLogins(priv: string, home: string, logins: string[], uid: number): LoginLinks {
  const dirs = loginDirs(priv, uid);
  if ("why" in dirs) throw new Error(dirs.why);
  const names = logins.filter(isLeaf).map((login) => basename(login));
  const h = { base: priv, uid, dirs, names };
  const left = dropLogins(h);
  if (left) throw new Error(left);
  const mark = join(priv, UNIFIED);
  rmSync(mark, { force: true });
  if (existsSync(join(subHome(home), UNIFIED))) writeFileSync(mark, "", { flag: "wx", mode: 0o600 });
  try {
    for (const login of logins.filter(isLeaf)) symlinkSync(login, join(priv, LOGIN_DIR, basename(login)));
  } catch (e) {
    // The caller gets nothing to drop, so a link already made goes here.
    const kept = dropLogins(h);
    throw kept ? new Error(`${(e as { code?: string }).code ?? "error"}; ${kept}`) : e;
  }
  return h;
}

// Every run of 16 or more characters a token can be written in; no format is parsed, so a format change splits the same.
export const splitPieces = (text: string) => text.split(/[^A-Za-z0-9._~+/=-]+/).filter((p) => p.length >= 16);

// left: percent of the window left; reset: epoch seconds, 0 for a window not started, which agy dates at the epoch.
export type Window = { left: number; reset: number };
export type Quota = { week: Window; session: Window };
const ROW = /^Gemini Models\t(Weekly|Five Hour) Limit Remaining\t(\d{1,3})%\t(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ)$/;

// The Gemini group's two windows from agy -p /usage, each exactly once, or nothing; every other line, the Claude and
// GPT group's included, is skipped.
export function parseUsage(text: string): Quota | undefined {
  const found: Partial<Quota> = {};
  for (const line of text.split("\n")) {
    const m = ROW.exec(line);
    if (!m) continue;
    const name = m[1] === "Weekly" ? "week" : "session";
    const ms = Date.parse(m[3]);
    // Date.parse rolls a day like 02-30 over, so only a date that prints back unchanged is one.
    const date = ms >= 0 && new Date(ms).toISOString() === m[3].replace("Z", ".000Z");
    if (found[name] || Number(m[2]) > 100 || !date) return undefined;
    found[name] = { left: Number(m[2]), reset: ms / 1000 };
  }
  return found.week && found.session ? { week: found.week, session: found.session } : undefined;
}
