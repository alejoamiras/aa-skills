// A registry client in a process of its own, under whichever runtime starts it.
//   claim <runId> <base> <span> <count>   claims <count> ports and prints them as JSON
//   hold <ready-file>                     takes the locks, creates <ready-file>, and stays inside until killed
import { writeFileSync } from "node:fs";
import { claim, withLock } from "../../skills/my-stack/templates/run/registry.ts";

// Bun.spawn hands a child its parent's startup environment unless given one, so a missing override means the host's registry.
if (!process.env.RUN_REGISTRY_DIR) throw new Error("run-registry-child: RUN_REGISTRY_DIR is not set");
const [mode, ...a] = process.argv.slice(2);
if (mode === "claim") {
  const ports = [];
  for (let i = 0; i < Number(a[3]); i++)
    ports.push(await claim({ runId: a[0], service: `s${i}`, ownerPid: process.ppid, worktree: "/w", base: Number(a[1]), span: Number(a[2]) }));
  console.log(JSON.stringify(ports));
} else {
  await withLock(async () => {
    writeFileSync(a[0], "");
    await new Promise((r) => setTimeout(r, 60_000));
  });
}
