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

test("the page is one file of at most 75 KB that asks for its three data files and nothing else", () => {
  expect(Buffer.byteLength(html)).toBeLessThanOrEqual(75_000);
  new Function(script); // parses it, runs nothing
  expect(html).not.toMatch(/<(link|iframe|img)\b|<script[^>]+src|@import|\bimport\s*\(/i);
  expect(html.slice(0, html.indexOf("</style>"))).not.toContain("url(");
  expect(html.match(/https?:\/\/[^\s"'`)]+/g)).toEqual(["http://www.w3.org/2000/svg"]);
  expect(script.match(/\bfetch\(/g)).toHaveLength(1);
  expect(html.match(/<\/title>\n<meta name="claude:search" content="([^"]+)">/)?.[1].length).toBeWithin(1, 600);
});

test("the page has no way to turn data into markup or code", () => {
  expect(script).not.toMatch(/innerHTML|outerHTML|insertAdjacentHTML|document\.write|createContextualFragment|DOMParser|srcdoc|\beval\b|new Function/);
});

const playwright = join(homedir(), ".cache/ms-playwright");
const browser = process.env.BUN_CHROME_PATH ?? ["google-chrome", "chromium", "chromium-browser"].map((b) => Bun.which(b)).find(Boolean) ??
  (existsSync(playwright) ? [...new Bun.Glob("chromium*/*/chrome{,-headless-shell}").scanSync({ cwd: playwright, absolute: true })].sort().at(-1) : undefined);

describe.skipIf(!browser)("in a real browser", () => {
  let files: Record<string, unknown> = example, down = false, host = "", view: any, server: ReturnType<typeof Bun.serve>;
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

  beforeAll(async () => {
    server = Bun.serve({ port: 0, hostname: "127.0.0.1", fetch(req) {
      const name = new URL(req.url).pathname.split("/").at(-1)!;
      if (!name) return new Response(html.replace("<head>", `<head><script>window.seen = []; addEventListener('error', (e) => seen.push(e.message)); addEventListener('unhandledrejection', (e) => seen.push(String(e.reason)));${host}</script>`), { headers: { "content-type": "text/html" } });
      if (down) return new Response("", { status: 500 });
      const file = files[name];
      return !file ? new Response("", { status: 404 }) : typeof file === "string" ? new Response(file) : Response.json(file);
    } });
    view = new Bun.WebView({ width: 360, height: 800, backend: { type: "chrome", path: browser, argv: ["--no-sandbox"] } } as any);
    await view.navigate(server.url.href); // a cold browser can need longer to start than a test may take
  }, 60_000);
  afterAll(() => { view?.close(); server?.stop(true); });

  test("shows the example, with and without a report, and no part is wider than a phone", async () => {
    const { "dag.json": dag, "decisions.json": decisions, "report.json": report } = example;
    const live = dag.nodes.filter((n: any) => n.status !== "dropped");
    await open(example);
    expect(await errors()).toEqual([]);
    expect(await texts("#x-title")).toEqual([dag.title]);
    expect(await texts("#x-prog .big")).toEqual([`${live.filter((n: any) => n.status === "done").length}of ${live.length} steps proven`]);
    const undecided = decisions.filter((d) => d.by === "open").map((d) => `${d.id}: ${d.question}`);
    expect(undecided.length).toBeGreaterThan(0);
    expect(await texts("#x-needs h3")).toEqual([...dag.needs_owner.map((a: any) => a.what), ...undecided.reverse()]);
    expect(await texts(".node b")).toEqual(expect.arrayContaining(dag.nodes.map((n: any) => n.id)));
    expect(await js("(() => { const boxes = [...document.querySelectorAll('.node')].map((e) => e.getBoundingClientRect()); return boxes.filter((a, i) => boxes.some((b, j) => j > i && a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom)).length; })()")).toBe(0);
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

  test("a step with parts shows their count, their list, and which are being worked on", async () => {
    const dag = example["dag.json"], part = (id: string, status: string, more = {}) => ({ id, title: `Title of ${id}`, status, ...more });
    const evidence = { commit: "4be1c2a97d0f", proof: "https://example.test/run/7", result: "6 passed" };
    const seven = ["done", "done", "working", "blocked", "planned", "dropped", "done"].map((status, i) => part(`S7.${i + 1}`, status, status === "done" ? { evidence } : {}));
    Object.assign(seven[2], { worker: "lane-three", note: "One case left", eta: "tonight", needs: ["S7.1", "S7.5", "S7.5", "S7.3", "nobody"] });
    Object.assign(seven[5], { needs: ["S7.5"], gate: "Never", eta: "never" });
    const twelve = Array.from({ length: 12 }, (_, i) => part(`S12.${i + 1}`, i < 11 ? "done" : "working", { worker: "phones", evidence: i < 11 ? evidence : null }));
    const step = { track: dag.tracks[0].id, needs: [], status: "working", gate: "All of it passes." };
    const decision = { ...example["decisions.json"][0], id: "D99", lane: "S7.3", replaces: null };
    const data = { "dag.json": { ...dag, nodes: [...dag.nodes.map((n: any) => ({ ...n, parts: [] })), { ...step, id: "S7", title: "Seven", parts: seven }, { ...step, id: "S12", title: "Twelve", status: "blocked", parts: twelve },
      { ...step, id: "S1P", title: "Planned", status: "planned", parts: [part("S1P.1", "blocked")] }] }, "decisions.json": [...example["decisions.json"], decision] };
    await open(data, "#S7");
    expect(await texts(".node small")).toEqual(["3 of 6", "11 of 12", "0 of 1"]);
    expect(await js("[...document.querySelectorAll('.node .pb')].map((e) => Math.round(parseFloat(e.style.getPropertyValue('--p'))))")).toEqual([50, 92, 0]);
    expect(await texts("#x-panel .parts > li p:first-child > b")).toEqual(seven.map((p) => p.id));
    expect(await texts("#x-panel .parts .meta > b")).toEqual(["Proven", "Proven", "Working", "Blocked", "Planned", "Dropped", "Proven"]);
    const lines = await texts("#x-panel .parts > li");
    for (const words of [evidence.result, evidence.proof]) expect(lines[0]).toContain(words);
    for (const words of ["lane-three", "One case left", "Waits for S7.5Expected: tonight"]) expect(lines[2]).toContain(words);
    expect(lines[5]).toBe("S7.6 Title of S7.6Dropped");
    expect(await js("[...document.querySelectorAll('#x-now .card')].filter((c) => c.querySelector('.parts')).map((c) => [c.querySelector('h3').textContent, ...[...c.querySelectorAll('li p:first-child > b')].map((b) => b.textContent)])"))
      .toEqual([["S12 Twelve", "S12.12"], ["S7 Seven", "S7.3", "S7.4"], ["S1P Planned", "S1P.1"]]);
    expect(await texts("#x-now")).toEqual([expect.not.stringContaining("No part is being worked on")]);
    expect((await texts("#x-now .next")).join()).not.toContain("S1P");
    await js("document.querySelector('.node[data-k=nodeS12]').click()");
    expect(await texts("#x-panel .parts > li")).toHaveLength(12);
    expect(await tooWide()).toEqual([]);
    await js("document.querySelector('#x-decs a[href=\"#S7.3\"]').click()");
    expect(await texts("#x-panel .phead .id")).toEqual(["S7"]);
    expect((await texts("#x-panel .here"))[0]).toContain("S7.3");
    expect(await js("location.hash")).toBe("#S7.3");
    await js("openItem('S12.12')");
    const place = () => js("[document.querySelector('#x-panel .here b').textContent, Math.round(document.querySelector('#x-panel .here').getBoundingClientRect().top), document.activeElement.closest('li')?.id]");
    await js("document.getElementById('x-panel-S12.11').querySelector('a').focus({ preventScroll: true })");
    const before = await place();
    twelve[0].note = "Something long happened here. ".repeat(20);
    await js("load()");
    expect(await texts("#x-panel .parts > li:first-child")).toEqual([expect.stringContaining("Something long")]);
    expect(await place()).toEqual(before);
    expect(before).toEqual(["S12.12", expect.any(Number), "x-panel-S12.11"]);
    // The reader is inside a last part taller than the panel when the first one grows.
    const offset = (id: string) => js(`Math.round(document.getElementById("x-panel-${id}").getBoundingClientRect().top - document.querySelector(".pbody").getBoundingClientRect().top)`);
    twelve[11].gate = "Every phone on the list. ".repeat(120);
    await js("load()");
    await js("(() => { document.getElementById('x-panel-S12.12').scrollIntoView(); document.querySelector('.pbody').scrollTop += 90; })()");
    expect(await offset("S12.12")).toBe(-90);
    twelve[0].note += "Longer still. ".repeat(10);
    twelve[1].note = "And another. ".repeat(20);
    await js("load()");
    expect(Math.abs(await offset("S12.12") + 90)).toBeLessThanOrEqual(1); // a box scrolls by whole pixels
    // Parts below what the reader sees must not hold the place: here the proof between the two grows.
    const long = "A long line of text. ".repeat(60), tall = data["dag.json"].nodes.find((n: any) => n.id === "S12");
    Object.assign(tall, { intent: long, gate: long });
    await js("load()");
    await js("document.querySelector('.pbody').scrollTop = 40");
    expect(await offset("S12.1")).toBeGreaterThan(await js("document.querySelector('.pbody').clientHeight"));
    tall.evidence = { result: long };
    await js("load()");
    expect(await texts("#x-panel .proof")).toHaveLength(1);
    expect(await js("document.querySelector('.pbody').scrollTop")).toBe(40);
    await set("lane", "S7");
    expect(await texts("#x-decs .id")).toEqual(["D99"]);
    expect(await errors()).toEqual([]);
  });

  test("a hostile string is text everywhere, and broken records do not stop the page", async () => {
    const bad = `<img src=x onerror="window.owned=1"><script>window.owned=1</script>`, trap = "javascript:window.owned=1";
    const poison = (v: any, key = ""): any => Array.isArray(v) ? (key === "needs" ? v : key === "prs" ? [trap] : [...v.map((x) => poison(x)), null, 7]) : v && typeof v === "object"
      ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, poison(x, k)]))
      : typeof v === "string" && !["id", "track", "status", "choice", "lane"].includes(key) ? (key === "proof" ? trap : bad.repeat(3)) : v;
    const data = poison(example), done = example["dag.json"].nodes.find((n: any) => n.status === "done");
    data["dag.json"].nodes.push({ id: "__proto__", status: "constructor", needs: ["X1"] }, { id: "X1", needs: ["__proto__", "nobody"], track: 5 },
      { id: bad, status: bad, needs: [] }, { id: "\ud800", status: "working" }, { id: "OK1", status: "done", evidence: { proof: "https://example.test/run" } });
    data["decisions.json"].push({ id: bad, lane: bad, kind: bad, by: bad, undo: bad, options: [{ text: "no id" }, 7], votes: { codex: null } },
      { id: "TWICE", options: [{ id: "a", text: "First" }, { id: "a", text: "Second" }], choice: "a", votes: { codex: "a" }, by: "panel" }, { question: "no id" });
    data["report.json"].audit = { by: "someone", not_rerun: [{}] };
    data["dag.json"].nodes[0].parts = [7, null, { title: "no id" }, { id: bad, title: bad, status: bad, needs: ["nobody"], worker: bad, gate: bad, evidence: { proof: trap } }, { id: bad }];
    await open(data, `#${done.id}`);
    expect((await texts("#x-panel .proof code"))[0]).toBe(trap);
    await js("document.querySelectorAll('details').forEach((d) => { d.open = true; })");
    await js("new Promise((ok) => setTimeout(ok, 100))"); // a fold draws its rows on toggle
    await js("document.querySelectorAll('.rmain').forEach((b) => b.click())");
    await js("new Promise((ok) => setTimeout(ok, 200))");
    expect(await errors()).toEqual([]);
    expect(await texts(".id")).not.toContain("");
    expect(await texts("#x-report")).toEqual([expect.not.stringContaining("every check was rerun")]);
    await js("openItem('TWICE')");
    expect(await texts("#x-panel .oh b")).toEqual(["Not chosen", "Not chosen"]);
    expect(await texts("#x-panel .oh .tag")).toEqual([]);
    expect(await js("window.owned === undefined && !document.querySelector('img, main script')")).toBe(true);
    expect(await js("[...new Set([...document.links].map((a) => a.protocol))].sort()")).toEqual(["http:", "https:"]);
    expect(await texts("#x-title")).toEqual([bad.repeat(3)]);
    expect(await texts(".node b")).toEqual(expect.arrayContaining(["X1", "OK1", bad]));
    expect(await tooWide()).toEqual([]);
  });

  test("a failed refresh keeps the last data and says so, and new data shows without a reload", async () => {
    const stale = () => js("(() => { const e = document.getElementById('x-stale'); return e.hidden ? '' : e.textContent; })()");
    await open({ ...example, "report.json": "<!DOCTYPE html><title>Not found</title>" });
    expect(await stale()).toBe("");
    files = { ...example, "report.json": '{"outcome":' };
    await js("load()");
    expect(await stale()).toContain("Could not refresh");
    await open(example);
    const broken = [() => { down = true; }, ...[{ "dag.json": [] }, { "decisions.json": {} }, { "report.json": undefined }, { "report.json": '{"outcome":' }].map((f) => () => { files = { ...example, ...f }; })];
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
    const focus = () => js("[document.activeElement.closest('section, aside')?.id, document.activeElement.getAttribute('href') ?? document.activeElement.textContent]");
    const refresh = async (title: string) => { files = { ...example, "dag.json": { ...example["dag.json"], title } }; await js("load()"); expect(await texts("#x-title")).toEqual([title]); };
    await js("(() => { const a = document.querySelector('#x-needs a.ref'); a.focus(); a.click(); [...document.querySelectorAll('#x-panel .btn')].at(-1).focus(); })()");
    await refresh("Newer");
    expect(await stale()).toBe("");
    expect(await focus()).toEqual(["x-panel", "Close"]);
    await js("document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }))");
    expect(await focus()).toEqual(["x-needs", `#${example["dag.json"].needs_owner[0].blocks[0]}`]);

    // Reading the report: first with news above it, then in the middle of a long table that grows at its end.
    const { "report.json": report, "dag.json": dag } = example, lanes = (n: number) => ({ ...example, "report.json": { ...report, lanes: Array(n).fill(report.lanes[0]) } });
    const top = (selector: string) => js(`document.querySelector(${JSON.stringify(selector)}).getBoundingClientRect().top`);
    const stays = async (selector: string, at: number, next: Record<string, unknown>) => {
      await js(`scrollBy({ top: ${await top(selector)} - ${at}, behavior: "instant" })`);
      const stood = await top(selector);
      files = next;
      await js("load()");
      expect(Math.abs((await top(selector)) - stood)).toBeLessThanOrEqual(1);
    };
    await stays("#x-report .cols h3", 200, { ...example, "dag.json": { ...dag, needs_owner: [...dag.needs_owner, { what: "One more thing" }] } });
    expect(await texts("#x-needs h3")).toContain("One more thing");
    files = lanes(90);
    await js("load()");
    await stays("#x-report thead", -900, lanes(120));
    expect(await texts("#x-report tbody tr")).toHaveLength(120);

    const fold = "document.querySelector('#x-steps details')", settle = "new Promise((ok) => setTimeout(ok, 100))";
    await js(`${fold}.open = true`); await js(settle);
    await js(`${fold}.querySelector('.rmain').click()`);
    await refresh("An open row stays open");
    expect(await js(`${fold}.open && !${fold}.querySelector('.rbody').hidden`)).toBe(true);
    await js(settle); await js(`${fold}.open = false`); await js(settle);
    await refresh("A closed fold stays closed");
    expect(await js(`${fold}.open`)).toBe(false);
  });

  test("a host that reloads the page gives the reader everything back", async () => {
    const step = example["dag.json"].nodes.find((n: any) => n.status === "done"), one = example["decisions.json"][0];
    const many = Array.from({ length: 60 }, (_, i) => ({ ...one, id: `D${900 + i}`, lane: step.id, question: `Repeated question ${i}`, replaces: i === 59 ? "D900" : null }));
    const data = { ...example, "dag.json": { ...example["dag.json"], nodes: example["dag.json"].nodes.map((n: any) => (n === step ? { ...n, gate: "A long line of text. ".repeat(60), intent: "Another long one. ".repeat(60) } : n)) }, "decisions.json": [...example["decisions.json"], ...many] };
    const look = () => js(`(() => { const id = (e) => document.getElementById("x-" + e), y = (e) => Math.round(e?.getBoundingClientRect().top ?? 0); return {
      panel: document.querySelector("#x-panel .id")?.textContent, panelScroll: document.querySelector(".pbody")?.scrollTop, filters: [id("lane").value, id("kind").value], search: id("q").value,
      replaced: id("old").getAttribute("aria-pressed"), rows: document.querySelectorAll("#x-decs .row").length, open: [...document.querySelectorAll(".row.open")].map((e) => e.id),
      graph: id("dag").className, sideways: Math.round(id("scroll").scrollLeft), theme: id("theme").textContent, scrolled: scrollY > 1000, place: y(id("row-logD930")), focus: document.activeElement.id || document.activeElement.textContent }; })()`);
    const hot = (rest: string) => `window.claude = { hot: { snapshot: (take) => { window.take = take; }, ${rest} } };`;
    host = hot("");
    await open(data);
    const fresh = await look();
    await set("lane", step.id); await set("kind", one.kind); await set("q", "repeated question");
    await js("['old', 'theme', 'fit'].forEach((id) => document.getElementById('x-' + id).click())");
    await js("document.querySelector('#x-decs .pager button').click()");
    await js(`(() => { document.querySelector('[data-k="logD930"]').click(); openItem(${JSON.stringify(step.id)}); document.querySelector(".pbody").scrollTop = 50; document.getElementById("x-scroll").scrollLeft = 70; document.getElementById("x-row-logD930").scrollIntoView({ behavior: "instant" }); scrollBy({ top: -200, behavior: "instant" }); document.getElementById("x-lane").focus({ preventScroll: true }); })()`);
    const before = await look(), state = await js("JSON.stringify(window.take())");
    for (const k in before) expect([k, before[k]]).not.toEqual([k, fresh[k]]);
    // The new version has news above the reader's place, and one more decision in the menu that has the focus.
    const newer = { ...data, "dag.json": { ...data["dag.json"], needs_owner: [...data["dag.json"].needs_owner, { what: "One more thing" }] }, "decisions.json": [...data["decisions.json"], { ...one, id: "D999", lane: step.id, kind: "another" }] };
    for (const way of [`ready: (start) => setTimeout(start, 50, ${state})`, `data: ${state}`]) {
      await js("localStorage.clear()"); // some hosts block it, and the theme has to come back anyway
      host = hot(way);
      await open(newer);
      expect(await texts("#x-needs h3")).toContain("One more thing");
      expect(await look()).toEqual(before);
      expect(await js("JSON.parse(JSON.stringify(window.take())).ui.item")).toBe(step.id);
    }
    await open({ ...newer, "dag.json": { title: "Without that step" }, "decisions.json": example["decisions.json"] });
    expect(await texts("#x-title")).toEqual(["Without that step"]);
    expect(await js("document.getElementById('x-panel').hidden && document.getElementById('x-stale').hidden")).toBe(true);
    expect(await errors()).toEqual([]);

    await open({});
    await js("document.getElementById('x-theme').click()");
    expect(JSON.parse(await js("JSON.stringify(window.take())"))).toEqual({ ...JSON.parse(state), theme: "dark" });
    host = hot("data: { ui: {} }");
    await open(example);
    expect(await texts("#x-title")).toEqual([example["dag.json"].title]);
    host = "";
  });
});
