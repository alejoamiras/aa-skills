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

test("best_for holds the owner's notes: a family, a note and a date, a model and needs only where named, no effort", () => {
  const kinds = Object.entries(table.best_for as Record<string, unknown[]>);
  expect(kinds.length).toBeGreaterThan(0);
  for (const [kind, entries] of kinds) {
    expect(kind).toMatch(/^[a-z0-9][a-z0-9-]*$/);
    expect(entries.length, kind).toBeGreaterThan(0);
    for (const e of entries as Record<string, unknown>[]) {
      for (const k of Object.keys(e)) expect(["family", "model", "note", "as_of", "needs"], `${kind}: ${k}`).toContain(k);
      expect(FAMILIES, kind).toContain(e.family as string);
      expect(typeof e.note === "string" && e.note.length > 0, kind).toBe(true);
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
