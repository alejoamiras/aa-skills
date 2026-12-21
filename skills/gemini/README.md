# gemini

Second-opinion consults from Google's Gemini (`gemini-4-carbon` by default), usable standalone ("ask gemini", "have gemini review X"), on the owner's Google AI subscription login by default or, in key mode, through the paid Gemini API. Unlike `codex`, `claude` and `kimi`, a consult cannot read the repo or run commands: it reads only the prompt, so the caller pastes the material under review. On the subscription it is an `agy` agent in an empty dir, offered no file, command, web or MCP tool (`agy`'s own `manage_task` stays callable), and a turn that shows any other step is ended once that step is reported and its answer withheld; in key mode it is not an agent at all. The [live worker](#live-worker-linux) is an agent, on Google's Antigravity CLI. So is the [review leg](#review-leg-linux), which is not the worker: one headless call per turn that reads the caller's repository in place and runs commands, the Gemini leg that `blueprint`, `harden` and `start-orchy` call for beside Codex.

Three scripts, the same shape as the other consult skills:

- `scripts/run-gemini.sh <prompt-file> [cwd] [effort] [model]` starts a conversation. The effort is `low`, `medium` or `high` on any model (the default is `gemini.consult.effort` in `lib/models.json`), or `xhigh` on `gemini-4-neon` and `gemini-4-hydrogen` alone. Hydrogen is reachable in key mode only, so on the subscription and on the review leg `xhigh` means Neon.
- `scripts/resume-gemini.sh <gemini-dir> <prompt-file>` sends a follow-up.
- `scripts/fetch-gemini.sh <gemini-dir>` collects or reports the newest turn without submitting anything.

Stdout ends with a `GEMINI_DIR` / `RESPONSE_FILE` / `LOG_FILE` / `ENGINE` trailer, and SKILL.md's "Exit codes" section says what every exit prints. In key mode each turn is a stored background interaction (`POST /v1beta/interactions`), so Google holds the conversation, a call cut after its turn's id was saved can be collected later with no second charge, and exit 3 means "pending, run fetch". On the subscription (Linux only) each turn is one call of the pinned `agy` as an agent offered no file, command, web or MCP tool, in the consult dir's `agy/`: `ENGINE=agy`, Carbon or Neon only, no exit 3, and the conversation keeps every sent turn, an ended one included.

## Auth

`~/.agents/gemini-auth`, which only the owner writes, picks one auth for every path: no file, or `subscription`, runs on the subscription login; `key` runs on the API key. It must be a regular file of your user that group and others cannot write, so write it as `echo key > ~/.agents/gemini-auth && chmod 600 ~/.agents/gemini-auth`: under umask 002 the `echo` alone makes it group-writable, and the engine refuses it. No failure on the subscription falls back to the key. `scripts/run-agy.sh --check <repo>` prints `auth: subscription` or `auth: key` on stderr.

## Key file (key mode)

The key lives in `~/.config/gemini/.env`, mode 600, outside every repo: one line, `GEMINI_API_KEY=<value>`, the value only letters, digits and `. _ -` (JSON, percent and form encoding leave such a key as it is, so an echo stays a literal match for the log redactor). It is one of the named key-file exceptions in AGENTS.md. Only `engines/api.ts` and, for a key-mode worker or review leg, `engines/agy.ts` read it, and only while `~/.agents/gemini-auth` says `key`; `engines/agy-run.ts`, which runs the leg's call, never does. A consult's reader is started by `engines/api`, a launcher that runs Bun from an empty dir with only `PATH` and `XDG_CONFIG_HOME`, so no inherited `BUN_OPTIONS`, debug variable, `.env` or `bunfig.toml` reaches the process that holds the key. A consult's key leaves only in the `x-goog-api-key` header, to a fixed Google origin, with redirects refused; a worker's path is under [Where the key and the login go](#where-the-key-and-the-login-go). Agents never read the file; their preflight is `ls -l`.

## Owner setup

### On the subscription (the default)

Every path on the subscription runs on Linux only.

1. **A separate Google account** with the Google AI subscription, holding nothing else of value and with no Cloud billing account. Every command a worker or the review leg runs can read the login, so a separate account limits what a leaked login reaches. One account, no rotation. Google's Antigravity terms, as read on 2026-12-02, permit running the unmodified `agy` through its supported interfaces (headless mode, and being called as a tool from another harness) and forbid using its login directly in other software; a breach can suspend Antigravity access. This skill only starts `agy`, and reads the login in memory to redact it. The login's OAuth scopes are unknown: that account's third-party access page shows them and revokes the login.
2. **`agy` and its pin**: the [live worker's](#live-worker-linux) setup steps 1, 2 and 5 below (self-update off, the first `agy` installed by hand, the pin). Later releases come through `tui`'s offer (step 6).
3. **Sign in, in your own terminal, never under an agent: `gemini-usage login`.** It runs `worker-gemini.sh signin`: the pinned `agy` in the subscription home `~/.gemini-accounts/sub`, made mode 700 if absent. Sign in with the separate account. On "Terms of Service & Data Use", untick the data-collection box before Done; in `/config`, set Enable Telemetry off; then quit. `gemini-usage login` then takes a fresh quota reading and says whether it worked. `agy` keeps the login as `antigravity-oauth-token` in the subscription home's `.gemini/antigravity-cli`, or, where a sign-in on 1.6.1 left an empty `.gemini/antigravity-unified-session` (seen 2026-12-21), as `antigravity-oauth-token-unified`. The engine takes every `*oauth-token*` file there as a login, and gives each turn's private home the same names and marker. The snapshot and its refresh lock live in `~/.cache/gemini-usage`, found from `HOME` alone (`XDG_CACHE_HOME` is not read), so your shell, the status line and the leg's gate share one reading. `gemini-usage` creates that dir mode 700; one that already exists keeps its mode. Before any read it refuses the dir when it is a link, not yours, or writable by group or others, and the gate then stops every leg call (`off-setup`); it ignores a snapshot that is not a regular file of yours closed to group and others, and the next probe replaces it. The dir holds only the cache, so a refused one can be removed: the next command makes it again. The login is a file under that home, mode 600: a credential agents never read, copy or print. No local file was found to record the data-use or telemetry choice, so whether the leg's and the consult's private homes inherit it is unverified.
4. **No `~/.agents/gemini-auth`**, or one holding `subscription`. `gemini-usage` should then show both quota windows.
5. **Never copy a run dir or consult dir with `cp -L`, `tar -h` or `rsync -L`.** During a turn, and after an engine killed mid-turn, its private home holds a link to the login, and those follow it.

The leg, a three-turn consult, the quota probe and `gemini-usage` have run on a real login (2026-11-30); `gemini-usage login` has run only against a stub.

### Key mode

On a machine that should consult Gemini on the paid API:

```sh
(umask 077; set -C; mkdir -p ~/.config/gemini && read -rs k && printf 'GEMINI_API_KEY=%s\n' "$k" > ~/.config/gemini/.env)
echo api > ~/.agents/gemini-engine
echo key > ~/.agents/gemini-auth && chmod 600 ~/.agents/gemini-auth
```

`read -rs` keeps the key out of the shell history and the screen; `set -C` refuses to overwrite an existing file. In AI Studio: restrict the key to "Gemini API only", set a monthly spend cap with an alert (the cap can lag about ten minutes), and pick the retention period. Seven days is enough for follow-ups that come within hours.

Either way, a real `bun` binary must be on `PATH`. The launchers start Bun with no `HOME`, so a version-manager shim that needs `HOME` exits 127.

## Retention

In key mode, prompts and answers stay stored at Google for the retention period: 55 days by default on a paid project, or 7, 14 or 28 days if the owner chose that. A failed turn is left out of later follow-ups but stays stored, no command deletes it, and AI Studio's logs keep their own copy. On the subscription, what Google keeps follows its terms for that plan and the account's data-use choice, not these settings.

Invocation, cost and the hard rules live in [`SKILL.md`](SKILL.md).

## Prices (key mode)

The one dated copy of Gemini's prices in these skills; on the subscription a call spends quota, never money. Google's models and pricing pages, as read on 2026-11-23. Price is paid Standard per million tokens, input / output.

| ID | Price |
|---|---|
| `gemini-4-carbon` | \$4 / \$20 from 2026-12-01 |
| `gemini-4-argon` | same as Carbon |
| `gemini-4-neon` | \$3 / \$15 |
| `gemini-4-hydrogen` | \$1.50 / \$7.50 |
| `gemini-3.8-flash` | \$0.75 / \$3.75 through 2026-12-31, \$1.50 / \$7.50 from 2027-01-01 |

- An abandoned run costs at most 65,536 output tokens plus its input: on Carbon about \$1.31 from 2026-12-01.
- A repository-reading call on Neon costs about \$3-4: an estimate that assumes cached reads bill at 10% of input, and about three times that if they bill as input.
- A `harden` run on `auth: key` at `max` and `ultra`, for ten clusters: about \$35-120 at `max` and \$70-200 at `ultra`, growing with the cluster count.

## Live worker (Linux)

`scripts/worker-gemini.sh` runs Gemini as an agent: Google's Antigravity CLI (`agy`) in an `agent-worktree` worktree, running every command it decides on. A director started without permission checks (Claude Code with `--dangerously-skip-permissions`, Codex with `--dangerously-bypass-approvals-and-sandbox`, or another Gemini worker whose grant names `gemini`) starts it, messages it, waits on its turns and stops it. You can attach to its tmux session (`tmux -L gemini-worker`) to watch, type a message, or press Ctrl-C to stop it. [`WORKER.md`](WORKER.md) is the director's guide.

### Owner setup

On the subscription the worker runs on the login `gemini-usage login` made, with the subscription home as `HOME`; in key mode it uses the consult's key file in your default home. It never needs `~/.agents/gemini-engine`. It needs Linux, tmux, jq 1.7 or later, git and a real `bun` on `PATH`. Steps 3 and 4 are key mode's; on the subscription the sign-in already made step 6's choices, and `tui` later opens that same home.

1. Turn off `agy`'s self-update: put `export AGY_CLI_DISABLE_AUTO_UPDATE=true` in your shell profile. The worker sets it for its own `agy`, but a run by hand without it lets `agy` replace itself, and the next start refuses the changed file.
2. Install `agy` by hand. Read Google's installer (`https://antigravity.google/cli/install.sh`), then do its steps yourself: download the archive, check its SHA512 against the manifest, and copy the binary to `~/.local/bin/agy`. Skip `agy install`: it only edits shell profiles. This is for the first `agy`; `tui` offers each later one (step 6).
3. Key mode: put `"modelProvider": "gemini"` in `~/.gemini/antigravity-cli/settings.json`. Without it `agy` ignores the key and may run on a Google sign-in, a consumer plan, so a key-mode worker refuses to start.
4. Key mode: never sign in with Google inside your default home's `agy`; if a sign-in exists there, sign out first. Its header should read "Gemini API key". The subscription's sign-in lives only in `~/.gemini-accounts/sub`.
5. Write the pin, the record of the `agy` you approve. Only you write it, by hand or through `tui`'s update on your yes; agents never do.

   ```sh
   (umask 077; p=$(realpath ~/.local/bin/agy); printf 'path=%s\nsha256=%s\nversion=%s\n' "$p" "$(sha256sum "$p" | cut -d' ' -f1)" "$("$p" --version | head -1)" > ~/.agents/gemini-agy)
   ```

   Its three lines are `path=` (the binary's real path), `sha256=` (its hash) and `version=` (its `--version`). The worker hashes the binary at every start, runs exactly the file it hashed, and refuses any other. `tui`'s update writes the pin itself; after an update by hand, check the new binary, then rewrite the pin. To go back to an older `agy`, put it at `~/.local/bin/agy` and run this command again. After an update or a re-pin, check by hand that the review leg's edit tools are still refused; nothing enforces it.
6. In your own terminal, never inside Claude Code, run `~/.claude/skills/gemini/scripts/worker-gemini.sh tui`. It starts the pinned `agy` interactively without the permission flag, in key mode with the key in your default home and on the subscription in the subscription home, and refuses to run where it sees an agent's environment (a guard against accidents, not a boundary). It runs `agy` in `~/.cache/gemini-worker/.tui` and refuses that dir when it is a link or holds `.agents/hooks.json` or `.agents/mcp_config.json`, which `agy` would run, as `start` refuses them in a worktree. When `agy` exits, `tui` ends whatever it left running.
   - Pick a colour scheme.
   - On "Terms of Service & Data Use", untick the data-collection box before Done: pressing Done accepts the terms.
   - Answer the folder-trust prompt.
   - In `/config`, set Enable Telemetry off, then quit.

   `worker-gemini.sh tui models` lists the model names.

   A bare `tui` first asks Google's release list, at most once a day and for at most 5 s, whether a newer `agy` is out, and if so asks `Update now? [y/N]`. It compares only a pin whose `version=` is plain dotted numbers, such as `1.5.15`, and stays silent for any other. On `y` it downloads the archive, checks its SHA-512 against the list, checks the one binary in it, installs it as `~/.local/share/gemini-agy/<version>.XXXXXX/agy`, switches the pin to it in one rename, checks that it still reads your quota where the old one did, putting the old pin back if not, and removes the versions it installed before; `~/.local/bin/agy` is never touched. Any other answer is asked again after 7 days. A failure prints one line and starts the old `agy`. The hash comes from the same list as the archive, so it proves the download intact, not the release safe. `tui models`, `tui --conversation` and `signin` never check.

A worker can plant files that run code with the key or the login at every later start, your own `agy` included. So the worker refuses `.gemini/config/hooks.json` in the home it runs in (`~/.gemini-accounts/sub` on the subscription, your default home in key mode), and refuses `mcp_config.json` there unless it is empty or has no `mcpServers` entry. `agy` writes an empty `mcp_config.json` itself. It also refuses a `hooks` or `mcpServers` key in that home's `.gemini/antigravity-cli/settings.json`, whether or not `agy` acts on them there, and leaves its other keys, permissions included, to you. A `settings.json` that is not strict JSON (comments, trailing commas) is refused there too; an empty or whitespace-only one passes. `tui`, `signin` and the quota probe check the home they start `agy` in the same way.

### Where the key and the login go

On the subscription the login is a file in the worker's own `HOME`, so every command a worker runs can read it, and so can any process of your user. The pump reads it at the start and before each turn line, hides every run of 16 or more of its characters, raw and JSON-escaped, from its log and pane, and refuses, unsent, a message or typed line that holds one. That redaction is best effort: the pump reads the login again only for each turn line, so a token refreshed after one, idle time included, is unknown to it until the next. Until then an echo of it can reach the log and the pane, `wait` can relay such a log line to the director, and a message or typed line holding it is not refused. What `agy` writes on its own in that home is outside that promise. The bounds are the separate account and revoking the login from that account's third-party access page.

In key mode the key is in the environment of `agy`, so every command a worker runs can read it, and so can any process of your user through `/proc`. The worker keeps it out of argv, tmux's environment, its log and its pane. A sender can still put it in a message; the pump refuses and deletes such a message, unsent, as it does on either auth a message or typed line holding a key file's line, whatever key it holds. What `agy` writes on its own is outside that promise: scan for the literal key yourself now and then, never through an agent (`grep -rlFf <(sed -n 's/^GEMINI_API_KEY=//p' ~/.config/gemini/.env) ~/.gemini ~/.cache/gemini-worker ~/.cache/gemini-leg`; no output means clean). The bounds are the key's "Gemini API only" restriction, the project spend cap and revoking the key. Where `/proc/sys/kernel/core_pattern` pipes crashes to a collector, the launcher's `ulimit -c 0` does not stop the kernel handing that collector a crash image, which can hold the key; on the host this was built on, the collector stored nothing in a test with a canary key.

### Spend

There is no default token cap. `start --cap <tokens>` ends a worker after the turn that reaches the cap. The count includes cached reads, since `agy` reports cumulative totals with them. Without a cap, three things bound a worker:
- its watchdog: 30 minutes per turn, or 15 minutes with no output;
- its director's life;
- on the subscription, the plan's weekly and five-hour quota windows; in key mode, the AI Studio project spend cap.

No quota gate stands before a worker's turns, so on the subscription a worker can spend a window down until the review leg's gate stops leg calls. In key mode the project cap is the only bound on money, and it lags about ten minutes, so set it before the first worker. For scale: on 2026-11-23, three short key-mode turns counted 28,794 tokens plus 35,972 cached reads, about 7 cents at Carbon's November price.

### Out of scope

- Codex directors and headless leads: they call the [review leg](#review-leg-linux).
- Steering or cancelling a turn in flight.
- Resuming an ended worker, except by hand in your own terminal: `worker-gemini.sh tui --conversation <id>`, with the id from the `init` event in the worker's log.
- A worker outliving its director.
- Listing or tailing beyond `tmux -L gemini-worker ls` and `wait`.
- macOS, and pruning old state dirs under `~/.cache/gemini-worker/`.
- `agy acp`, a key-injecting proxy, a guardian process, or an installer: `tui` only updates an `agy` already pinned.

## Review leg (Linux)

`scripts/run-agy.sh` starts one headless call of the pinned `agy` in the caller's own worktree, in place, and `scripts/resume-agy.sh` sends a follow-up turn. Gemini sees uncommitted and git-ignored files there and runs commands to read and search them. It is not the worker: no tmux, no worktree of its own, no director, one prompt and one answer per turn. A session starts it through its own permission gate. The scripts refuse a consult, a writer, and a worker started with permission checks or without grant `gemini` (`references/leg.md`, Who may start it); the engine does no such check. `references/leg.md` is the caller's guide: arguments, exits, the `GEMINI:` record line, limits.

It runs commands with the login linked into its private home for each turn (in key mode, the key in its environment, as the worker does), and with everything else your user can do: read any file you can, write anywhere, use the network. Its edit tools are refused, but a command still writes, so that is hardening, not a boundary. `agy`'s state for each call stays in a private home inside its run dir under `~/.cache/gemini-leg/`, never in `~/.gemini` or the subscription home. Before each launch there, a wrap-up's included, the engine refuses that home if it holds a `hooks.json`, an `mcp_config.json` with servers, or a `settings.json` with any key that turns the leg off below; the refusal skips a wrap-up and refuses the next turn. Run dirs accumulate, and a transcript there can hold a piece of the login (one a command printed encoded, or one from a token refreshed mid-turn, in that turn's `log.ndjson` and `stderr.txt`) or, in key mode, the key if a command printed it: the key scan under [Where the key and the login go](#where-the-key-and-the-login-go) covers them.

### Owner setup

On the subscription, the owner setup above is all the leg needs, with `bin/gemini-usage` in the same checkout as the skill: the leg runs that copy, not the one on `PATH`, as its quota gate. In key mode, the key file, `key` in `~/.agents/gemini-auth` and the worker's setup steps 1 to 5 above (self-update off, `agy` installed by hand, `"modelProvider": "gemini"`, no Google sign-in, the pin) are all it needs. It never reads `~/.agents/gemini-engine`. It also needs `jq`, `flock`, `timeout`, `sha256sum` and a real `bun` on `PATH` outside the repository under review: before it runs any command, the leg drops every `PATH` entry inside that repository, inside its main checkout (for a submodule's linked worktree, the superproject holding it) or, for a bare repository, inside its dir; a plain submodule drops only its own entries. A `PATH` with no entry left stops the call with exit 2. In key mode, `agy`'s settings file may hold `trustedWorkspaces` beside `modelProvider`; one that holds `permissions` allow or ask rules, `allowNonWorkspaceAccess`, `toolPermission`, `hooks` or `mcpServers` turns the leg off, as do the home hooks and MCP servers the worker refuses. In key mode the engine reads and checks the whole file at each call and copies only `modelProvider` into the leg's private home; on the subscription it reads none of yours and writes none into the private home, and one found there is checked as above, strict JSON included.

### Turning it off and spend

A line exactly `Gemini leg: off` in a repository's `AGENTS.md` or `CLAUDE.md` turns the leg off there; a marker in the main checkout also covers its worktrees. That line is the only thing that keeps a repository's files from Google, and it does not affect a consult you ask for. Each call has a token limit, by default 4,000,000 counted tokens with cached reads for a fresh run and 2,000,000 for a resume, but it is a trigger on observed tokens, not a bound on dollars or quota. On the subscription, `gemini-usage gate` judges the weekly and five-hour windows before each call and stops it, `GEMINI: unavailable (cap)` with nothing sent, when one is spent or under its 10% floor; `gemini-usage` shows both windows. In key mode the AI Studio project spend cap stays the only bound on money.
