import { expect, test } from "bun:test";
import { Glob } from "bun";
import { join } from "node:path";

const ROOT = join(import.meta.dir, "..");

// Claude Code and Codex read the same SKILL.md, and each tolerates some invalid front matter in its own way (an
// unquoted ": " in a description, for one); only strict YAML reads the same in every loader.
test("every skill's front matter is strict YAML with a string name and description", async () => {
  const files = [...new Glob("skills/*/SKILL.md").scanSync(ROOT)].sort();
  expect(files.length).toBeGreaterThan(0);
  const bad: string[] = [];
  for (const file of files) {
    const fm = /^---\n([\s\S]*?)\n---\n/.exec(await Bun.file(join(ROOT, file)).text())?.[1];
    if (fm === undefined) {
      bad.push(`${file}: no front matter between --- lines`);
      continue;
    }
    try {
      const meta = Bun.YAML.parse(fm) as Record<string, unknown> | null;
      if (typeof meta?.name !== "string" || typeof meta.description !== "string") bad.push(`${file}: name and description must be strings`);
    } catch (e) {
      bad.push(`${file}: ${(e as Error).message}`);
    }
  }
  expect(bad).toEqual([]);
});
