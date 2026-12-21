// Nothing here reads a file: agy.ts reads the login only through its own checked open.
import { existsSync, lstatSync, rmSync, type Stats, symlinkSync, unlinkSync, writeFileSync } from "node:fs";
import { basename, join } from "node:path";

export const LOGIN_MAX = 64 * 1024;
const LOGIN_DIR = join(".gemini", "antigravity-cli");
export const subHome = (home: string) => join(home, ".gemini-accounts", "sub");
// agy reads and writes the second name where its home holds this empty file, which a sign-in on 1.6.1 makes, and the
// first name elsewhere, an older sign-in under 1.6.1 included.
const LEAVES = ["antigravity-oauth-token", "antigravity-oauth-token-unified"];
const UNIFIED = join(".gemini", "antigravity-unified-session");
const loginPaths = (base: string) => LEAVES.map((leaf) => join(base, LOGIN_DIR, leaf));
export const loginPath = (base: string) => loginPaths(base)[existsSync(join(base, UNIFIED)) ? 1 : 0];
// The name agy does not read now, when a file is there: an earlier sign-in's login, which may still be valid.
export const spareLogin = (home: string) => loginPaths(subHome(home)).find((p) => p !== loginPath(subHome(home)) && lstatSync(p, { throwIfNoEntry: false })?.isFile());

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

// The subscription home's login once its dirs and the file pass; ~/.gemini-accounts and sub are real dirs of uid, sub
// is closed to group and others, and the login is a regular file under loginRule.
export function findLogin(home: string, uid: number): { login: string } | Miss {
  const sub = subHome(home);
  const accounts = realDir(join(home, ".gemini-accounts"), uid);
  if ("why" in accounts) return accounts;
  const top = realDir(sub, uid);
  if ("why" in top) return top;
  if (top.mode & 0o077) return { why: `${sub} is open to group or others`, absent: false };
  const dirs = loginDirs(sub, uid);
  if ("why" in dirs) return dirs;
  const login = loginPath(sub);
  const st = lstatSync(login, { throwIfNoEntry: false });
  if (!st) return { why: `${login} does not exist`, absent: true };
  const why = st.isSymbolicLink() ? "is a link" : st.isFile() ? loginRule(uid)(st) : "is not a regular file";
  return why ? { why: `${login} ${why}`, absent: false } : { login };
}

// leaves: both names, since a turn's agy can write either; the link is at leaf.
export type LoginLink = { leaf: string; leaves: string[]; uid: number; dirs: Dir[] };

// The first of the three dirs that is no longer the real dir the link was made in: through it the leaf's name reaches
// another dir, where even a link is not ours and a file can be the login itself.
const moved = (h: LoginLink) =>
  h.dirs.find((d) => {
    const now = realDir(d.path, h.uid);
    return "why" in now || now.dev !== d.dev || now.ino !== d.ino;
  });

// Each name that is a regular file under the link's own dirs, as a refresh by rename would leave it.
export const copiesAt = (h: LoginLink) => (moved(h) ? [] : h.leaves.filter((p) => lstatSync(p, { throwIfNoEntry: false })?.isFile()));

// At both names, nothing goes unless the three dirs are unmoved; then a link or a file goes. Never throws; anything it
// leaves comes back as a note.
export function dropLogin(h: LoginLink): string | undefined {
  const drop = (leaf: string) => {
    try {
      const m = moved(h);
      if (m) return `${leaf} is left in place: ${m.path} is no longer the real dir the link was made in`;
      const st = lstatSync(leaf, { throwIfNoEntry: false });
      if (!st) return undefined;
      if (!st.isSymbolicLink() && !st.isFile()) return `${leaf} is left in place: it is neither a link nor a file`;
      unlinkSync(leaf);
      return undefined;
    } catch (e) {
      return `${leaf} is left in place: ${(e as { code?: string }).code ?? "error"}`;
    }
  };
  return h.leaves.map(drop).filter(Boolean).join("; ") || undefined;
}

// Before a turn's spawn: priv's three dirs must be real dirs of uid, and what a killed turn left at the leaf goes by
// dropLogin's rule, so a throw here refuses the turn with nothing sent. The link takes the login's own name, and
// UNIFIED is made or removed to match, so agy looks for the name it finds.
export function linkLogin(priv: string, login: string, uid: number): LoginLink {
  const dirs = loginDirs(priv, uid);
  if ("why" in dirs) throw new Error(dirs.why);
  const h = { leaf: join(priv, LOGIN_DIR, basename(login)), leaves: loginPaths(priv), uid, dirs };
  const left = dropLogin(h);
  if (left) throw new Error(left);
  const mark = join(priv, UNIFIED);
  rmSync(mark, { force: true });
  if (basename(login) === LEAVES[1]) writeFileSync(mark, "", { flag: "wx", mode: 0o600 });
  symlinkSync(login, h.leaf);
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
