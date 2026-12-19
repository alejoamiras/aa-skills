# Run isolation (parallel-safe local services & tests)

Any local service an agent starts — anvil, the Aztec sandbox (native as of v5, not a container), PXE, playground, dev servers — MUST run safely when MANY agents share one machine (often separate worktrees). Principle: **isolate by ownership, not technology** — a run owns its ports, process group, and data dir, and tears down exactly what it owns. The `/run-isolation` skill retrofits any repo to this; the canonical implementation is below.

Two non-negotiable bans: **no hardcoded ports** on the run path, and **no by-name kills** (`pkill -f anvil`, `killall node`) — those murder other agents' processes and are the real reason a healthy run "looks broken".

**`scripts/run/registry.ts`**: copy [`templates/run/registry.ts`](../templates/run/registry.ts) unchanged. It is one client of the host's port registry, `~/.agents/ports.md`, which other repositories' clients write too, so the row format and the locks are a contract: a client that changes either on its own drops the others' rows or writes beside them.

- **Rows**: `| port | service | owner (run) | worktree | pid-hint | claimed |`. A line whose first cell is a number reserves that port, whoever wrote it; so does a row in the column order the first version of this template wrote, with the port third and a pid after it. A client leaves every line it does not own unchanged. Its own are the complete rows in this column order that name its run as owner and carry a pid: `release(runId)` drops them all, and a claim that succeeds drops the ones whose pid names no process, which a crashed earlier run left, and may take their ports.
- **Writes** rename a complete copy over the file, since readers take no lock.
- **Locks**, always in this order: an exclusive SQLite transaction on `ports.md.lock.db` (`bun:sqlite`, or `node:sqlite` under Node), which the kernel frees when its holder dies; then the `O_EXCL` file `ports.md.lock`; then the directory `ports.lock`. Clients of this protocol exclude each other by the first alone. The other two keep out older clients, which take one of them alone. Either can still be split by such a client breaking it at the same instant as another, which only moving every client to the first lock ends; then both can go.
- **A claim** takes the first port of its range that no line reserves and nothing listens on (TCP, either loopback address).
- **One run per worktree at a time**: `agent.sh` derives the run id from the worktree, so a second run started there would lose its rows to the first one's teardown.

`RUN_REGISTRY_DIR` points the client at another directory. Every test of a client sets it, in the test's own process and explicitly in each child it starts (Bun hands a child its parent's startup environment, not one set at run time): a test that reaches `~/.agents` holds every other agent's lock.

**`scripts/run/resolve-ports.ts`** — claim one port per service from the registry (RUN_ID + OWNER_PID come from `agent.sh`); still writes a run-local `ports.json` for the run's own processes to read:

```ts
import { mkdirSync, writeFileSync } from 'node:fs';
import { claim } from './registry';

const RUN_ID = process.env.RUN_ID!;             // stable per worktree (set by agent.sh)
const OWNER_PID = Number(process.env.OWNER_PID); // the long-lived agent.sh shell ($$)
const services = ['anvil', 'aztec', 'aztecAdmin', 'aztecP2p', 'playground'];

// Per-worktree base range so independent worktrees barely contend; the registry resolves the rest.
const seed = Number(BigInt('0x' + Buffer.from(RUN_ID).toString('hex').slice(0, 6)) % 380n);
const ports: Record<string, number> = {};
for (let i = 0; i < services.length; i++) {
  ports[services[i]] = await claim({
    runId: RUN_ID, service: services[i], ownerPid: OWNER_PID, worktree: process.cwd(),
    base: 20000 + seed * 100 + i * 20, span: 20,
  });
}
mkdirSync('.run-state', { recursive: true });
writeFileSync('.run-state/ports.json', JSON.stringify(ports, null, 2));
console.log(JSON.stringify(ports));
```

**`scripts/run/agent.sh`** — per-worktree runner:

```bash
#!/usr/bin/env bash
set -euo pipefail

# Stable per-worktree run id + the long-lived owner pid (this shell) for the registry
export RUN_ID="${RUN_ID:-$(printf '%s' "$PWD" | shasum | cut -c1-8)}"
export OWNER_PID=$$

# Allocate ports from the shared ~/.agents registry
PORTS=$(bun scripts/run/resolve-ports.ts)
ANVIL_PORT=$(echo "$PORTS" | jq -r .anvil)
AZTEC_PORT=$(echo "$PORTS" | jq -r .aztec)
# ... extract the rest

# Build with the per-run URL baked in
VITE_LOCAL_NETWORK_RPC_URL="http://localhost:$AZTEC_PORT" bun run build

# Sanity check: bundle must contain the URL
grep -q "http://localhost:$AZTEC_PORT" dist/*.js || {
  echo "FATAL: built bundle does not contain http://localhost:$AZTEC_PORT" >&2
  exit 1
}

# Run tests with ports in env
ANVIL_PORT="$ANVIL_PORT" AZTEC_PORT="$AZTEC_PORT" \
  bun vitest run --config vitest.e2e.network.config.ts "$@"
```

**`tests/e2e/global-setup.ts`** — owns lifecycle, tracks PIDs:

```ts
import { spawn } from 'node:child_process';
import { writeFileSync, readFileSync, existsSync, rmSync, mkdirSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { release } from '../../scripts/run/registry';

const PORTS = JSON.parse(readFileSync('.run-state/ports.json', 'utf-8'));
const RUN_ID = process.env.RUN_ID!;
const owned: Record<string, number> = {}; // service -> pgid (=== child.pid when detached)

function spawnService(name: string, cmd: string, args: string[]): void {
  const dataDir = join(tmpdir(), `myproject-${RUN_ID}-${name}`);   // per-run, isolated
  const child = spawn(cmd, args, {
    detached: true,                                                // new process group: pgid === child.pid
    stdio: 'inherit',
    env: { ...process.env, DATA_DIR: dataDir, HOME: dataDir },     // isolate global state (~/.aztec, ~/.foundry)
  });
  owned[name] = child.pid!;
}

function killGroup(pgid: number): void {
  try { process.kill(-pgid, 'SIGTERM'); } catch { /* already gone */ }   // negative pid = whole process group
}

export async function setup(): Promise<void> {
  if (existsSync('.run-state/owned.json')) {                       // reap only THIS worktree's prior run
    const prior = JSON.parse(readFileSync('.run-state/owned.json', 'utf-8'));
    for (const pgid of Object.values(prior) as number[]) killGroup(pgid);
  }
  spawnService('anvil', 'anvil', ['--port', String(PORTS.anvil)]);
  // ... aztec sandbox, playground, etc. — each on its PORTS.* port, each detached
  mkdirSync('.run-state', { recursive: true });
  writeFileSync('.run-state/owned.json', JSON.stringify(owned));
}

export async function teardown(): Promise<void> {
  for (const pgid of Object.values(owned)) killGroup(pgid);        // kill ONLY groups we own — never `pkill -f`
  await release(RUN_ID);                                           // drop our rows from the ~/.agents registry
  rmSync('.run-state', { recursive: true, force: true });
}
```

**Required principles (recap):**
- **Ports**: claimed from the shared `~/.agents` registry (locked, cross-agent visible) — never hardcoded.
- **Ownership**: each service in its own process group; teardown is `kill(-pgid)` for groups you own. `pkill -f "<marker>"` is orphan-recovery fallback ONLY, never normal teardown.
- **Data dirs**: per-run, with `HOME`/`--datadir` overridden so global state (`~/.aztec`, `~/.foundry`) can't collide.
- **Containerized deps** (if any — the Aztec sandbox is native as of v5, so it's just a host process): one compose project per run (`docker compose -p $RUN_ID … down -v --remove-orphans`).
- **Browser E2E**: set COOP/COEP headers and assert `await page.evaluate(() => crossOriginIsolated)` — don't rely on localhost auto-enabling SharedArrayBuffer.
- A run that can't reach a service is NOT proof it's broken — check whether THIS run owns it (registry + pgid) before restarting anything.

Useful pattern for single-worktree fast iteration: fingerprint the sandbox by its deployed L1 contract addresses and compare against the last known set on startup — a mismatch means the sandbox was restarted and cached state is stale, so the run should reset rather than trust it.
