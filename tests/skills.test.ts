import { expect, test } from "bun:test";
import { Glob } from "bun";
import { join } from "node:path";

const ROOT = join(import.meta.dir, "..");

// Each harness recovers some invalid front matter its own way (an unquoted ": ", for one), and Codex skips a skill
// whose front matter has a duplicate key (which Bun.YAML takes silently), a blank description or a name over 64 chars.
test("every skill's front matter is strict YAML with a string name and description", async () => {
  const files = [...new Glob("skills/*/SKILL.md").scanSync(ROOT)].sort();
  expect(files.length).toBeGreaterThan(0);
  const bad: string[] = [];
  for (const file of files) {
    const fm = /^---[ \t]*\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|$)/.exec(await Bun.file(join(ROOT, file)).text())?.[1];
    if (fm === undefined) {
      bad.push(`${file}: no front matter between --- lines`);
      continue;
    }
    // Top-level block-style keys only, the form every SKILL.md here uses.
    const keys = fm.split(/\r?\n/).flatMap((l) => /^(["']?)([\w-]+)\1[ \t]*:(?:\s|$)/.exec(l)?.[2] ?? []);
    const dup = keys.filter((k, i) => keys.indexOf(k) !== i);
    if (dup.length) bad.push(`${file}: duplicate key ${dup.join(", ")}`);
    try {
      const meta = Bun.YAML.parse(fm) as Record<string, unknown> | null;
      const { name, description } = meta ?? {};
      if (typeof name !== "string" || !name.trim() || [...name].length > 64) bad.push(`${file}: name must be a string of 1 to 64 characters`);
      if (typeof description !== "string" || !description.trim()) bad.push(`${file}: description must be a non-blank string`);
    } catch (e) {
      bad.push(`${file}: ${(e as Error).message}`);
    }
  }
  expect(bad).toEqual([]);
});
