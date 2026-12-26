# aa-skills

Personal agent skills in the [Agent Skills](https://agentskills.io) format, versioned here and installed for **both** [Claude Code](https://claude.com/claude-code) and [Codex](https://github.com/openai/codex) so they survive dead laptops and install in one command on new machines.

The real files live **here**; `~/.claude/skills/<name>` and `~/.agents/skills/<name>` are symlinks to the same directories. Editing a skill in place is editing this repo — backup is just `git commit && git push`.

`blueprint` is written in terms of a **driver** (the harness running the session) and a **foreign reviewer** (the other model family's CLI): `/codex` when Claude Code drives, `/claude` when Codex drives. `harden` still assumes a Claude Code driver for its agents; only its stakeholder report is driver-aware (Claude Artifact on Claude Code, `report.html` elsewhere).

## Skills

| Skill | What it does |
|---|---|
| [`blueprint`](skills/blueprint/) | Plan-creation protocol with four ceremony tiers (light / mid / deep / mega-deep), cross-model audits from either harness (driver + foreign reviewer), ELI5 Artifact / HTML deliverables |
| [`harden`](skills/harden/) | Whole-codebase audit, all three focuses (security / bugs / quality) — map-reduce over parallel Claude + Codex agents, five effort levels; stakeholder report as a Claude Artifact or standalone HTML; optional owner-approved filing to issues and private draft security advisories |
| [`explainer`](skills/explainer/) | Optional narrated, motion-animated explainer inside a plan's ELI5: hand-written SVG scenes driven by an ElevenLabs narration track (or captions only), no renderer. Owner opt-in only; blueprint asks at Phase 0 |
| [`commercial`](skills/commercial/) | One flow for making a short AI video ad with the Higgsfield CLI: scored pitch → script and credit-cap gate → keyframes and animatic → Seedance shots → slop hunt → frame-accurate ffmpeg build → QC and the owner's phone watch. Every paid job goes through a capped ledger reconciled against the account, and the review board is a Claude Artifact or HTML |
| [`claude`](skills/claude/) | Second-opinion consults via the headless Claude Code CLI (default model: `claude.consult.model` in `lib/models.json`) — the foreign-reviewer leg for Codex-driven sessions; mirror of `codex` with the same script contract |
| [`codex`](skills/codex/) | Second-opinion consults via the Codex CLI (default model: `codex.consult.model` in `lib/models.json`) — the foreign-reviewer leg for Claude Code-driven sessions; plus raster image generation/editing through Codex's built-in `image_gen` (gpt-image-2, ChatGPT plan, no API key) |
| [`crew`](skills/crew/) | Live Claude Code workers on your other `claude-usage` accounts, one tmux session each, with two-way `SendMessage` between director and worker mid-task; spawn, peers, tail and owner-checked stop |
| [`kimi`](skills/kimi/) | Second-opinion consults via the Kimi Code CLI (Moonshot K3/K2.x) — codex-style harness with a worktree-change tripwire (kimi has no read-only sandbox) |
| [`gemini`](skills/gemini/) | Second-opinion consults from Google's Gemini (`gemini-4-carbon` by default), on the owner's Google AI subscription login by default (Linux; `agy` offered no file, command, web or MCP tool) or, when an owner-written file picks key mode, through the paid Gemini API on an owner-written key file — Gemini sees only the pasted prompt; in key mode Google keeps each conversation, and a call cut after its id was saved is collected later without a second charge. Plus, on Linux, a live Gemini worker on Google's Antigravity CLI in its own worktree: a director started without permission checks starts, messages, waits on and stops it; the owner attaches to watch or type, and alone writes the pin approving the `agy` binary, by hand or on a yes to the owner's `tui`, which offers a newer `agy` once a day and installs it beside the old one, checked against Google's SHA-512. And, on Linux, the review leg that `blueprint`, `harden` and `start-orchy` call for beside Codex: one headless `agy` call in the caller's own worktree that reads the repository in place and runs commands with the login (or the key) within reach and everything this user can do, with a `GEMINI:` record line per call and a `Gemini leg: off` line to turn it off per repository. The worker has no default token cap and the leg's limit is a trigger on observed tokens; on the subscription a quota gate (`gemini-usage gate`) stops a leg call when a window is spent or low, and in key mode the AI Studio project spend cap is the only bound on money |
| [`orchestrate`](skills/orchestrate/) | The owner's orchestrator, in one Claude Code session: splits the work into lanes, runs a headless lead for each on the owner's other `claude-usage` accounts (Linux), settles open choices with a three-model panel, merges, and reports every 30 minutes. `/orchestrate project` runs a big project as a graph of steps with proof for each, on a live page |
| [`start-orchy`](skills/start-orchy/) | **Linux only.** Runs a repository's whole backlog as an unattended program from its root folder: issues triaged into lanes, one headless lead per lane arc on the owner's other `claude-usage` accounts (one worktree each), merges on a mechanical policy, every product decision on a signed decision page with pictures, a 35-minute tick until done. Claude Code driver only |
| [`handoff`](skills/handoff/) | Continues the current Claude Code conversation on another `claude-usage` account with its full context: prints the one line to run after `/exit` |
| [`pause-orchy`](skills/pause-orchy/) | **Linux only.** Hands a start-orchy program's orchestrator seat over before moving it to another `claude-usage` account: stops the loop and the Monitor, writes the handover line and unlocks, while leads and watchers keep running for the next session to adopt |
| [`my-stack`](skills/my-stack/) | Project scaffolding: Bun, Biome, CI/CD conventions, supply-chain hardening, branch and release shapes |
| [`run-isolation`](skills/run-isolation/) | Make a repo's local services/tests parallel-safe across many agents — shared `~/.agents` port registry, process-group teardown |
| [`wallet-sdk`](skills/wallet-sdk/) | `@aztec-labs/wallet-sdk` integration patterns for dApp frontends + wallet extensions |
| [`aztec-ci-logs`](skills/aztec-ci-logs/) | Reads logs from the Aztec CI dashboard (`ci.aztec-labs.com`) by id: the direct port on a machine the CI network trusts, the `aztec-ci` MCP server anywhere else. Only for Aztec's own CI |

Each skill directory has a `README.md` explaining the concepts (blueprint and harden include pipeline diagrams) and a `SKILL.md` with the exact protocol the agent follows. The README is the explainer; SKILL.md is the source of truth.

## Helper CLIs

| Tool | What it does |
|---|---|
| [`bin/agent-worktree`](bin/agent-worktree) | Task-named git worktrees off one canonical clone + the `~/.agents/workspaces.md` manifest (who is working on what, where). `new` / `list` / `resume` / `status` / `done` / `register`. `done --merged` is the post-merge teardown: it proves each branch the worktree wrote to merged, either on the freshly fetched trunk or inside the head of a merged PR from origin's own GitHub repository, then removes the worktree, those branches and the row. A branch proven on the trunk loses its remote too while origin's tip is on the trunk; one proven by its own merged PR, while origin's tip is that PR's head. Either also needs origin to name one GitHub repository with standard fetch refspecs, and a local tracking ref the proof covers. Plain `done` removes a clean worktree and keeps every branch. `done --drop` discards one: it previews everything that goes (uncommitted work, ignored paths, the branches the worktree wrote, commits on no branch, remote branches with no open PR) and prints a `--confirm` command that removes exactly that, or nothing if anything changed since. A worktree path with no row (a Claude Code agent worktree) works in every mode but `--forget`; `list --all` shows those, and `done --merged --unregistered` reaps the ones idle for an hour and proven merged, keeping any a live Claude Code session holds. Blueprint and harden home themselves through it. |
| [`bin/claude-usage`](bin/claude-usage) | 5h (`none` on a plan without that window) / weekly / premium-model headroom across every Claude subscription you own, without logging in and out — each roster account keeps its own `CLAUDE_CONFIG_DIR` under `~/.claude-accounts/`. `~/.claude` is a *slot*: whichever roster account is logged into it is matched by email (or, for a token on a personal plan, by organization id) and marked **active**, so switching logins never mislabels a row. `add` / `list` / `best` / `show` / `rename` / `remove` / `statusline`. A reset reads as the time left (`1d6h`, `2h13m`, `49m`); `--exact` prints the date and time instead, which stays true in a log. `run <name|best>` (any unique part of a name) starts `claude` on that account alone, with the machine's `~/.claude` stack linked into its home and first-run onboarding marked done; its shorthand [`bin/clu`](bin/clu) also passes `--dangerously-skip-permissions` unless the args set a permission mode. Accounts keep their own sessions, so `--resume <id>` or `--continue` first copies the session in from whichever account holds its newest copy; `handoff` prints the line that continues the current conversation on another account. On the default roster, with a private `XDG_RUNTIME_DIR`, `run` points `CLAUDE_CODE_TMPDIR` at `~/.cache/claude-tmp`, so a session's scratch and background-task output survive a restart (a launch without `XDG_RUNTIME_DIR` keeps the temp dir), and warns when `~/.cache` has under 10 GiB free; `prune` lists consult dirs idle for 30 days and Claude session dirs idle for 14 that no live session registers, and `prune --delete` removes them. After a reboot, `last [dir]` lists each account's newest session started in a folder (your own by default, `--all` adds crew workers and headless runs, `--json` for scripts), and `resume-last [dir]` (or `clu resume-last`) reopens the newest of yours on the account that ran it: it never copies a session, refuses one that is still running, and on a spent account stops with the reset time and the `clu =<key> --resume <id>` line that opens it elsewhere. `prepare <name> <dir>` trusts a folder for that account, but only where the caller's own Claude Code already trusts it or a parent. It writes `.claude.json` under a fail-closed per-account lock, and never while the account has a live session or launch reservation (`hold` / `release`); the [`crew`](skills/crew/) skill builds on it. `add` is token-first: paste a `claude setup-token` token (hidden, or piped; never an argument) for a VPS, or `--login` for the browser flow; tokens show their expiry and warn in their last 30 days, and their headroom comes from the rate-limit headers of one 1-token Fable request, sent only by explicit commands and at most once per TTL (setup-tokens cannot read `/usage`). Ranking is model-aware (`CLAUDE_USAGE_MODEL`, default fable): the tightest bucket the model draws on decides. `CLAUDE_ACCOUNT=<name|best|other>` routes a `/claude` consult the same way; `other` is the best account except the caller's own (`current` names the caller's), so a Claude Code session can offload read-only or web-research worker tasks onto spare quota. `mcp` keeps one MCP server set across every account ([below](#shared-mcp-servers-claude-usage-mcp)). |
| [`bin/codex-usage`](bin/codex-usage) | Weekly / 5h headroom and credit balance across every Codex (ChatGPT) subscription you own — each roster account is its own `CODEX_HOME` under `~/.codex-accounts/` (refresh tokens are single-use, so logins are never copied). Usage comes from `codex app-server`'s rate-limit RPC: no model turn, no credits. `~/.codex` is the *slot*, matched to the roster by email and marked **active**. `add` / `list` / `best` / `home` / `show` / `rename` / `remove` / `statusline`, with resets as the time left or, on `--exact`, a date and time; `CODEX_ACCOUNT=<name|best>` runs a `/codex` consult on that account — or, for `best`, on whichever has headroom, the slot included. `last` and `resume-last` work as in `claude-usage` over Codex's rollouts, same-account only: Codex's own resume account check is switched on, and a session still running is not detected. |
| [`bin/gemini-usage`](bin/gemini-usage) | Weekly / 5h Gemini headroom on the one Google AI subscription the [`gemini`](skills/gemini/) skill runs on (`~/.gemini-accounts/sub`), Gemini models only, read through the skill's pinned `agy` (`/usage`: no model turn). The table, `--exact`, `--json`, `--json --cached` and `statusline` (cached; a stale reading is refreshed in the background, never inline) look like the two tools above; `refresh` probes now. `best` answers as theirs does: `sub`, with the gate's verdict as the why, or exit 1 with no usable reading. `gate` is the review leg's admission check: `ok:` exit 0, `stop:` exit 1 when a window is spent or under its 10% floor, `stop:` exit 3 with no usable reading. `login` is the owner's sign-in, in their own terminal only. Probing needs Linux and `bun`. |
| [`bin/agents-usage`](bin/agents-usage) | The three tables above in one go, each under its name (`--exact` passes through), run one after another from the same checkout; one that fails shows its error and the rest still run. |
| [`bin/env-exec`](bin/env-exec) | Host half of **keyed runs** (my-stack → Keyed runs): an agent files `request` for a command that needs 1Password secrets and `wait`s on it; the owner approves on the Mac. No secret touches disk or an argv. |
| [`bin/op-remote`](bin/op-remote) | Mac half of keyed runs: shows exactly what a request will run (commit, argv, secret refs), and only on `y` streams the `op read` values over ssh into that one process. `create` builds the request template's 1Password item from its `# op:` directives. |

`install.sh` symlinks `bin/*` into `~/.local/bin`. `claude-usage`, `codex-usage` and `gemini-usage` share `lib/usage.sh`, which each finds beside its real path through that link; the `last` and `resume-last` of `claude-usage` and `codex-usage` load `lib/sessions.sh` from the same place, `claude-usage mcp` loads `lib/mcp.sh`, and `agent-worktree` loads `lib/worktree.sh` and `lib/worktree-drop.sh`.

The `codex`, `claude` and `kimi` consult scripts share `lib/consult.sh` (the memo line, the consult dirs under `~/.cache/consult`, which survive a restart, session and follow-up checks, the trailer), and gemini's run script takes its consult dirs from it. Each reaches it through its skill dir's physical path, so those skills run from a clone of this repository, not from a skill dir copied out alone; they refuse a `lib/consult.sh` that is missing, a symlink or another user's.

## Default models: `lib/models.json`

One table says which model and effort each script uses when the caller names none, and which model each protocol role defaults to.

- `lib/models.sh <group>.<role>.<model|effort>` prints one default (`lib/models.sh codex.consult.model`). A script reads it only when it needs it: an explicit argument wins, then the script's environment override (`CODEX_MODEL`, `CODEX_IMAGE_MODEL`, `CLAUDE_MODEL`), then the table. A resume keeps its session's recorded model: `resume-codex.sh` takes the argument, then the record, then `CODEX_MODEL`, then the table; `resume-claude.sh` takes the argument, then `CLAUDE_MODEL`, then the record (an empty one stays empty), then the table. An empty argument or variable falls through.
- Reading a default needs `jq`. A table that is missing, a link, another user's, not one valid version-1 JSON document, or without the key stops the call with one `ERROR:` line before any CLI starts. A call that names its model and effort never reads it.
- Blueprint, harden, orchestrate, start-orchy and the explainer read `protocol.*` where they pick a model: the recommended option, and the choice when nobody can be asked. Their efforts are rules in the skill text, not table entries.
- Not in the table: the Gemini consult model (the engines' `gemini-4-carbon`), `claude-usage`'s probe and ranking models, the explainer's narration model, the Codex CLI floors (`lib/consult.sh`) and each script's list of valid values.
- `tests/models.test.ts` parses the table with strict `JSON.parse`, checks each family's effort words, and checks that every default has a reader.

## Install

```sh
git clone --recurse-submodules git@github.com:alejoamiras/aa-skills.git ~/Projects/aa-skills
cd ~/Projects/aa-skills && ./install.sh
```

`install.sh` symlinks each `skills/<name>` into `~/.claude/skills/<name>` (Claude Code) **and** `~/.agents/skills/<name>` (Codex — retiring any older link under `~/.codex/skills` that points here), backs up anything it replaces to `~/.claude/backups/`, and wires the repo's pre-commit hook. A skill with a `platforms` file (`uname -s` names, one per line, such as `Linux`) is installed only on those, and elsewhere its links from this repo are removed. Rerunning is safe.

> **Note:** `claude/` is a **private submodule** (the owner's harness-neutral `AGENTS.md`, the thin `CLAUDE.md` that imports it, personal `statusline.sh`, managed `settings.json` keys). Cloning it will fail for everyone else — that's expected, and `install.sh` skips it gracefully. Everything under `skills/` works without that submodule.

> **Note:** `memo/` is a second **private submodule**, [remote-opt-memo](https://github.com/alejoamiras/remote-opt-memo): the `memo` CLI that gives every session on every machine one shared long-term memory. `install.sh` initializes it when missing (a pull never initializes a newly added submodule) and runs `memo/install.sh` last (it needs bun 1.4+, found on PATH or in `~/.bun/bin`, and OpenSSH 8.1+); when that fails, everything else is still installed, the failure is the last line and the exit is non-zero. Managed settings merge arrays (`permissions.allow`, hook lists) as unions, so the machine's own rules survive. Reviewer and worker spawn scripts start every prompt with `You are a subagent. Don't run memo.`, and a managed PreToolUse hook refuses `memo` inside Claude Code subagents.

### Shared MCP servers: `claude-usage mcp`

MCP servers that every Claude Code account should have live in one place: `claude/shared-mcp/`, a skills-folder plugin (`.claude-plugin/plugin.json` naming it `shared-mcp`, and `.mcp.json` in the user-scope `mcpServers` shape). `install.sh` links it into `~/.claude/skills/shared-mcp`, and `claude-usage run` links the slot's skills into each account, so every session on every account loads it in place as `shared-mcp@skills-dir`: add or remove a server there once and the next session everywhere follows. It also hooks the private submodule's commits to this repository's gitleaks pre-commit hook. A server only some accounts use stays in those accounts' own user scope; never duplicate a shared one there.

- `claude-usage mcp check` compares every account's user-scope servers with the plugin and prints names only, never a URL, header, command or token. It flags `redundant` (an identical user copy, which hides the plugin's), `conflict` (same name, other definition), `shadows` (another name for the same endpoint), `not linked`, `own settings.json`, `plugin disabled` and `secret` (a literal value in `env` or `headers`, a URL with userinfo or a query, or one that is not `https`/`wss` off loopback). `only`, `differs` and `opt-outs` (a project that disabled a shared server under its old name) are informational. Exit 0 in sync, 1 differences, 2 unreadable input. `check <dir>` lints a candidate folder before it is committed. `check`, `check <dir>` and `prune` all refuse (exit 2) a shared set with two servers on one endpoint, which Claude Code loads as one. A remote server's endpoint is its URL, whatever its headers or helper; a stdio server's is its command, args and env.
- `claude-usage mcp prune` lists the redundant copies; `prune --delete <account>` (its exact key or label) deletes them from that one account. It refuses while the account has a live session or launch reservation, or a usage refresh runs, and requires `claude plugin validate` to accept the plugin. Close the account's sessions first: a Claude Code launch it cannot see can still rewrite the file in the same instant.

Known limits:
- A running session keeps its server set until it restarts or runs `/reload-plugins`.
- An OAuth server needs one sign-in per account; credentials stay per account.
- Moved servers change tool names to `mcp__plugin_shared-mcp_<server>__<tool>`; a permission rule or hook matcher on the old name stops matching.
- A roster account is linked at its next `claude-usage run`, not when it already holds its own `skills/shared-mcp` or its `skills` folder is a symlink; `check` names it.
- A managed policy, a project or local `enabledPlugins` that disables `shared-mcp@skills-dir`, or an installed marketplace plugin of the same name stops it loading; `check` sees none of them.

### Instructions file: one `AGENTS.md`, two readers

Codex reads `~/.codex/AGENTS.md`; Claude Code reads only `~/.claude/CLAUDE.md` but supports `@path` imports. So the generic instructions live once in `AGENTS.md`, `CLAUDE.md` is `@AGENTS.md` plus a short Claude Code-only tail, and `install.sh` links `AGENTS.md` into both `~/.claude/` (so the relative import resolves next to the link) and `~/.codex/`. Codex caps combined instructions at 32 KiB by default (`project_doc_max_bytes` in `~/.codex/config.toml`) — raise it if a large global file leaves no room for project-level `AGENTS.md`.

## Adding a skill

Create `skills/<name>/SKILL.md` in this repo, rerun `./install.sh`, commit + push. Both harnesses read the same `name` + `description` frontmatter and tolerate the other's optional fields (Claude Code's `allowed-tools` / `effort` / `context`, Codex's optional `agents/openai.yaml`).

## Checks

Every PR runs one workflow per area. Each skips its jobs when the PR touches none of its paths (a manual run from the Actions tab runs everything) and ends in a `<workflow>-status` job, the check to require.

| Workflow | Runs | Triggered by |
|---|---|---|
| `shell` | shellcheck at warning severity over every shell file, the size budgets, and a check that every smoke and bun test runs in some workflow | any change (a shell file is known by its shebang, whatever its name) |
| `actionlint` | actionlint | `.github/` |
| `gitleaks` | secret scan of the commits the PR or push adds | every PR, and pushes to `main` |
| `agent-worktree`, `claude-usage`, `consult`, `crew`, `gemini`, `install`, `keyed`, `orchestrate`, `start-orchy` | that area's smokes, plus the bun tests of `gemini`, `orchestrate` and `start-orchy`; `agent-worktree`, `claude-usage`, `consult`, `crew` and `install` also on macOS through `checks/stock-macos.sh`: bash 3.2 and the BSD userland, none of Homebrew's GNU tools | that area's files |

**Budgets.** A shell file may not grow past 800 lines, a function past 80, and a function name may live in only one file: code two scripts share belongs in a library both source. `checks/budget.json` records today's offenders at their current size, and they can only shrink. A record looser than the code also fails, so a change that shrinks an offender lowers its record in the same PR: `bun checks/budget.ts --write` lowers or drops entries and never raises or adds one. On a PR, CI also compares the record with the base branch's and fails any entry added or raised.

Locally, from the repo root (needs shellcheck, actionlint, bun 1.4+, jq and python3; `crew` and `gemini` need tmux, `keyed` needs strace, and the bash 3.2 passes of `keyed` and `claude-usage` need docker with the `bash:3.2` image):

```sh
checks/shellcheck.sh
bun checks/budget.ts --base origin/main
bun test tests/
checks/wired.sh
actionlint
bash tests/smoke-<area>.sh    # one at a time
checks/stock-macos.sh jq tmux -- bash tests/smoke-crew.sh   # on a Mac: as a fresh Mac would run it
```

CI never runs `tests/smoke-memo-guard.sh` (it tests the private `claude/` submodule) or `tests/live-*.sh` (they use real accounts and repositories).

## Secret hygiene

- `hooks/pre-commit` runs `gitleaks` on staged changes (wired by `install.sh`).
- CI runs gitleaks over the commits each PR and each push to `main` adds.
- GitHub secret scanning + push protection enabled on the remote.
- No transcripts, history, `settings.local.json`, or credentials are ever tracked here.

## License

[MIT](LICENSE). The `claude/` and `memo/` submodules are separate repositories and are not covered by it.
