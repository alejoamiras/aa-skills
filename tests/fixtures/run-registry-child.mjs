// A registry client in a process of its own, under whichever runtime starts it.
//   <dir> claim <runId> <base> <span> <count>   claims <count> ports and prints them as JSON
//   <dir> hold <ready-file>                     takes the locks, creates <ready-file>, and stays inside until killed
//   <dir> idle <ready-file>                     the same, but with nothing pending: only the client could keep it alive
// The registry directory is an argument, never inherited: Bun.spawn hands a child its parent's startup environment,
// so one set at run time would be missing and the child would reach the host's own registry.
import { writeFileSync } from "node:fs";

const [dir, mode, ...a] = process.argv.slice(2);
if (!dir) throw new Error("run-registry-child: no registry directory given");
process.env.RUN_REGISTRY_DIR = dir;
const { claim, withLock } = await import("../../skills/my-stack/templates/run/registry.ts");

if (mode === "claim") {
  const ports = [];
  for (let i = 0; i < Number(a[3]); i++)
    ports.push(await claim({ runId: a[0], service: `s${i}`, ownerPid: process.ppid, worktree: "/w", base: Number(a[1]), span: Number(a[2]) }));
  console.log(JSON.stringify(ports));
} else if (mode === "idle") {
  // Not awaited: Bun keeps a process alive for a pending top-level await, whatever else is pending.
  withLock(() => (writeFileSync(a[0], ""), new Promise(() => {})));
} else {
  await withLock(async () => {
    writeFileSync(a[0], "");
    await new Promise((r) => setTimeout(r, 60_000));
  });
}
