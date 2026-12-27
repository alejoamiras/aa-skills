import { afterAll, afterEach, beforeAll, describe, expect, test } from "bun:test";
import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const PAGE = join(import.meta.dir, "../skills/orchestrate/page");
const read = (file: string) => readFileSync(join(PAGE, file), "utf8"), html = read("index.html");
const script = html.slice(html.lastIndexOf("<script>") + 8, html.lastIndexOf("</script>")), dag = JSON.parse(read("example/dag.json"));
const decisions = read("example/decisions.jsonl").trim().split("\n").map((l) => JSON.parse(l));
const example = { "dag.json": dag, "decisions.json": decisions, "report.json": JSON.parse(read("example/report.json")) };
const steps: any[] = dag.nodes, withParts = steps.find((n) => n.status === "working" && n.parts);
test("the page is one file of at most 90 KB that loads its data only, and has no way to turn it into markup or code", () => {
  expect(Buffer.byteLength(html)).toBeLessThanOrEqual(90_000);
  new Function(script); // parses it, runs nothing
  expect(html).not.toMatch(/<(link|iframe|img)\b|<script[^>]+src|@import|\bimport\s*\(/i);
  expect(html.slice(0, html.indexOf("</style>"))).not.toContain("url(");
  expect(html.match(/https?:\/\/[^\s"'`)]+/g)).toEqual(["http://www.w3.org/2000/svg"]);
  expect(script.match(/\bfetch\(/g)).toHaveLength(1);
  expect(html.match(/<\/title>\n<meta name="claude:search" content="([^"]+)">/)?.[1].length).toBeWithin(1, 600);
  expect(script).not.toMatch(/innerHTML|outerHTML|insertAdjacentHTML|document\.write|createContextualFragment|DOMParser|srcdoc|\beval\b|new Function/);
});
const escape = "document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }))";
const playwright = join(homedir(), ".cache/ms-playwright");
const downloaded = existsSync(playwright) ? [...new Bun.Glob("chromium*/*/chrome{,-headless-shell}").scanSync({ cwd: playwright, absolute: true })].sort() : [];
const browser = process.env.BUN_CHROME_PATH ?? ["google-chrome", "chromium", "chromium-browser"].map((b) => Bun.which(b)).find(Boolean) ?? downloaded.at(-1);

describe.skipIf(!browser)("in a real browser", () => {
  let files: Record<string, unknown> = example, down = false, host = "", view: any, server: ReturnType<typeof Bun.serve>;
  const js = (code: string) => view.evaluate(code);
  const texts = (selector: string) => js(`[...document.querySelectorAll(${JSON.stringify(selector)})].map((e) => e.textContent)`);
  const click = (selector: string) => js(`document.querySelector(${JSON.stringify(selector)}).click()`);
  const search = (words: string, track = "") => js(`$("q").value = ${JSON.stringify(words)}, $("track").value = ${JSON.stringify(track)}, $("q").oninput()`);
  const top = (selector: string) => js(`Math.round(document.querySelector(${JSON.stringify(selector)}).getBoundingClientRect().top)`);
  const settle = () => js("new Promise((ok) => setTimeout(ok, 300))"); // the sheet has come in, and a fold has told that it opened
  afterEach(async () => { expect(await js("window.seen")).toEqual([]); host = ""; });
  async function open(data: Record<string, unknown>, hash = "", width = 360) {
    files = data; down = false; await view.resize(width, 800);
    await view.navigate(`${server.url}${Math.random()}/${hash}`);
    await js("new Promise((ok) => { const t = setInterval(() => { if (document.getElementById('x-title').textContent !== 'Loading…') { clearInterval(t); ok(1); } }, 20); })");
  }
  // body clips what is too wide, so the document's own width proves nothing.
  const tooWide = () => js(`[...document.querySelectorAll("header *, nav *, main *, #x-sheet *")]
    .filter((e) => !e.closest("#x-scroll") && e.getBoundingClientRect().right > innerWidth + 1).map((e) => e.outerHTML.slice(0, 80))`);
  beforeAll(async () => {
    const watch = "window.seen = []; addEventListener('error', (e) => seen.push(e.message)); addEventListener('unhandledrejection', (e) => seen.push(`${e.reason}`));";
    server = Bun.serve({ port: 0, hostname: "127.0.0.1", fetch(req) {
      const name = new URL(req.url).pathname.split("/").at(-1)!, file = files[name];
      if (!name) return new Response(html.replace("<head>", `<head><script>${watch}${host}</script>`), { headers: { "content-type": "text/html" } });
      if (down) return new Response("", { status: 500 });
      return !file ? new Response("", { status: 404 }) : typeof file === "string" ? new Response(file) : Response.json(file);
    } });
    view = new Bun.WebView({ width: 360, height: 800, backend: { type: "chrome", path: browser, argv: ["--no-sandbox"] } } as any);
    await view.navigate(server.url.href); // a cold browser can need longer to start than a test may take
  }, 60_000);
  afterAll(() => { view?.close(); server?.stop(true); });

  test("a phone shows the asks first, then plan, decisions and report, and nothing is wider than it", async () => {
    await open(example);
    expect(await texts("#x-title, #x-sum .big")).toEqual([dag.title, "8of 15 steps done1 dropped"]);
    expect(await texts("#x-nav a, main h2")).toEqual(["Needs you2", "Plan", "Decisions12", "Report", "Needs you", "The plan", "Decisions", "Promises and report"]);
    expect(await texts(".ask h3")).toEqual([dag.needs_owner[0].what, decisions.find((d) => d.by === "open").name]);
    expect(await js("document.querySelector('.ask').getBoundingClientRect().bottom < innerHeight")).toBe(true);
    expect((await texts(".promise > span")).map((t: string) => t.trim())).toEqual(["Kept", "Partly kept", "Not kept yet"]);
    expect(await texts("#x-report tfoot")).toEqual(["Total964.3at least $92.50"]);
    expect(await tooWide()).toEqual([]);
    // What can start: nothing behind an open step, a dropped one between or not, behind the owner, or to be built before the approval.
    const small = (id: string, status: string, needs: string[] = []) => ({ id, title: id, track: "one", status, needs });
    const nodes = [small("stuck", "blocked"), small("cut", "dropped", ["stuck"]), small("behind", "planned", ["cut", "stuck"]), small("asked", "planned"), small("free", "planned"),
      { ...small("unapproved", "planned"), kind: "build" }];
    await open({ "dag.json": { nodes, needs_owner: [{ what: "Sign it", blocks: ["asked"] }] } });
    expect(await texts("#x-sum .lines a")).toEqual(["stuck", "free"]);
    await open({ "dag.json": { ...dag, needs_owner: [] }, "decisions.json": [] });
    expect(await texts("#x-needs, #x-decs")).toEqual(["Nothing needs you right now.", "No decisions yet."]);
    expect(await texts("#x-report h2, #x-report li")).toEqual(["Promises", ...dag.promises.map((p: any) => p.text)]);
  });

  test("no id, command or commit is in sight while everything is closed", async () => {
    const items = steps.flatMap((n) => [n, ...(n.parts ?? [])]), proofs = items.flatMap((n) => [n.evidence?.proof, n.evidence?.commit?.slice(0, 7)]);
    const ids = [...items, ...dag.tracks, ...dag.promises, ...decisions].map((x) => x.id).filter((id) => id.includes("-")); // a single word is no code
    await open(example, "", 1440); await click("#x-old");
    const map = await js("document.body.innerText");
    await click("[data-k=view-list]"); const seen = map + (await js("document.body.innerText"));
    for (const words of [decisions[0].name, steps[0].title, withParts.intent]) expect(seen).toContain(words);
    expect([...ids, ...proofs, dag.start[0].commit.slice(0, 7)].filter((code) => code && seen.includes(code))).toEqual([]);
  });

  test("on the map no box covers another, no line crosses a box, and a finished track folds in a large plan", async () => {
    await open(example, "", 1440);
    expect(await texts(".node .t")).toEqual(expect.arrayContaining(steps.map((n) => n.title)));
    expect(await texts(".node .foot")).toEqual(["3 of 61 blocked", "0 of 12"]);
    expect(await js("$('scroll').scrollWidth <= $('scroll').clientWidth")).toBe(true);
    const crossed = `(() => { const boxes = G.shown.map((s) => [s.x + 1, s.y + 1, s.x + G.w - 1, s.y + s.h - 1]), at = (x, y) => boxes.some(([l, t, r, b]) => x > l && x < r && y > t && y < b);
      const along = (e) => Array.from({ length: e.getTotalLength() / 3 }, (_, i) => e.getPointAtLength(3 * i));
      return [boxes.filter((a, i) => boxes.some((b, j) => j > i && a[0] < b[2] && b[0] < a[2] && a[1] < b[3] && b[1] < a[3])).length,
        [...document.querySelectorAll(".e")].filter((e) => along(e).some((p) => at(p.x, p.y))).length]; })()`;
    expect(await js(crossed)).toEqual([0, 0]);
    const more = Array.from({ length: 12 }, (_, i) => ({ id: `extra-${i}`, title: `Extra ${i}`, track: "more", status: "done", needs: i ? [`extra-${i - 1}`] : [] }));
    await open({ "dag.json": { ...dag, tracks: [...dag.tracks, { id: "more", title: "More" }], nodes: [...more, ...steps] } }, "", 1440);
    expect(await texts(".lane.shut")).toEqual(["More12 of 12 doneShow"]);
    expect(await texts(".node")).toHaveLength(steps.length);
    await js("openItem('extra-0')"); await click(".lane.shut button"); expect(await texts("#x-sheet h3")).toEqual(["Extra 0"]);
    expect(await texts(".node")).toHaveLength(steps.length + 12);
    expect(await js(crossed)).toEqual([0, 0]);
    const arrow = 'document.activeElement.dispatchEvent(new KeyboardEvent("keydown", { key: "ArrowRight", bubbles: true }))';
    await js(`document.querySelector(".node").focus(), ${arrow}, draw(...data), ${arrow}`);
    expect(await js("[...document.querySelectorAll('.node')].filter((e) => e.tabIndex === 0).map((e) => e === document.activeElement)")).toEqual([true]);
    await js("closeSheet(), $('scroll').scrollLeft = 0, G.shown.find((s) => s.x > 900 && s.x + G.w < G.room).el.focus()"); await view.resize(900, 800); await settle();
    expect(await js("box(document.activeElement).right <= box($('scroll')).right && box(document.activeElement).left > 400")).toBe(true);
  });

  test("the decisions: architecture first, then the rest, with search, pills and more on demand", async () => {
    const names = (xs: any[]) => xs.map((d) => d.name), arch = (d: any) => d.kind === "architecture", shown = () => texts(".dec b");
    const now = decisions.filter((d) => !decisions.some((e) => e.replaces === d.id)).reverse(), sorted = [...now.filter(arch), ...now.filter((d) => !arch(d))];
    await open(example);
    expect(await texts("#x-decs h3")).toEqual(["Architecture", "Everything else"]);
    expect(await shown()).toEqual(names(sorted));
    await click("[data-k=pill-hard]"); expect(await shown()).toEqual(names(sorted.filter((d) => d.undo !== "cheap")));
    await click("[data-k=pill-all]"); await search(now[3].options.find((o: any) => o.why_not).why_not);
    expect(await shown()).toEqual([now[3].name]); await search(""); await click("#x-old"); expect(await shown()).toHaveLength(decisions.length);
    const many = Array.from({ length: 60 }, (_, i) => ({ ...decisions[0], id: `one-more-${i}`, name: `One more ${i}`, lane: i % 2 ? steps[0].id : "project" }));
    await open({ "dag.json": dag, "decisions.json": many });
    expect(await shown()).toHaveLength(12);
    await click("[data-k=more-rest]"); expect(await shown()).toHaveLength(37);
    await search("", `track-${steps[0].track}`); expect(await texts("#x-count")).toEqual(["30 of 60 decisions"]);
  });

  test("one sheet opens a step, a part or a decision, from the address or from anywhere", async () => {
    const d = decisions.find((x) => x.replaces), part = withParts.parts[0];
    const sheet = async () => (await texts("#x-sheet"))[0], closed = () => js("$('sheet').hidden");
    await open(example, `#decision-${d.id}`, 1440);
    for (const words of [d.question, d.why, d.revisit, ...d.options.flatMap((o: any) => [o.text, o.why_not ?? ""])]) expect(await sheet()).toContain(words);
    expect(await js("document.querySelector('main').inert")).toBe(false); // the map stays in use beside it
    await click(`[data-k=node-${withParts.id}]`);
    expect(await sheet()).toContain(withParts.gate);
    expect(await js("[document.querySelector('.body').innerText.includes('bun run'), location.hash]")).toEqual([false, `#${withParts.id}`]);
    expect(await texts("#x-sheet .fold code")).toContain(part.evidence.proof);
    expect(await texts(".node.on .t")).toEqual(expect.arrayContaining(steps.filter((n) => withParts.needs.includes(n.id)).map((n) => n.title)));
    await click("#x-goal"); expect(await closed()).toBe(true);
    await open(example, `#${part.id}`);
    expect(await texts("#x-sheet .here .t")).toEqual([part.title]);
    expect(await js("document.querySelector('main').inert && !$('scrim').hidden")).toBe(true);
    expect(await tooWide()).toEqual([]);
    await js(escape); expect(await closed()).toBe(true);
    await js(`document.querySelector(".ask .chip").focus(), document.activeElement.click(), ${escape}`);
    expect(await js("document.activeElement.className")).toContain("chip");
  });

  test("a hostile string is text everywhere, and broken records do not stop the page", async () => {
    const bad = `<img src=x onerror="window.owned=1"><script>window.owned=1</script>`, trap = "javascript:window.owned=1";
    const keep = ["id", "track", "status", "choice", "lane", "by", "undo", "kind", "met"];
    const poison = (v: any, key = ""): any => Array.isArray(v) ? (key === "needs" ? v : [...v.map((x) => poison(x)), null, 7])
      : v && typeof v === "object" ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, poison(x, k)]))
      : typeof v === "string" && !keep.includes(key) ? (key === "proof" ? trap : bad.repeat(3)) : v;
    const data = poison(example), done = steps.find((n) => n.status === "done");
    data["dag.json"].nodes.push({ id: "__proto__", status: "constructor", needs: ["x-one"] }, { id: "x-one", needs: ["__proto__", "nobody"], track: 5 }, { id: bad, status: bad });
    data["decisions.json"].push({ id: bad, lane: bad, by: bad, undo: bad, options: [{ text: "no id" }, 7], votes: { codex: null } }, { question: "no id" },
      { id: "twice", options: [{ id: "a", text: "First" }, { id: "a", text: "Second" }], choice: "a", by: "panel" });
    data["report.json"].promises[0].proof = "https://example.test/run";
    data["report.json"].audit = { by: "someone", not_rerun: [{}] };
    data["dag.json"].nodes[0].parts = [7, null, { title: "no id" }, { id: bad, title: bad, status: bad, needs: ["nobody"], evidence: { proof: trap } }, { id: bad }];
    await open(data, `#${done.id}`);
    expect((await texts("#x-sheet .fold code"))[0]).toBe(trap);
    expect(await tooWide()).toEqual([]);
    for (const to of ["decision-date-picker", "decision-" + bad, bad, "x-one"]) expect(await js(`openItem(${JSON.stringify(to)})`)).toBe(true);
    await js("openItem('decision-twice')"); expect(await texts("#x-sheet .opt b")).toEqual(["Not chosen", "Not chosen"]);
    await click("[data-k=view-map]"); expect(await texts("#x-report")).toEqual([expect.not.stringContaining("every check ran again")]);
    expect(await js("window.owned === undefined && !document.querySelector('img, main script')")).toBe(true);
    expect(await js("[...new Set([...document.links].map((a) => a.protocol))].sort()")).toEqual(["http:", "https:"]);
  });

  test("a failed refresh keeps the last data and says so, and new data keeps the reader's place", async () => {
    const stale = () => js("$('stale').hidden ? '' : $('stale').textContent");
    await open({ ...example, "report.json": "<!DOCTYPE html><title>Not found</title>" }); // how some hosts say that there is no report yet
    expect(await stale()).toBe("");
    await open(example);
    for (const broken of [null, { "dag.json": [] }, { "decisions.json": {} }, { "report.json": undefined }, { "report.json": '{"outcome":' }]) {
      down = !broken; files = { ...example, ...broken };
      await js("load()");
      expect(await stale()).toContain("Could not refresh");
      expect(await texts("#x-title, .lead")).toEqual([dag.title, example["report.json"].outcome]);
    }
    // The reader is at a row of the decisions, and has a step open at one of its parts, when news arrives above both.
    const row = "[data-k=log-paid-test-service]", part = withParts.parts[4].id, nodes = structuredClone(steps), places = async () => [await top(row), await top("#x-part-" + part)];
    await js(`document.querySelector("${row}").scrollIntoView({ block: "center", behavior: "instant" }), openItem("${part}")`);
    await js("document.querySelector('#x-sheet .fold summary').focus({ preventScroll: true })"); await settle();
    const before = await places();
    nodes.find((n: any) => n.id === withParts.id).parts[0].note = "Something long happened here. ".repeat(9);
    down = false; files = { ...example, "dag.json": { ...dag, nodes, title: "Newer", needs_owner: [...dag.needs_owner, { what: "One more thing" }] } };
    await js("load()");
    expect([await stale(), ...(await texts("#x-title, .ask h3"))].slice(0, 4)).toEqual(["", "Newer", dag.needs_owner[0].what, "One more thing"]);
    for (const [i, place] of (await places()).entries()) expect(Math.abs(place - before[i])).toBeLessThanOrEqual(1); // a view scrolls by whole pixels
    expect(await js("document.activeElement.textContent")).toBe("Technical details");
  });

  test("a host that reloads the page gives the reader everything back", async () => {
    const look = () => js(`(() => { const one = (s) => document.querySelector(s); return {
      sheet: one("#x-sheet h3")?.textContent, scrolled: one(".body")?.scrollTop, search: $("q").value, old: $("old").textContent, pill: one("#x-pills [aria-pressed=true]").dataset.k,
      map: !$("scroll").hidden, sideways: $("scroll").scrollLeft, fold: one("[data-k=cost]").parentElement.open, focus: document.activeElement.dataset.k }; })()`);
    const hot = (rest: string) => `window.claude = { hot: { snapshot: (take) => { window.take = take; }, ${rest} } };`;
    host = hot(""); await open(example);
    const fresh = await look();
    for (const e of ["#x-old", "[data-k=pill-hard]", "[data-k=view-map]", "[data-k=cost]"]) await click(e);
    await search("the");
    await js(`$("scroll").scrollLeft = 70, openItem("${withParts.id}"), $("report").scrollIntoView({ behavior: "instant" })`);
    await js("document.querySelector('.body').scrollTop = 50, document.querySelector('.body').focus()"); await settle();
    const before = await look(), place = await top("#x-report"), state = await js("JSON.stringify(window.take())");
    for (const k in before) expect([k, before[k]]).not.toEqual([k, fresh[k]]);
    const newer = { ...example, "dag.json": { ...dag, needs_owner: [...dag.needs_owner, { what: "One more thing" }] } };
    for (const way of [`ready: (start) => setTimeout(start, 50, ${state})`, `data: ${state}`]) {
      host = hot(way); await open(newer);
      expect(await texts(".ask h3")).toContain("One more thing");
      expect(await look()).toEqual(before);
      expect(Math.abs((await top("#x-report")) - place)).toBeLessThanOrEqual(1);
    }
    host = hot('data: { ui: { open: [], show: 25, item: "site-tests" }, left: 0 }'); await open(example); // an older page's state
    expect(await js("[$('stale').hidden, $('sheet').hidden, $('q').value, document.querySelectorAll('.dec').length]")).toEqual([true, true, "", 12]);
    host = hot(`data: ${state}`); await open({ "dag.json": { title: "Without that step" } });
    expect(await js("$('sheet').hidden && $('stale').hidden")).toBe(true);
  });
});
