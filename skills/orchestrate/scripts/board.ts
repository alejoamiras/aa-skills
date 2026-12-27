#!/usr/bin/env bun
// The orchestrator's decisions log and project page. page/example/ holds a valid record of every kind.
//   board.ts decide <folder> [file]            checks one decision (stdin without a file), sets its id (its name as words
//                                              with hyphens) and the time, appends it to <folder>/decisions.jsonl
//   board.ts build <folder> [--page <file>]    checks dag.json, decisions.jsonl and report.json (if present), writes
//                                              site/ and prints the files that changed since the last build
// Exit 1 lists every problem and changes nothing; exit 2 is a wrong call.
import {
  appendFileSync, closeSync, existsSync, mkdirSync, openSync, readFileSync, renameSync, rmSync, writeFileSync,
} from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

type Rec = Record<string, any>;
const PAGE = join(import.meta.dir, "../page/index.html");
const FAMILIES = ["codex", "claude", "gemini"];
const KINDS = ["planning", "architecture", "product", "security", "spend"];
const DECISION_KEYS = "id at name lane kind question options choice why by votes undo revisit replaces".split(" ");
const PART_KEYS = "id title needs gate status note worker tier eta started finished evidence".split(" ");
const NODE_KEYS = [...PART_KEYS, "track", "kind", "intent", "parts"];
const DAG_KEYS = "title goal promises start approved needs_owner tracks nodes updated".split(" ");

class Refused extends Error {}
const refuse = (problems: string[]) => { if (problems.length) throw new Refused(problems.join("\n")); };
const text = (x: unknown): x is string => typeof x === "string" && x.trim() !== "";
const list = (x: unknown): any[] => (Array.isArray(x) ? x : []);
const obj = (x: unknown): x is Rec => typeof x === "object" && x !== null && !Array.isArray(x);
const time = (x: unknown): x is string =>
  typeof x === "string" && /^\d{4}-\d\d-\d\dT[\d:.]+Z$/.test(x) && !Number.isNaN(Date.parse(x));
const oneOf = (x: unknown, all: string[]) => typeof x === "string" && all.includes(x);
const begun = (x: any) => oneOf(x?.status, ["working", "done"]) || x?.started != null;
const isId = (x: unknown): x is string => typeof x === "string" && x.length <= 40 && /^(?=.*[a-z]{3})[a-z0-9]+(-[a-z0-9]+)*$/.test(x);
const now = () => new Date().toISOString().replace(/\.\d+Z$/, "Z");

function json(file: string): any {
  try { return JSON.parse(readFileSync(file, "utf8")); } catch (e) { throw new Refused(`${file}: ${(e as Error).message}`); }
}

// The accounts' names and e-mail addresses, from the usage tools' cached output: "-" is an unknown one, main and sub are slots.
function accounts(): string[] {
  const names = new Set<string>();
  for (const tool of ["claude-usage", "codex-usage"]) {
    if (!Bun.which(tool)) continue;
    const r = Bun.spawnSync([tool, "--json", "--cached"], { stderr: "ignore" });
    let rows: unknown;
    try { rows = JSON.parse(r.stdout.toString()); } catch { /* no snapshot yet */ }
    if (!Array.isArray(rows)) {
      console.error(`board: ${tool} has no cached accounts, so its names are not checked`);
      continue;
    }
    for (const n of rows.flatMap((row) => [row?.account, row?.email])) if (text(n) && !["main", "sub", "-"].includes(n)) names.add(n);
  }
  return [...names];
}

function privateText(where: string, value: unknown): string[] {
  const s = JSON.stringify(value);
  const word = (n: string) => new RegExp(`(?<![\\w-])${n.replace(/[^\w ]/g, "\\$&")}(?![\\w-])`, "i").test(s);
  return [
    ...(s.includes(homedir()) || /\/(home|Users)\/\w/.test(s) ? [`${where}: holds a path under a home folder`] : []),
    ...(accounts().some(word) ? [`${where}: holds an account's name or e-mail address`] : []),
  ];
}

const inWords = (name: unknown) =>
  String(name).normalize("NFKD").replace(/[\p{M}'’]/gu, "").toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");

// Only a decision that replaces the one with its name finds the id taken: decisionProblems refuses any other.
function decisionId(d: Rec, earlier: Rec[]): string {
  const id = inWords(d.name);
  const taken = (x: string) => earlier.some((e) => e?.id === x);
  if (!taken(id)) return id;
  for (let n = 2; ; n++) if (!taken(`${id}-${n}`)) return `${id}-${n}`;
}

function decisionProblems(d: unknown, earlier: Rec[]): string[] {
  if (!obj(d)) return ["a decision is one JSON object"];
  const p: string[] = [];
  const need = (ok: boolean, why: string) => { if (!ok) p.push(why); };
  const ids = list(d.options).map((o) => o?.id);
  for (const k of Object.keys(d)) need(DECISION_KEYS.includes(k), `unknown field ${k}`);
  const words = text(d.name) ? d.name.match(/\S*[a-z0-9]\S*/gi)?.length ?? 0 : 0;
  need(words >= 2 && words <= 4 && d.name.length <= 30 && isId(inWords(d.name)), 'name: two to four plain words, at most 30 characters, such as "Date picker"');
  const same = earlier.findLast((e) => inWords(e?.name) === inWords(d.name)) ?? earlier.find((e) => e?.id === inWords(d.name));
  need(!same || d.replaces === same.id, `name: ${same?.id} has it already; choose another, or replace that decision`);
  need(typeof d.lane === "string" && /^[A-Za-z0-9][\w.-]*$/.test(d.lane), "lane: project, or the id of a step, a part or a lane");
  need(oneOf(d.kind, KINDS), `kind: one of ${KINDS.join(", ")}`);
  need(oneOf(d.by, ["panel", "owner", "open"]), "by: panel, owner or open");
  need(oneOf(d.undo, ["cheap", "costly", "one-way"]), "undo: cheap, costly or one-way");
  need(text(d.question), "question: missing");
  need(text(d.why), "why: missing");
  need(ids.length >= 2, "options: two or more");
  need(ids.every((i) => typeof i === "string" && /^\w{1,8}$/.test(i)) && new Set(ids).size === ids.length, "options: each needs a short id of its own");
  need(ids.includes(d.choice), "choice: the id of one of the options");
  for (const o of list(d.options)) {
    need(text(o?.text), `option ${o?.id}: text is missing`);
    need(o?.id === d.choice || text(o?.why_not), `option ${o?.id}: say in why_not why it lost`);
  }
  if (d.by === "panel" || d.votes !== undefined) {
    const votes = obj(d.votes) ? d.votes : {};
    need(Object.keys(votes).length === FAMILIES.length && FAMILIES.every((f) => f in votes), `votes: one each for ${FAMILIES.join(", ")}`);
    for (const [f, v] of Object.entries(votes)) need([...ids, "unavailable", "not counted"].includes(v), `votes.${f}: an option's id, "unavailable" or "not counted"`);
    if (d.by === "panel") need(Object.values(votes).filter((v) => v === d.choice).length >= 2, "by: the panel decides with two votes for the choice; without them it is open");
  }
  need(d.undo === "cheap" || text(d.revisit), "revisit: say what would reopen a choice that is not cheap to undo");
  if (d.replaces !== undefined) {
    need(earlier.some((e) => e?.id === d.replaces), `replaces: there is no earlier ${d.replaces}`);
    const by = earlier.find((e) => e?.replaces === d.replaces);
    need(!by, `replaces: ${d.replaces} was already replaced by ${by?.id}`);
  }
  return p;
}

function readDecisions(folder: string): Rec[] {
  const file = join(folder, "decisions.jsonl");
  const all: Rec[] = [];
  const problems: string[] = [];
  if (!existsSync(file)) return all;
  for (const [i, line] of readFileSync(file, "utf8").split("\n").entries()) {
    if (line.trim() === "") continue;
    let d: any;
    try { d = JSON.parse(line); } catch { problems.push(`decisions.jsonl line ${i + 1}: not JSON`); continue; }
    const bad = decisionProblems(d, all);
    if (obj(d) && d.id !== decisionId(d, all)) bad.push(`its id is not ${decisionId(d, all)}`);
    if (!time(d?.at)) bad.push("at: not a UTC time");
    problems.push(...bad.map((b) => `decisions.jsonl line ${i + 1}: ${b}`));
    all.push(d);
  }
  refuse(problems);
  return all;
}

// The log only grows: what is published stays at its place.
function rewritten(log: Rec[], published: Rec[]): string[] {
  return published.flatMap((old, i) => (Bun.deepEquals(log[i], old) ? [] : [`decision ${old.id}: gone, moved or changed since the last build; put it back, and log one that replaces it`])).slice(0, 1);
}

// Two decisions logged at once would take the same id, and two builds could publish one's steps with the other's decisions.
async function locked(folder: string, work: () => void) {
  const lock = join(folder, ".lock");
  for (let i = 0; ; i++) {
    try { closeSync(openSync(lock, "wx")); break; } catch (e) { if ((e as NodeJS.ErrnoException).code !== "EEXIST") throw e; }
    if (i === 50) throw new Refused(`another board.ts holds ${lock}; remove it if none is running`);
    await Bun.sleep(100);
  }
  try { work(); } finally { rmSync(lock, { force: true }); }
}

async function decide(folder: string, file?: string) {
  const raw = file ? readFileSync(file, "utf8") : await Bun.stdin.text();
  let d: any;
  try { d = JSON.parse(raw); } catch (e) { throw new Refused(`not one JSON object: ${(e as Error).message}`); }
  await locked(folder, () => {
    const earlier = readDecisions(folder);
    const problems = decisionProblems(d, earlier);
    if (obj(d) && ("id" in d || "at" in d)) problems.push("id and at: leave them out, this command sets them");
    const out = join(folder, "site", "decisions.json");
    const id = decisionId(obj(d) ? d : {}, earlier);
    refuse([...problems, ...rewritten(earlier, existsSync(out) ? json(out) : []), ...privateText("the decision", [id, d])]);
    const log = join(folder, "decisions.jsonl");
    // An editor may have dropped the last newline.
    const cut = existsSync(log) && !/(^|\n)$/.test(readFileSync(log, "utf8"));
    appendFileSync(log, `${cut ? "\n" : ""}${JSON.stringify({ id, at: now(), ...d })}\n`);
    console.log(id);
  });
}

// Every id reachable through needs, itself excluded unless it is on a cycle.
function upstream(id: string, items: Map<string, Rec>): Set<string> {
  const seen = new Set<string>();
  const queue = [...list(items.get(id)?.needs)];
  for (let n = queue.pop(); n !== undefined; n = queue.pop()) {
    if (seen.has(n)) continue;
    seen.add(n);
    queue.push(...list(items.get(n)?.needs));
  }
  return seen;
}

// items: all that n may need. For a part, only the parts of its own step.
function itemProblems(id: string, n: Rec, items: Map<string, Rec>, keys: string[], build: boolean): string[] {
  const p: string[] = [];
  const need = (ok: boolean, why: string) => { if (!ok) p.push(`${id}: ${why}`); };
  const running = n.status === "working" || n.status === "done";
  for (const k of Object.keys(n)) need(keys.includes(k), `unknown field ${k}`);
  need(text(n.title) && n.title.length <= 40, "title: missing, or over 40 characters");
  need(oneOf(n.status, ["planned", "working", "blocked", "done", "dropped"]), `unknown status ${n.status}`);
  need(n.tier == null || (build && oneOf(n.tier, ["none", "light", "mid", "deep"])), "tier: none, light, mid or deep, and only where something is built");
  need(n.note == null || (typeof n.note === "string" && n.note.length <= 160), "note: at most 160 characters, what is true now");
  need([n.started, n.finished].every((t) => t == null || time(t)), "started and finished: UTC times");
  need(n.status !== "blocked" || text(n.note), "blocked without a note that says on what");
  const e = n.evidence;
  const proven = text(e?.proof) && text(e?.result) && (!build || /^[0-9a-f]{7,40}$/.test(e?.commit));
  need(n.status !== "done" || proven, "done without evidence (proof, result, and the commit of what was built)");
  need(n.needs == null || Array.isArray(n.needs), "needs: a list of ids");
  for (const m of list(n.needs)) {
    need(items.has(m), `needs unknown ${m}`);
    need(!running || !items.has(m) || oneOf(items.get(m)?.status, ["done", "dropped"]), `${n.status} while ${m} is ${items.get(m)?.status}`);
  }
  need(!upstream(id, items).has(id), "is on a cycle");
  return p;
}

function dagProblems(dag: unknown, decisions: Rec[], last: { dag: Rec; decisions: Rec[] } | null): string[] {
  if (!obj(dag) || !list(dag.nodes).every(obj)) return ["dag.json is not an object whose nodes are objects"];
  const p: string[] = [];
  const need = (ok: boolean, why: string) => { if (!ok) p.push(why); };
  const nodes = new Map<string, Rec>(list(dag.nodes).map((n) => [n.id, n]));
  const steps = list(dag.nodes).flatMap((n) => [n, ...list(n.parts)]).map((x) => x?.id);
  const ids = [...steps, ...list(dag.tracks).map((x) => x?.id), ...list(dag.promises).map((x) => x?.id)];
  for (const [i, id] of ids.entries()) { // project is the lane of a decision about all of it; the page's own addresses start with decision- and x-
    need(isId(id) && !/^(project$|decision-|x-)/.test(id), `id ${id}: a few lower-case words joined by hyphens, at most 40 characters; not "project", and not starting with "decision-" or "x-"`);
    need(ids.indexOf(id) === i, `id ${id}: used twice`);
  }
  for (const k of Object.keys(dag)) need(DAG_KEYS.includes(k), `unknown field ${k}`);
  need(text(dag.title) && text(dag.goal) && list(dag.tracks).every((t) => text(t?.title)), "title, goal, or a track's title: missing");
  need(list(dag.promises).length > 0 && [...dag.promises].every((x: any) => text(x?.text)), "promises: at least one, each with its text");
  const started = (s: any) => text(s?.repo) && /^[0-9a-f]{40}$/.test(s?.commit);
  need(list(dag.start).length > 0 && dag.start.every(started), "start: each repository with its full starting commit");
  need(dag.approved == null || (oneOf(dag.approved.by, ["owner", "panel"]) && time(dag.approved.at)), "approved: by (owner or panel) and at");
  const waits = (w: any) => text(w?.what) && w.what.length <= 80 && time(w.since) && Array.isArray(w.blocks) && w.blocks.every((b: any) => steps.includes(b));
  need(dag.needs_owner == null || (Array.isArray(dag.needs_owner) && dag.needs_owner.every(waits)), "needs_owner: a list, each with what (at most 80 characters), since, and blocks (steps or parts)");
  for (const [id, n] of nodes) {
    const bad = (ok: boolean, why: string) => need(ok, `${id}: ${why}`);
    p.push(...itemProblems(id, n, nodes, NODE_KEYS, n.kind === "build"));
    bad(list(dag.tracks).some((t) => t?.id === n.track), `unknown track ${n.track}`);
    bad(oneOf(n.kind, ["build", "research", "setup", "owner", "audit"]), `unknown kind ${n.kind}`);
    bad(text(n.intent) && n.needs != null, "intent or needs: missing");
    bad(n.parts == null || Array.isArray(n.parts), "parts: a list");
    bad(!oneOf(n.status, ["working", "done"]) || text(n.gate), `${n.status} without a gate`);
    bad(n.status !== "done" || time(n.finished), "done without a finish time");
    bad(n.kind !== "build" || dag.approved != null || ![n, ...list(n.parts)].some(begun), "begun before the graph is approved");
    const parts = new Map<string, Rec>(list(n.parts).map((x) => [x?.id, x]));
    const unmet = list(n.needs).filter((m) => nodes.has(m) && !oneOf(nodes.get(m)?.status, ["done", "dropped"]));
    for (const [pid, x] of parts) {
      if (!obj(x)) { p.push(`${id}: a part is not an object`); continue; }
      p.push(...itemProblems(pid, x, parts, PART_KEYS, n.kind === "build"));
      bad(!oneOf(n.status, ["done", "dropped"]) || oneOf(x.status, ["done", "dropped"]), `${n.status} while its part ${pid} is ${x.status}`);
      // Work already begun goes on when what it needs is reopened; nothing new starts.
      bad(unmet.length === 0 || !begun(x) || list(last?.dag.nodes).some((o) => list(o.parts).some((q) => q.id === pid && begun(q))), `its part ${pid} started while ${unmet.join(", ")} is not done`);
      bad(n.status !== "planned" || (oneOf(x.status, ["planned", "dropped"]) && x.started == null), `planned, but its part ${pid} has started`);
    }
  }
  const end = list(dag.nodes).at(-1);
  // A dropped step holds nothing up, so what lies behind it could still be open when the audit runs.
  const active = new Map([...nodes].filter(([, n]) => n.status !== "dropped"));
  const audited = upstream(end?.id, active);
  const missed = [...active.values()].filter((n) => n.kind === "build" && !audited.has(n.id)).map((n) => n.id);
  const misses = missed.length ? `; it misses ${missed.join(", ")}` : "";
  need(end?.kind === "audit" && end.status !== "dropped" && !misses, `the last node must be an audit that depends on every build node${misses}`);
  const inForce = decisions.filter((d) => d.by !== "open" && !decisions.some((x) => x.replaces === d.id));
  const fresh = inForce.filter((d) => !last?.decisions.some((x) => x.id === d.id));
  for (const old of list(last?.dag.nodes)) {
    const n = nodes.get(old.id);
    need(!!n, `${old.id}: gone since the last build; mark it dropped instead`);
    for (const { id } of list(old.parts)) need(list(n?.parts).some((x) => x?.id === id), `${id}: gone from ${old.id} since the last build; mark it dropped there instead`);
    const settled = !n || !text(old.gate) || n.gate === old.gate || fresh.some((d) => d.lane === old.id);
    need(settled, `${old.id}: its gate changed, and no settled decision with the lane ${old.id} was logged since the last build`);
  }
  return p;
}

function reportProblems(r: unknown, dag: Rec): string[] {
  if (!obj(r)) return ["report.json is not an object"];
  const p: string[] = [];
  const need = (ok: boolean, why: string) => { if (!ok) p.push(`report.json: ${why}`); };
  const sentences = (x: unknown) => Array.isArray(x) && x.every(text);
  const ids = (x: unknown) => JSON.stringify(list(x).map((y) => y?.id).sort());
  need(text(r.outcome), "outcome is missing");
  need(ids(r.promises) === ids(dag.promises), "promises: one entry for each promise of dag.json");
  for (const x of list(r.promises)) need(oneOf(x?.met, ["yes", "partly", "no"]) && text(x?.proof), `promise ${x?.id}: met (yes, partly or no) and its proof`);
  for (const k of ["went_well", "went_badly", "left"]) need(sentences(r[k]), `${k}: a list of sentences`);
  const lane = (l: any) => text(l?.lane) && Array.isArray(l.prs) && typeof l.hours === "number" && (l.usd === null || typeof l.usd === "number");
  need(Array.isArray(r.lanes) && r.lanes.every(lane), "lanes: lane, prs, hours, and usd or null");
  need(text(r.audit?.by) && time(r.audit?.at) && sentences(r.audit?.not_rerun), "audit: by, at and not_rerun");
  return p;
}

function build(folder: string, page: string) {
  const site = join(folder, "site");
  const [lastDag, lastDecisions] = [join(site, "dag.json"), join(site, "decisions.json")];
  const dag = json(join(folder, "dag.json"));
  const decisions = readDecisions(folder);
  // A first build cut short can leave the graph without the decisions: then none of them counts as new.
  const last = existsSync(lastDag) ? { dag: json(lastDag), decisions: existsSync(lastDecisions) ? json(lastDecisions) : decisions } : null;
  const reported = existsSync(join(folder, "report.json"));
  const report = reported ? json(join(folder, "report.json")) : null;
  const gone = !reported && existsSync(join(site, "report.json"));
  refuse([
    ...dagProblems(dag, decisions, last),
    ...rewritten(decisions, existsSync(lastDecisions) ? json(lastDecisions) : []),
    ...(reported ? reportProblems(report, dag) : []),
    ...(gone ? ["report.json was published and is gone: put it back, corrected"] : []),
    ...privateText("the project's files", [dag, decisions, report]),
    ...(existsSync(page) ? [] : [`no page to publish: ${page} does not exist`]),
  ]);
  const files: [string, string][] = [["index.html", readFileSync(page, "utf8")], ["decisions.json", JSON.stringify(decisions)]];
  if (reported) files.push(["report.json", JSON.stringify(report)]);
  const changed = files.filter(([f, s]) => !existsSync(join(site, f)) || readFileSync(join(site, f), "utf8") !== s);
  // The page dates its data by updated, so any change moves it.
  const same = changed.length === 0 && last && JSON.stringify({ ...dag, updated: last.dag.updated }) === JSON.stringify(last.dag);
  if (same) return console.log("nothing changed since the last build");
  // First, so that a build cut short never leaves a decision published without the gate it changed.
  changed.unshift(["dag.json", JSON.stringify({ ...dag, updated: now() })]);
  mkdirSync(site, { recursive: true });
  for (const [f, s] of changed) writeFileSync(join(site, `.${f}.${process.pid}`), s);
  for (const [f] of changed) renameSync(join(site, `.${f}.${process.pid}`), join(site, f));
  console.log(changed.map(([f]) => f).join("\n"));
}

const [cmd, folder, ...rest] = process.argv.slice(2);
try {
  if (cmd === "decide" && folder && rest.length <= 1) await decide(folder, rest[0]);
  else if (cmd === "build" && folder && (rest.length === 0 || (rest.length === 2 && rest[0] === "--page"))) await locked(folder, () => build(folder, rest[1] ?? PAGE));
  else { console.error("usage: board.ts decide <folder> [file] | build <folder> [--page <file>]"); process.exit(2); }
} catch (e) {
  if (!(e instanceof Refused) && !(e as NodeJS.ErrnoException).code) throw e;
  console.error(`board: refused\n${(e as Error).message}`);
  process.exit(1);
}
