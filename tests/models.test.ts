import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const ROOT = join(import.meta.dir, "..");
const READER = join(ROOT, "lib/models.sh");
// Strict JSON.parse is the gate: it refuses what jq accepts (NaN, a second document), so a committed table reads the
// same in both.
const table = JSON.parse(readFileSync(join(ROOT, "lib/models.json"), "utf8"));

const MODEL = /^[a-z0-9][a-z0-9.-]*$/;
// The efforts each family's CLI takes; orchy and protocol entries hold a model only.
const EFFORTS: Record<string, string[]> = {
  codex: ["minimal", "low", "medium", "high", "xhigh"],
  claude: ["low", "medium", "high", "xhigh", "max"],
  kimi: ["off", "low", "high", "max"],
  gemini: ["low", "medium", "high"],
};
const FAMILIES = ["claude", "codex", "gemini", "kimi"];

type Leaf = { key: string; group: string; field: "model" | "effort"; value: unknown };
const leaves: Leaf[] = Object.entries(table.defaults as Record<string, Record<string, Record<string, unknown>>>).flatMap(
  ([group, roles]) =>
    Object.entries(roles).flatMap(([role, fields]) =>
      Object.entries(fields).map(([field, value]) => ({ key: `${group}.${role}.${field}`, group, field: field as Leaf["field"], value })),
    ),
);

test("the table is version 1 with defaults and best_for", () => {
  expect(table.version).toBe(1);
  expect(Object.keys(table).sort()).toEqual(["best_for", "defaults", "version"]);
  expect(leaves.length).toBeGreaterThan(0);
});

test("every default is a model or an effort its family takes", () => {
  for (const { key, group, field, value } of leaves) {
    expect(["model", "effort"], key).toContain(field);
    expect(typeof value, key).toBe("string");
    if (field === "model") expect(value, key).toMatch(MODEL);
    else expect(EFFORTS[group], `${key}: only a family's own role has an effort`).toContain(value as string);
  }
  for (const [role, fields] of Object.entries(table.defaults.protocol)) expect(Object.keys(fields as object), role).toEqual(["model"]);
  for (const [role, fields] of Object.entries(table.defaults.orchy)) expect(Object.keys(fields as object), role).toEqual(["model"]);
});

test("best_for entries: a family, a note with its source and confidence, a date, a model and needs only where named", () => {
  const kinds = Object.entries(table.best_for as Record<string, unknown[]>);
  expect(kinds.length).toBeGreaterThan(0);
  for (const [kind, entries] of kinds) {
    expect(kind).toMatch(/^[a-z0-9][a-z0-9-]*$/);
    expect(entries.length, kind).toBeGreaterThan(0);
    for (const e of entries as Record<string, unknown>[]) {
      for (const k of Object.keys(e)) expect(["family", "model", "note", "source", "confidence", "as_of", "needs"], `${kind}: ${k}`).toContain(k);
      expect(FAMILIES, kind).toContain(e.family as string);
      expect(typeof e.note === "string" && e.note.length > 0, kind).toBe(true);
      expect(typeof e.source === "string" && e.source.length > 0, kind).toBe(true);
      expect(["low", "moderate", "high"], kind).toContain(e.confidence as string);
      expect(e.as_of, kind).toMatch(/^\d{4}-\d{2}-\d{2}$/);
      if ("model" in e) expect(e.model, kind).toMatch(MODEL);
      if ("needs" in e) expect(typeof e.needs === "string" && e.needs.length > 0, kind).toBe(true);
    }
  }
});

test("the reader prints every default exactly as the table holds it", () => {
  for (const { key, value } of leaves) {
    const r = Bun.spawnSync([READER, key]);
    expect(r.exitCode, `${key}: ${r.stderr}`).toBe(0);
    expect(r.stdout.toString(), key).toBe(`${value}\n`);
  }
});

test("the reader prints every best_for kind as the table holds it", () => {
  for (const [kind, entries] of Object.entries(table.best_for as Record<string, unknown[]>)) {
    const r = Bun.spawnSync([READER, "best", kind]);
    expect(r.exitCode, `${kind}: ${r.stderr}`).toBe(0);
    expect(r.stdout.toString(), kind).toBe(entries.map((e) => `${JSON.stringify(e)}\n`).join(""));
  }
});

// Every script default that names a model or an effort, by the key its line reads. A site that loses its call, or that
// writes a default value back next to it, fails here.
const SITES: [string, string[]][] = [
  ["skills/codex/scripts/run-codex.sh", ["codex.consult.effort", "codex.consult.model"]],
  ["skills/codex/scripts/resume-codex.sh", ["codex.consult.effort", "codex.consult.model"]],
  ["skills/codex/scripts/image-codex.sh", ["codex.image.effort", "codex.image.model"]],
  ["skills/codex/scripts/writer-codex.sh", ["codex.writer.effort", "codex.writer.model"]],
  ["skills/claude/scripts/run-claude.sh", ["claude.consult.effort", "claude.consult.model"]],
  ["skills/claude/scripts/resume-claude.sh", ["claude.consult.effort", "claude.consult.model"]],
  ["skills/claude/scripts/writer-claude.sh", ["claude.writer.effort", "claude.writer.model"]],
  ["skills/kimi/scripts/run-kimi.sh", ["kimi.consult.effort"]],
  ["skills/kimi/scripts/resume-kimi.sh", ["kimi.consult.effort"]],
  ["skills/gemini/scripts/run-gemini.sh", ["gemini.consult.effort"]],
  ["skills/gemini/scripts/worker-gemini.sh", ["gemini.worker.model", "gemini.worker.effort"]],
  ["skills/start-orchy/scripts/orchy/leads.sh", ["orchy.lead.model"]],
  ["skills/start-orchy/scripts/orchy/codexlead.sh", ["codex.lead.effort", "codex.lead.model"]],
  ["skills/start-orchy/scripts/orchy/schedules.sh", ["orchy.lead.model", "protocol.codex_leg.model"]],
];
const READ = /\b(?:consult_model|gc_default|gw_default|cfg_or [a-z_.]+) ([a-z_]+\.[a-z_]+\.(?:model|effort))\b/g;

test("each script default is read through the table, with no default value beside it", () => {
  const values = [...new Set(leaves.map((l) => l.value as string))];
  for (const [file, keys] of SITES) {
    const lines = readFileSync(join(ROOT, file), "utf8").split("\n").filter((l) => !/^\s*#/.test(l));
    for (const key of keys) {
      const hits = lines.filter((l) => [...l.matchAll(READ)].some((m) => m[1] === key));
      expect(hits.length, `${file} reads ${key}`).toBeGreaterThan(0);
      for (const line of hits)
        for (const v of values) expect(new RegExp(`(^|[^\\w.-])${v.replace(/\./g, "\\.")}($|[^\\w.-])`).test(line), `${file}: ${line}`).toBe(false);
    }
    const read = lines.flatMap((l) => [...l.matchAll(READ)].map((m) => m[1]));
    expect([...new Set(read)].sort(), `${file} reads no key this list leaves out`).toEqual([...keys].sort());
  }
});

// Each protocol default, by the documents that run the reader for it where the protocol picks a model. The test can
// prove only that the call is written there; whether it drives the decision is the review's to check.
const PROTOCOL_READERS: [string, string[]][] = [
  ["protocol.claude_leg.model", ["skills/blueprint/SKILL.md", "skills/harden/SKILL.md", "skills/explainer/SKILL.md"]],
  ["protocol.codex_leg.model", ["skills/blueprint/SKILL.md", "skills/harden/SKILL.md", "skills/start-orchy/SKILL.md", "skills/explainer/SKILL.md"]],
  ["protocol.gemini_leg.model", ["skills/blueprint/SKILL.md", "skills/harden/SKILL.md", "skills/start-orchy/SKILL.md"]],
  ["protocol.recon.model", ["skills/blueprint/SKILL.md", "skills/start-orchy/templates/common-brief.md"]],
  ["protocol.recon_check.model", ["skills/blueprint/SKILL.md"]],
  ["orchy.lead.model", ["skills/start-orchy/SKILL.md"]],
];

test("every default in the table has a reader, so the table holds nothing that nobody reads", () => {
  for (const [key, files] of PROTOCOL_READERS)
    for (const file of files)
      expect(new RegExp(`models\\.sh"? ${key.replace(/\./g, "\\.")}\\b`).test(readFileSync(join(ROOT, file), "utf8")), `${file} runs the reader for ${key}`).toBe(true);
  const read = new Set([...SITES.flatMap(([, keys]) => keys), ...PROTOCOL_READERS.map(([key]) => key)]);
  expect(leaves.map((l) => l.key).filter((k) => !read.has(k)), "defaults no site or document reads").toEqual([]);
});
