import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const PAGE = join(import.meta.dir, "../skills/orchestrate/page");
const html = readFileSync(join(PAGE, "index.html"), "utf8");
const script = html.slice(html.lastIndexOf("<script>") + 8, html.lastIndexOf("</script>"));
const example = {
  "dag.json": JSON.parse(readFileSync(join(PAGE, "example/dag.json"), "utf8")),
  "decisions.json": readFileSync(join(PAGE, "example/decisions.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l)),
  "report.json": JSON.parse(readFileSync(join(PAGE, "example/report.json"), "utf8")),
};

test("the page is one file of at most 60 KB that asks for its three data files and nothing else", () => {
  expect(Buffer.byteLength(html)).toBeLessThanOrEqual(60_000);
  new Function(script); // parses it, runs nothing
  expect(html).not.toMatch(/<(link|iframe|img)\b|<script[^>]+src|@import|\bimport\s*\(/i);
  expect(html.slice(0, html.indexOf("</style>"))).not.toContain("url(");
  expect(html.match(/https?:\/\/[^\s"'`)]+/g)).toEqual(["http://www.w3.org/2000/svg"]);
  expect(script.match(/\bfetch\(/g)).toHaveLength(1);
});

test("the page has no way to turn data into markup or code", () => {
  expect(script).not.toMatch(/innerHTML|outerHTML|insertAdjacentHTML|document\.write|createContextualFragment|DOMParser|srcdoc|\beval\b|new Function/);
});

const playwright = join(homedir(), ".cache/ms-playwright");
const browser = process.env.BUN_CHROME_PATH ?? ["google-chrome", "chromium", "chromium-browser"].map((b) => Bun.which(b)).find(Boolean) ??
  (existsSync(playwright) ? [...new Bun.Glob("chromium*/*/chrome{,-headless-shell}").scanSync({ cwd: playwright, absolute: true })].sort().at(-1) : undefined);

describe.skipIf(!browser)("in a real browser", () => {
  let files: Record<string, unknown> = example, down = false, view: any, server: ReturnType<typeof Bun.serve>;
  const js = (code: string) => view.evaluate(code);
  const texts = (selector: string) => js(`[...document.querySelectorAll(${JSON.stringify(selector)})].map((e) => e.textContent)`);
  const set = (id: string, value: string) => js(`(() => { const e = document.getElementById("x-${id}"); e.value = ${JSON.stringify(value)}; e.dispatchEvent(new Event(e.tagName === "INPUT" ? "input" : "change")); })()`);
  async function open(data: Record<string, unknown>, hash = "") {
    files = data; down = false;
    await view.navigate(`${server.url}${Math.random()}/${hash}`);
    await js("new Promise((ok) => { const t = setInterval(() => { if (document.getElementById('x-title').textContent !== 'Loading…') { clearInterval(t); ok(1); } }, 20); })");
  }
  const errors = () => js("window.seen");
  // body clips what is too wide, so the document's own width proves nothing.
  const tooWide = () => js("[...document.querySelectorAll('header *, main *, #x-panel *')].filter((e) => !e.closest('.gscroll') && e.getBoundingClientRect().right > innerWidth + 1).map((e) => e.outerHTML.slice(0, 80))");

  beforeAll(() => {
    server = Bun.serve({ port: 0, hostname: "127.0.0.1", fetch(req) {
      const name = new URL(req.url).pathname.split("/").at(-1)!;
      if (!name) return new Response(html.replace("<head>", "<head><script>window.seen = []; addEventListener('error', (e) => seen.push(e.message)); addEventListener('unhandledrejection', (e) => seen.push(String(e.reason)));</script>"), { headers: { "content-type": "text/html" } });
      if (down) return new Response("", { status: 500 });
      return files[name] ? Response.json(files[name]) : new Response("", { status: 404 });
    } });
    view = new Bun.WebView({ width: 360, height: 800, backend: { type: "chrome", path: browser, argv: ["--no-sandbox"] } } as any);
  });
  afterAll(() => { view?.close(); server?.stop(true); });

  test("shows the example, with and without a report, and no part is wider than a phone", async () => {
    const { "dag.json": dag, "decisions.json": decisions, "report.json": report } = example;
    const live = dag.nodes.filter((n: any) => n.status !== "dropped");
    await open(example);
    expect(await errors()).toEqual([]);
    expect(await texts("#x-title")).toEqual([dag.title]);
    expect(await texts("#x-prog .big")).toEqual([`${live.filter((n: any) => n.status === "done").length}of ${live.length} steps proven`]);
    expect(await texts("#x-needs h3")).toEqual(expect.arrayContaining(dag.needs_owner.map((a: any) => a.what)));
    expect(await texts(".node b")).toEqual(expect.arrayContaining(dag.nodes.map((n: any) => n.id)));
    expect(await texts("#x-report .proms .met")).toHaveLength(report.promises.length);
    expect(await texts("#x-report h3")).toEqual([...report.promises.map((p: any) => expect.stringContaining(`${p.id}: `)), "What went well", "What went badly", "What is left", "Lanes", "What the audit could not rerun"]);
    expect(await tooWide()).toEqual([]);
    await open({ "dag.json": dag, "decisions.json": decisions });
    expect(await js("document.getElementById('x-report').hidden")).toBe(true);
    await open({ "dag.json": { ...dag, needs_owner: [] }, "decisions.json": [] });
    expect(await texts("#x-needs")).toEqual(["Nothing needs you right now."]);
    expect(await texts("#x-decs")).toEqual(["No decisions yet."]);
    expect(await errors()).toEqual([]);
  });

  test("filters and searches the decisions, and hides a replaced one until asked", async () => {
    const all = example["decisions.json"], gone = all.filter((d) => all.some((e) => e.replaces === d.id)).map((d) => d.id);
    const inForce = all.filter((d) => !gone.includes(d.id)).reverse();
    const shown = () => texts("#x-decs .id");
    expect(gone.length).toBeGreaterThan(0);
    await open(example);
    expect(await shown()).toEqual(inForce.map((d) => d.id));
    await set("kind", "architecture");
    await set("by", "panel");
    expect(await shown()).toEqual(inForce.filter((d) => d.kind === "architecture" && d.by === "panel").map((d) => d.id));
    await js("document.getElementById('x-clear').click()");
    await set("q", inForce[2].why);
    expect(await shown()).toContain(inForce[2].id);
    await set("q", "no such words anywhere");
    expect(await shown()).toEqual([]);
    await set("q", "");
    await js("document.getElementById('x-old').click()");
    expect(await shown()).toHaveLength(all.length);
  });

  test("an id in the address opens that decision or step, and a link inside opens the next one", async () => {
    const d = example["decisions.json"].find((x) => x.replaces)!, step = example["dag.json"].nodes.find((n: any) => n.needs.length === 1);
    await open(example, `#${d.id}`);
    const panel = async () => (await texts("#x-panel"))[0];
    expect(await panel()).toContain(`Close${d.question}${d.options[0].id === d.choice ? "Chosen" : "Not chosen"}option`);
    for (const o of d.options) expect(await panel()).toContain(o.why_not ?? o.text);
    await js(`document.querySelector('#x-panel a[href="#${d.replaces}"]').click()`);
    expect(await panel()).toContain(example["decisions.json"].find((x) => x.id === d.replaces)!.question);
    await open(example, `#${step.id}`);
    expect(await panel()).toContain(step.gate);
    expect(await texts("#x-panel h4")).toEqual(expect.arrayContaining(["What it is for", "How we know it works", "Proof", "Needs"]));
    expect(await texts(".node.sel b")).toEqual([step.id]);
    expect(await texts(".node.on b")).toContain(step.needs[0]);
    await js("document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }))");
    expect(await texts(".node.on b")).toEqual([]);
    await js(`document.querySelector('[data-k="node${step.id}"]').focus()`);
    expect(await texts(".node.on b")).toContain(step.needs[0]);
    await open({ "dag.json": { title: "No steps yet" }, "decisions.json": [d] }, `#${d.id}`);
    expect(await panel()).toContain(d.question);
    expect(await js("document.getElementById('x-stale').hidden")).toBe(true);
  });

  test("a hostile string is text everywhere, and broken records do not stop the page", async () => {
    const bad = `<img src=x onerror="window.owned=1"><script>window.owned=1</script>`, trap = "javascript:window.owned=1";
    const poison = (v: any, key = ""): any => Array.isArray(v) ? (key === "needs" ? v : key === "prs" ? [trap] : [...v.map((x) => poison(x)), null, 7]) : v && typeof v === "object"
      ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, poison(x, k)]))
      : typeof v === "string" && !["id", "track", "status", "choice", "lane"].includes(key) ? (key === "proof" ? trap : bad.repeat(3)) : v;
    const data = poison(example), done = example["dag.json"].nodes.find((n: any) => n.status === "done");
    data["dag.json"].nodes.push({ id: "__proto__", status: "constructor", needs: ["X1"] }, { id: "X1", needs: ["__proto__", "nobody"], track: 5 },
      { id: bad, status: bad, needs: [] }, { id: "\ud800", status: "working" }, { id: "OK1", status: "done", evidence: { proof: "https://example.test/run" } });
    data["decisions.json"].push({ id: bad, lane: bad, kind: bad, by: bad, undo: bad, options: [{ text: "no id" }, 7], votes: { codex: null } });
    await open(data, `#${done.id}`);
    expect((await texts("#x-panel .proof code"))[0]).toBe(trap);
    await js("document.querySelectorAll('details').forEach((d) => { d.open = true; })");
    await js("new Promise((ok) => setTimeout(ok, 100))"); // a fold draws its rows on toggle
    await js("document.querySelectorAll('.rmain').forEach((b) => b.click())");
    await js("new Promise((ok) => setTimeout(ok, 200))");
    expect(await errors()).toEqual([]);
    expect(await js("window.owned === undefined && !document.querySelector('img, main script')")).toBe(true);
    expect(await js("[...new Set([...document.links].map((a) => a.protocol))].sort()")).toEqual(["http:", "https:"]);
    expect(await texts("#x-title")).toEqual([bad.repeat(3)]);
    expect(await texts(".node b")).toEqual(expect.arrayContaining(["X1", "OK1", bad]));
    expect(await tooWide()).toEqual([]);
  });

  test("a failed refresh keeps the last data and says so, and new data shows without a reload", async () => {
    await open(example);
    const stale = async () => (await texts("#x-stale"))[0];
    const broken = [() => { down = true; }, ...[{ "dag.json": [] }, { "decisions.json": {} }, { "report.json": undefined }, { "report.json": "half a file" }].map((f) => () => { files = { ...example, ...f }; })];
    for (const breakIt of broken) {
      breakIt();
      await js("load()");
      expect(await stale()).toContain("Could not refresh");
      expect(await texts("#x-title")).toEqual([example["dag.json"].title]);
      expect(await texts("#x-decs .id")).not.toEqual([]);
      expect(await js("document.getElementById('x-report').hidden")).toBe(false);
      down = false; files = example;
    }
    down = false;
    files = { ...example, "dag.json": { ...example["dag.json"], title: "Newer" } };
    await js("load()");
    expect(await texts("#x-title")).toEqual(["Newer"]);
    expect(await js("document.getElementById('x-stale').hidden")).toBe(true);
  });
});
