import { afterAll, expect, test } from "bun:test";
import { chmodSync, cpSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";

const ROOT = join(import.meta.dir, "..");
const BOARD = join(ROOT, "skills/orchestrate/scripts/board.ts");
const EXAMPLE = join(ROOT, "skills/orchestrate/page/example");
const S = mkdtempSync(join(tmpdir(), "board-"));
afterAll(() => rmSync(S, { recursive: true, force: true }));

// The only roster these runs see: no live account name reaches a test.
writeFileSync(join(S, "claude-usage"), `#!/bin/sh\necho '[{"account":"main","email":"-"},{"account":"spare-two","email":"someone@example.test"}]'\n`);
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
  name: "Key storage", lane: "sealed-keys", kind: "architecture", question: "Where does it keep the key - and for how long?",
  options: [{ id: "a", text: "In memory", why_not: "A restart loses it" }, { id: "b", text: "Sealed on disk" }],
  choice: "b", why: "A restart must not lose it.", by: "panel", votes: { codex: "b", claude: "b", gemini: "unavailable" },
  undo: "costly", revisit: "A key service exists",
};

const log = (f: string) => readFileSync(join(f, "decisions.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l));

test("decide turns the name into the id, adds the time, and appends the decision", () => {
  const f = folder(false), file = join(S, "d.json");
  expect(board(["decide", f], JSON.stringify(decision))).toMatchObject({ code: 0, out: "key-storage\n" });
  writeFileSync(join(f, "decisions.jsonl"), readFileSync(join(f, "decisions.jsonl"), "utf8").trimEnd());
  // Only what replaces a decision may take its name again, whatever the spelling.
  for (const [name, replaces, id] of [["Key Storage", "key-storage", "key-storage-2"], ["Key storage", "key-storage-2", "key-storage-3"], ["Café’s menu & prices", undefined, "cafes-menu-prices"]]) {
    writeFileSync(file, JSON.stringify({ ...decision, name, replaces, by: "owner", votes: undefined }));
    expect(board(["decide", f, file])).toMatchObject({ err: "", out: `${id}\n` });
  }
  expect(log(f)).toMatchObject([{ id: "key-storage", ...decision }, { id: "key-storage-2", replaces: "key-storage" }, { id: "key-storage-3" }, { id: "cafes-menu-prices" }]);
  expect(Date.now() - Date.parse(log(f)[1].at)).toBeLessThan(60_000);
});

test("of decisions logged under one name at the same moment, one is kept", async () => {
  const f = folder(false), one = join(S, "same.json"), env = { PATH: S, HOME: "/srv/people/owner" };
  writeFileSync(one, JSON.stringify(decision));
  const codes = await Promise.all(Array.from({ length: 5 }, () => Bun.spawn([process.execPath, BOARD, "decide", f, one], { env, stdout: "ignore", stderr: "ignore" }).exited));
  expect(codes.sort()).toEqual([0, 1, 1, 1, 1]);
  expect(log(f).map((d) => d.id)).toEqual(["key-storage"]);
});

test("a step whose need is reopened keeps the parts it has begun", () => {
  const f = folder(), fresh = folder();
  build(f);
  const dag = read(join(f, "dag.json")), first = "first-reservation";
  const behind = (id: string): string[] => dag.nodes.filter((x: Dag) => x.needs.includes(id) && !["planned", "dropped"].includes(x.status)).flatMap((x: Dag) => [x.id, ...behind(x.id)]);
  for (const id of [first, ...behind(first)]) Object.assign(node(dag, id), { status: "blocked", note: "The first reservation is reopened" });
  writeFileSync(join(f, "dag.json"), JSON.stringify(dag));
  writeFileSync(join(fresh, "dag.json"), JSON.stringify(dag));
  expect(build(fresh).err).toContain(`site-tests: its part waiting-list-view started while ${first} is not done`);
  expect(build(f)).toMatchObject({ code: 0, err: "" });
  expect(node(read(join(f, "site/dag.json")), "waiting-list-view").status).toBe("working");
});

test("a build waits while another command has the folder", async () => {
  const f = folder();
  writeFileSync(join(f, ".lock"), "");
  const waiting = Bun.spawn([process.execPath, BOARD, "build", f, "--page", join(S, "page.html")], { env: { PATH: S, HOME: "/srv/people/owner" }, stdout: "ignore" });
  await Bun.sleep(400);
  expect(existsSync(join(f, "site"))).toBe(false);
  rmSync(join(f, ".lock"));
  expect(await waiting.exited).toBe(0);
  expect(existsSync(join(f, "site/dag.json"))).toBe(true);
});

const without = (k: string) => ({ ...decision, [k]: undefined });
const BAD_DECISIONS: [string, unknown, string][] = [
  ...["name", "lane", "kind", "question", "options", "choice", "why", "by", "undo", "votes", "revisit"].map((k): [string, unknown, string] => [`no ${k}`, without(k), `${k}:`]),
  ["one option", { ...decision, options: [decision.options[1]] }, "two or more"],
  ["two options with one id", { ...decision, options: [decision.options[1], decision.options[1]] }, "a short id of its own"],
  ["a choice that is no option", { ...decision, choice: "c" }, "choice:"],
  ["a loser without its reason", { ...decision, options: [{ id: "a", text: "In memory" }, decision.options[1]] }, "option a: say in why_not"],
  ["a kind of its own", { ...decision, kind: "process" }, "kind: one of"],
  ["an option named like a missing vote", { ...decision, options: [decision.options[0], { id: "unavailable", text: "x" }], choice: "unavailable", votes: { codex: "unavailable", claude: "unavailable", gemini: "unavailable" } }, "a short id of its own"],
  ["a family without a vote", { ...decision, votes: { codex: "b", claude: "b" } }, "votes: one each"],
  ["a vote for no option", { ...decision, votes: { ...decision.votes, gemini: "maybe" } }, "votes.gemini"],
  ["a panel choice with one vote", { ...decision, votes: { codex: "b", claude: "a", gemini: "a" } }, "two votes for the choice"],
  ["a misspelt field", { ...decision, revist: "x" }, "unknown field revist"],
  ["an id of the caller's", { ...decision, id: "key-storage" }, "this command sets them"],
  ["a name of one word", { ...decision, name: "Keys" }, "name: two to four"],
  ["a name with a word of signs", { ...decision, name: "Storage !!!" }, "name: two to four"],
  ["a name that makes an account's name", { ...decision, name: "Spare Two" }, "account's name"],
  ["a name that is a sentence", { ...decision, name: "Where we keep the key" }, "name: two to four"],
  ["a long name", { ...decision, name: "Cryptographic key storage policy" }, "name: two to four"],
  ["a name of codes", { ...decision, name: "R6 E1" }, "name: two to four"],
  ["a name in use", { ...decision, name: "Key  storage" }, "key-storage-2 has it already"],
  ["a name like another's id", { ...decision, name: "Key storage 2" }, "key-storage-2 has it already"],
  ["replacing nothing", { ...decision, name: "Key age", replaces: "key-age" }, "no earlier key-age"],
  ["replacing one twice", { ...decision, name: "Key age", replaces: "key-storage" }, "already replaced by key-storage-2"],
  ["the home folder", { ...decision, why: "see /srv/people/owner/notes" }, "home folder"],
  ["any home path", { ...decision, why: "see /home/x/notes" }, "home folder"],
  ["an account's name", { ...decision, why: "Spare-Two had room" }, "account's name"],
  ["an account's address", { ...decision, why: "someone@example.test paid" }, "account's name"],
];
test("decide refuses, says why, and appends nothing", () => {
  const f = folder(false);
  board(["decide", f], JSON.stringify(decision));
  board(["decide", f], JSON.stringify({ ...decision, replaces: "key-storage" }));
  const before = readFileSync(join(f, "decisions.jsonl"), "utf8");
  for (const [label, d, why] of BAD_DECISIONS) {
    const r = board(["decide", f], JSON.stringify(d));
    expect([label, r.code, r.err.includes(why) || r.err], label).toEqual([label, 1, true]);
  }
  expect(readFileSync(join(f, "decisions.jsonl"), "utf8")).toBe(before);
});

test("build writes the site, names only what changed, and dates it", () => {
  const f = folder();
  expect(build(f)).toMatchObject({ code: 0, out: "dag.json\nindex.html\ndecisions.json\nreport.json\n" });
  const dag = read(join(f, "site/dag.json"));
  expect(Date.now() - Date.parse(dag.updated)).toBeLessThan(60_000);
  expect(read(join(f, "site/decisions.json"))).toHaveLength(13);
  expect(build(f).out).toBe("nothing changed since the last build\n");
  const src = read(join(f, "dag.json"));
  node(src, "waiting-list-view").note = "The fix is merged";
  writeFileSync(join(f, "dag.json"), JSON.stringify(src));
  expect(build(f).out).toBe("dag.json\n");
  rmSync(join(f, "site/decisions.json"));
  const gate = node(src, "no-double-booking").gate;
  node(src, "no-double-booking").gate = "Something easier";
  writeFileSync(join(f, "dag.json"), JSON.stringify(src));
  expect(build(f).err).toContain("no-double-booking: its gate changed");
  node(src, "no-double-booking").gate = gate;
  writeFileSync(join(f, "dag.json"), JSON.stringify(src));
  expect(build(f)).toMatchObject({ code: 0, out: "dag.json\ndecisions.json\n" });
});

type Dag = Record<string, any>;
const node = (d: Dag, id: string) => d.nodes.flatMap((x: Dag) => [x, ...(x.parts ?? [])]).find((x: Dag) => x.id === id);
const KEYBOARD = "keyboard-and-reader", ALL = ["waiting-list", "email-reminders", "phone-checks", "locker-offline", "lost-code"];
const waits = (d: Dag) => Object.assign(node(d, "site-tests"), { status: "blocked", note: "x", needs: ["real-locker"] });
const BAD_DAGS: [string, (d: Dag) => void, string][] = [
  ["a repeated id", (d) => { node(d, "lost-code").id = "waiting-list"; }, "id waiting-list: used twice"],
  ["a part with a step's id", (d) => { node(d, "account-view").id = "waiting-list"; }, "id waiting-list: used twice"],
  ["a track with a promise's id", (d) => { d.tracks[0].id = d.promises[0].id; }, `id one-holder-a-day: used twice`],
  ...["R6", "r6", "site-tests.1", "Lost-code", "lost--code", "lost_code", "project", "decision-date-picker", "x-report", "a-very-long-name-for-one-small-step-of-it"]
    .map((id): [string, (d: Dag) => void, string] => [`the id ${id}`, (d) => { node(d, "lost-code").id = id; }, `id ${id}: a few lower-case words`]),
  ["a promise named by a code", (d) => { d.promises[0].id = "P1"; }, "id P1: a few lower-case words"],
  ["a title too long for its box", (d) => { node(d, "lost-code").title = "x".repeat(41); }, "lost-code: title: missing, or over 40"],
  ["a part's title too long", (d) => { node(d, "account-view").title = "x".repeat(41); }, "account-view: title: missing, or over 40"],
  ["an ask that is a story", (d) => { d.needs_owner[0].what = "x".repeat(81); }, "needs_owner: a list, each with what (at most 80"],
  ["an unknown parent", (d) => { node(d, KEYBOARD).needs = ["nobody"]; }, `${KEYBOARD}: needs unknown nobody`],
  ["a cycle", (d) => { node(d, "locker-offline").needs = ["real-locker", "locker-offline"]; }, "locker-offline: is on a cycle"],
  ["work before its parent is done", (d) => { node(d, "locker-offline").status = "working"; }, "locker-offline: working while real-locker is blocked"],
  ["work without a gate", (d) => { node(d, KEYBOARD).gate = null; }, `${KEYBOARD}: working without a gate`],
  ["a build before the graph is approved", (d) => { d.approved = null; }, `${KEYBOARD}: begun before the graph is approved`],
  ["a part before the graph is approved", (d) => { d.approved = null; Object.assign(node(d, "site-tests"), { status: "blocked", note: "x", started: null }); }, "site-tests: begun before the graph is approved"],
  ["done without evidence", (d) => { node(d, "lost-code").evidence = null; }, "lost-code: done without evidence"],
  ["done without a finish time", (d) => { node(d, "lost-code").finished = null; }, "lost-code: done without a finish time"],
  ["blocked without a note", (d) => { node(d, "real-locker").note = null; }, "real-locker: blocked without a note"],
  ["a last node that is no audit", (d) => { d.nodes.pop(); }, "last node must be an audit"],
  ["an audit that misses a build", (d) => { node(d, "independent-audit").needs = ALL.slice(1); }, "it misses no-double-booking, waiting-list"],
  ["an audit that reaches a build only through a dropped step", (d) => { node(d, "independent-audit").needs = [...ALL.slice(0, 4), "text-reminders"]; node(d, "text-reminders").needs = ["lost-code"]; }, "it misses lost-code"],
  ["an audit that is dropped", (d) => { node(d, "independent-audit").status = "dropped"; }, "last node must be an audit"],
  ["a note that is a history", (d) => { node(d, "real-locker").note = "x".repeat(161); }, "real-locker: note: at most 160"],
  ["parts that are no list", (d) => { node(d, "site-tests").parts = { one: {} }; }, "site-tests: parts: a list"],
  ["a part that is no object", (d) => { node(d, "site-tests").parts = ["one"]; }, "site-tests: a part is not an object"],
  ["a step without an id", (d) => { delete node(d, "site-tests").id; }, "id undefined: a few lower-case words"],
  ["a part whose needs are no list", (d) => { node(d, "account-view").needs = "sign-in-view"; }, "account-view: needs: a list"],
  ["a part that needs something outside its step", (d) => { node(d, "account-view").needs = ["lost-code"]; }, "account-view: needs unknown lost-code"],
  ["a cycle among parts", (d) => { node(d, "sign-in-view").needs = ["account-view"]; }, "sign-in-view: is on a cycle"],
  ["a done part without evidence", (d) => { delete node(d, "search-view").evidence; }, "search-view: done without evidence"],
  ["a done step with an open part", (d) => { Object.assign(node(d, "site-tests"), { status: "done", finished: "2026-12-17T20:00:00Z", evidence: node(d, "search-view").evidence }); }, "site-tests: done while its part locker-code-view is blocked"],
  ["a dropped step with a part under way", (d) => { node(d, "site-tests").status = "dropped"; }, "site-tests: dropped while its part waiting-list-view is working"],
  ["a part started before what its step needs", (d) => { waits(d); Object.assign(node(d, "account-view"), { status: "working", needs: [] }); }, "site-tests: its part account-view started while real-locker is not done"],
  ["a dropped part taken up before what its step needs", (d) => { waits(d); node(d, "reminder-view").status = "working"; }, "site-tests: its part reminder-view started while real-locker is not done"],
  ["parts that disappear", (d) => { node(d, "site-tests").parts = null; }, "sign-in-view: gone from site-tests since the last build"],
  ["a part moved to another step", (d) => { node(d, "phone-checks").parts.push(node(d, "site-tests").parts.pop()); }, "account-view: gone from site-tests since the last build"],
  ["a published step's id given to a part", (d) => { d.nodes = d.nodes.filter((x: Dag) => x.id !== "text-reminders"); node(d, "account-view").id = "text-reminders"; }, "text-reminders: gone since the last build"],
  ["a planned step with a part under way", (d) => { node(d, "site-tests").status = "planned"; }, "site-tests: planned, but its part sign-in-view has started"],
  ["a misspelt field at the top", (d) => { d.needsOwner = d.needs_owner; }, "unknown field needsOwner"],
  ["a tier on a research node", (d) => { node(d, "locker-limits").tier = "light"; }, "locker-limits: tier"],
  ["a path under a home folder", (d) => { node(d, "lost-code").evidence.proof = "/Users/x/log"; }, "home folder"],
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
  const report = read(join(EXAMPLE, "report.json"));
  writeFileSync(join(f, "report.json"), JSON.stringify({ ...report, promises: [{ ...report.promises[0], id: "one-holder-a-day,code-opens-once" }] }));
  expect(build(f).err).toContain("one entry for each promise");
  cpSync(join(EXAMPLE, "report.json"), join(f, "report.json"));
  const lines = readFileSync(join(EXAMPLE, "decisions.jsonl"), "utf8").trimEnd().split("\n");
  const logs: [string[], string][] = [
    [['{"id":"where-to-start"'], "line 1: not JSON"],
    [[lines[0].replace("where-to-start", "start"), ...lines.slice(1)], "line 1: its id is not where-to-start"],
    [[...lines.slice(0, 2), ...lines.slice(3)], "decision who-creates-locker-codes: gone, moved or changed since the last build"],
    [[lines[1], lines[0], ...lines.slice(2)], "decision where-to-start: gone, moved or changed"],
    [[lines[0].replace("A path that works", "A path that shines"), ...lines.slice(1)], "decision where-to-start: gone, moved or changed"],
  ];
  for (const [kept, why] of logs) {
    writeFileSync(join(f, "decisions.jsonl"), kept.join("\n") + "\n");
    expect(build(f).err).toContain(why);
  }
  rmSync(join(f, "site/dag.json"));
  expect(build(f).err).toContain("decision where-to-start: gone");
  writeFileSync(join(f, "site/dag.json"), good);
  writeFileSync(join(f, "decisions.jsonl"), "");
  expect(board(["decide", f], JSON.stringify({ ...decision, name: "Where to start" })).err).toContain("decision where-to-start: gone");
  expect(readFileSync(join(f, "decisions.jsonl"), "utf8")).toBe("");
  expect(readFileSync(join(f, "site/dag.json"), "utf8")).toBe(good);
});

test("a gate changes only through the log, and nothing published disappears", () => {
  const f = folder();
  build(f);
  const dag = read(join(f, "dag.json")), changed = `${KEYBOARD}: its gate changed`;
  const decide = (more: Dag) => board(["decide", f], JSON.stringify({ ...decision, name: "Keyboard check", lane: KEYBOARD, ...more })).out;
  node(dag, KEYBOARD).gate = "It looks fine.";
  writeFileSync(join(f, "dag.json"), JSON.stringify(dag));
  expect(build(f).err).toContain(changed);
  expect(decide({ by: "open" })).toBe("keyboard-check\n");
  expect(build(f).err).toContain(changed);
  decide({ replaces: "keyboard-check" });
  decide({ by: "open", replaces: "keyboard-check-2" });
  expect(build(f).err).toContain(changed);
  expect(decide({ replaces: "keyboard-check-3" })).toBe("keyboard-check-4\n");
  expect(build(f).code).toBe(0);
  rmSync(join(f, "report.json"));
  expect(build(f).err).toContain("report.json was published and is gone");
  dag.nodes = dag.nodes.filter((x: Dag) => x.id !== "text-reminders");
  writeFileSync(join(f, "dag.json"), JSON.stringify(dag));
  expect(build(f).err).toContain("text-reminders: gone since the last build");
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
  expect(words("SKILL.md")).toBeLessThanOrEqual(1560);
  expect(words("references/project.md")).toBeLessThanOrEqual(1400);
  expect(words("templates/lane-brief.md")).toBeLessThanOrEqual(930);
  expect(lines("scripts/lead.sh")).toBeLessThanOrEqual(260);
  expect(lines("scripts/board.ts")).toBeLessThanOrEqual(320);
});
