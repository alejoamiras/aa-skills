import { afterAll, expect, test } from "bun:test";
import { chmodSync, cpSync, existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";

const ROOT = join(import.meta.dir, "..");
const BOARD = join(ROOT, "skills/orchestrate/scripts/board.ts");
const EXAMPLE = join(ROOT, "skills/orchestrate/page/example");
const S = mkdtempSync(join(tmpdir(), "board-"));
afterAll(() => rmSync(S, { recursive: true, force: true }));

// The only roster these runs see: no live account name reaches a test.
writeFileSync(join(S, "claude-usage"), `#!/bin/sh\necho '[{"account":"main","email":null},{"account":"spare-two","email":"someone@example.test"}]'\n`);
chmodSync(join(S, "claude-usage"), 0o755);
writeFileSync(join(S, "page.html"), "<p>stand-in</p>");

let n = 0;
const folder = (example = true) => {
  const f = join(S, `p${n++}`);
  if (example) cpSync(EXAMPLE, f, { recursive: true });
  else Bun.spawnSync(["mkdir", f]);
  return f;
};
function board(args: string[], stdin = "") {
  const r = Bun.spawnSync([process.execPath, BOARD, ...args], {
    stdin: Buffer.from(stdin), env: { PATH: `${S}:${dirname(process.execPath)}:/usr/bin:/bin`, HOME: "/srv/people/owner" },
  });
  return { code: r.exitCode, out: r.stdout.toString(), err: r.stderr.toString() };
}
const build = (f: string) => board(["build", f, "--page", join(S, "page.html")]);
const read = (f: string) => JSON.parse(readFileSync(f, "utf8"));

const decision = {
  lane: "S1", kind: "architecture", question: "Where does it keep the key?",
  options: [{ id: "a", text: "In memory", why_not: "A restart loses it" }, { id: "b", text: "Sealed on disk" }],
  choice: "b", why: "A restart must not lose it.", by: "panel", votes: { codex: "b", claude: "b", gemini: "unavailable" },
  undo: "costly", revisit: "A key service exists",
};

test("decide gives each decision the next id and the time, and appends it", () => {
  const f = folder(false);
  expect(board(["decide", f], JSON.stringify(decision))).toMatchObject({ code: 0, out: "D1\n" });
  const file = join(S, "d.json");
  writeFileSync(file, JSON.stringify({ ...decision, by: "owner", votes: undefined, replaces: "D1" }));
  expect(board(["decide", f, file]).out).toBe("D2\n");
  const log = readFileSync(join(f, "decisions.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l));
  expect(log).toMatchObject([{ id: "D1", ...decision }, { id: "D2", replaces: "D1" }]);
  expect(Date.now() - Date.parse(log[1].at)).toBeLessThan(60_000);
});

test("decisions logged at the same moment each get an id of their own", async () => {
  const f = folder(false);
  const one = join(S, "same.json");
  writeFileSync(one, JSON.stringify(decision));
  await Promise.all(Array.from({ length: 5 }, () => Bun.spawn([process.execPath, BOARD, "decide", f, one], { env: { PATH: S }, stdout: "ignore" }).exited));
  expect(readFileSync(join(f, "decisions.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l).id)).toEqual(["D1", "D2", "D3", "D4", "D5"]);
});

const without = (k: string) => ({ ...decision, [k]: undefined });
const BAD_DECISIONS: [string, unknown, string][] = [
  ...["lane", "kind", "question", "options", "choice", "why", "by", "undo", "votes", "revisit"].map((k): [string, unknown, string] => [`no ${k}`, without(k), `${k}:`]),
  ["one option", { ...decision, options: [decision.options[1]] }, "two or more"],
  ["two options with one id", { ...decision, options: [decision.options[1], decision.options[1]] }, "an id of its own"],
  ["a choice that is no option", { ...decision, choice: "c" }, "choice:"],
  ["a loser without its reason", { ...decision, options: [{ id: "a", text: "In memory" }, decision.options[1]] }, "option a: say in why_not"],
  ["a kind of its own", { ...decision, kind: "process" }, "kind: one of"],
  ["a family without a vote", { ...decision, votes: { codex: "b", claude: "b" } }, "votes: one each"],
  ["a vote for no option", { ...decision, votes: { ...decision.votes, gemini: "maybe" } }, "votes.gemini"],
  ["a panel choice with one vote", { ...decision, votes: { codex: "b", claude: "a", gemini: "a" } }, "two votes for the choice"],
  ["a misspelt field", { ...decision, revist: "x" }, "unknown field revist"],
  ["an id of the caller's", { ...decision, id: "D7" }, "this command sets them"],
  ["replacing nothing", { ...decision, replaces: "D9" }, "no earlier D9"],
  ["replacing D1 twice", { ...decision, replaces: "D1" }, "already replaced by D2"],
  ["the home folder", { ...decision, why: "see /srv/people/owner/notes" }, "home folder"],
  ["any home path", { ...decision, why: "see /home/x/notes" }, "home folder"],
  ["an account's name", { ...decision, why: "Spare-Two had room" }, "account's name"],
  ["an account's address", { ...decision, why: "someone@example.test paid" }, "account's name"],
];
test("decide refuses, says why, and appends nothing", () => {
  const f = folder(false);
  board(["decide", f], JSON.stringify(decision));
  board(["decide", f], JSON.stringify({ ...decision, replaces: "D1" }));
  const before = readFileSync(join(f, "decisions.jsonl"), "utf8");
  for (const [label, d, why] of BAD_DECISIONS) {
    const r = board(["decide", f], JSON.stringify(d));
    expect([label, r.code, r.err.includes(why) || r.err], label).toEqual([label, 1, true]);
  }
  expect(readFileSync(join(f, "decisions.jsonl"), "utf8")).toBe(before);
});

test("build writes the site, names only what changed, and dates it", () => {
  const f = folder();
  expect(build(f)).toMatchObject({ code: 0, out: "index.html\ndecisions.json\nreport.json\ndag.json\n" });
  const dag = read(join(f, "site/dag.json"));
  expect(Date.now() - Date.parse(dag.updated)).toBeLessThan(60_000);
  expect(read(join(f, "site/decisions.json"))).toHaveLength(12);
  expect(build(f).out).toBe("nothing changed since the last build\n");
  const src = read(join(f, "dag.json"));
  src.nodes[8].note = "The fix is merged";
  writeFileSync(join(f, "dag.json"), JSON.stringify(src));
  expect(build(f).out).toBe("dag.json\n");
});

type Dag = Record<string, any>;
const node = (d: Dag, id: string) => d.nodes.find((x: Dag) => x.id === id);
const BAD_DAGS: [string, (d: Dag) => void, string][] = [
  ["a repeated id", (d) => { node(d, "R2").id = "R1"; }, "id R1: missing or used twice"],
  ["an unknown parent", (d) => { node(d, "R6").needs = ["R1", "Q9"]; }, "R6: needs unknown node Q9"],
  ["a cycle", (d) => { node(d, "L3").needs = ["L2", "L3"]; }, "L3: is on a cycle"],
  ["work before its parent is done", (d) => { node(d, "L3").status = "working"; }, "L3: working while L2 is blocked"],
  ["work without a gate", (d) => { node(d, "R6").gate = null; }, "R6: working without a gate"],
  ["done without evidence", (d) => { node(d, "R1").evidence = null; }, "R1: done without a finish time and evidence"],
  ["done without a finish time", (d) => { node(d, "R1").finished = null; }, "R1: done without a finish time and evidence"],
  ["blocked without a note", (d) => { node(d, "L2").note = null; }, "L2: blocked without a note"],
  ["a last node that is no audit", (d) => { d.nodes.pop(); }, "last node must be an audit"],
  ["an audit that misses a build", (d) => { node(d, "Z1").needs = ["R2", "R3", "R5", "L3", "L4"]; }, "it misses R6"],
  ["a note that is a history", (d) => { node(d, "R6").note = "x".repeat(161); }, "R6: note: at most 160"],
  ["a tier on a research node", (d) => { node(d, "F2").tier = "light"; }, "F2: tier"],
  ["a path under a home folder", (d) => { node(d, "R1").evidence.proof = "/Users/x/log"; }, "home folder"],
];
test("build refuses, says why, and leaves the last good site alone", () => {
  const f = folder();
  build(f);
  const good = readFileSync(join(f, "site/dag.json"), "utf8");
  for (const [label, spoil, why] of BAD_DAGS) {
    const dag = read(join(EXAMPLE, "dag.json"));
    spoil(dag);
    writeFileSync(join(f, "dag.json"), JSON.stringify(dag));
    const r = build(f);
    expect([label, r.code, r.err.includes(why) || r.err], label).toEqual([label, 1, true]);
  }
  cpSync(join(EXAMPLE, "dag.json"), join(f, "dag.json"));
  writeFileSync(join(f, "report.json"), JSON.stringify({ ...read(join(EXAMPLE, "report.json")), promises: [] }));
  expect(build(f).err).toContain("one entry for each promise");
  cpSync(join(EXAMPLE, "report.json"), join(f, "report.json"));
  writeFileSync(join(f, "decisions.jsonl"), '{"id":"D1"\n');
  expect(build(f).err).toContain("line 1: not JSON");
  expect(readFileSync(join(f, "site/dag.json"), "utf8")).toBe(good);
});

test("a gate changes, and a node goes, only through the log", () => {
  const f = folder();
  build(f);
  const dag = read(join(f, "dag.json"));
  node(dag, "R6").gate = "It looks fine.";
  writeFileSync(join(f, "dag.json"), JSON.stringify(dag));
  expect(build(f).err).toContain("R6: its gate changed with no new decision");
  expect(board(["decide", f], JSON.stringify({ ...decision, lane: "R6" })).out).toBe("D13\n");
  expect(build(f).code).toBe(0);
  dag.nodes = dag.nodes.filter((x: Dag) => x.id !== "R4");
  writeFileSync(join(f, "dag.json"), JSON.stringify(dag));
  expect(build(f).err).toContain("R4: gone since the last build");
});

test("without the page, build says what is missing and writes nothing", () => {
  const f = folder();
  const r = board(["build", f, "--page", join(S, "none.html")]);
  expect(r).toMatchObject({ code: 1, err: expect.stringContaining("no page to publish") });
  expect(existsSync(join(f, "site"))).toBe(false);
});

test("the skill stays inside its size caps", () => {
  const dir = join(ROOT, "skills/orchestrate");
  const words = (f: string) => readFileSync(join(dir, f), "utf8").split(/\s+/).filter(Boolean).length;
  const lines = (f: string) => readFileSync(join(dir, f), "utf8").trimEnd().split("\n").length;
  expect(words("SKILL.md")).toBeLessThanOrEqual(1200);
  expect(words("references/project.md")).toBeLessThanOrEqual(1300);
  expect(words("templates/lane-brief.md")).toBeLessThanOrEqual(800);
  expect(lines("scripts/lead.sh")).toBeLessThanOrEqual(220);
  expect(lines("scripts/board.ts")).toBeLessThanOrEqual(260);
  const page = join(dir, "page/index.html");
  if (existsSync(page)) expect(statSync(page).size).toBeLessThanOrEqual(60 * 1024);
});
