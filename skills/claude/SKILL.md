---
name: claude
description: Invokes the Claude Code CLI headlessly to get a second opinion from the Anthropic model family (Fable / Opus) on a plan, design, analysis, or piece of code. This is the foreign-reviewer leg for sessions driven by Codex (or any non-Claude harness) — the mirror of the `codex` skill. Use ONLY when the user explicitly asks to involve Claude ("ask claude", "have claude review", "get claude's take") or when a protocol you are running (blueprint, harden) calls for the foreign reviewer and the driver is not Claude Code. Does not invoke proactively. Inside Claude Code itself, use the Agent tool for reviews — a Claude asking Claude is not a cross-model review. The one Claude Code use is load sharing: offloading read-only or web-research worker tasks to ANOTHER `claude-usage` roster account when the user asks or this session's account is low on quota (`CLAUDE_ACCOUNT=other`, `CLAUDE_CONSULT_ROLE=worker`). Writing code goes only through `writer-claude.sh`, a separate edit-only session in one linked worktree, started when the owner asks for one or a lane brief names it.
---

# Ask Claude for Review

Use the `claude` CLI to get a second opinion from a different model family. Claude runs as a separate agent that can read files in the current repo, so it's useful for sanity-checking plans, designs, risky code changes, or observations that you want challenged by a fresh perspective.

**Only invoke this skill when the user explicitly asks for Claude, when a protocol names the foreign reviewer and you are driving on Codex, or to offload work to another account (see "Offloading to another account").** Do not reach for it on your own initiative otherwise.

**Claude is not an oracle.** It can be confidently wrong, miss context, hallucinate APIs, or misread the code. Treat its response as input to your own reasoning, not a verdict. Be critical: if Claude disagrees with you, weigh the argument on its merits; if Claude agrees, don't assume that confirms your position.

## How invocation works (read this first)

This skill ships with three helper scripts under `~/.agents/skills/claude/scripts/` (also linked at `~/.claude/skills/claude/scripts/`):

- `run-claude.sh` — starts a fresh headless Claude session
- `resume-claude.sh` — appends a follow-up to an existing session
- `writer-claude.sh` — runs a Claude Code writer that edits one linked worktree for the session that starts it (see "Writing code in a worktree" below)

**Why scripts and not raw `claude -p` calls?** Each shell command runs in a fresh shell — environment variables and shell state do **not** persist between calls. A multi-step pattern like "mktemp a dir, run claude, parse the JSON, resume later" is impossible to do safely across separate calls without a global file, and fixed-path files caused cross-contamination between concurrent sessions in the codex skill's history. The scripts do the whole flow in a single process; the per-invocation temp dir lives only inside it. They print a structured trailer that you read into your transcript, which is the only "memory" that survives across shell calls.

**Codex sandbox — the scripts must run escalated, and escalation may be refused.** `claude -p` needs the network (Anthropic API) and writes its session transcript under `~/.claude/projects/`; neither is possible inside Codex's `read-only` or `workspace-write` sandbox, where the first attempt fails with a DNS/connection error or a permission error. Don't retry inside the sandbox: rerun the script with escalated permissions (`require_escalated` + a one-line justification), which normally surfaces as one approval prompt to the user. `network_access = true` in `~/.codex/config.toml` is not sufficient on its own because of the `~/.claude` writes. **Preflight** before a protocol depends on it: the question is whether the session *has or can obtain* the access the script needs. A session already running with sufficient access (e.g. `danger-full-access`) launches it directly — use what's granted, never widen it yourself. Otherwise you need an approval, and under `approval_policy = never` or with no human present none can be granted by anything in this file — the foreign review is then **blocked**. Say so explicitly, log it (in `lessons/` when inside a plan), and let the calling protocol hold its gate; never fake the review with a same-family pass.

**What the reviewer can and cannot do.** The scripts start Claude with `--safe-mode` (no user CLAUDE.md, hooks, MCP servers, skills or plugins — auth still works, unlike `--bare`, which is API-key only), `--restricted --strict-mcp-config` and one tool set per sandbox: `read-only` gives `Read,Grep,Glob` on files under `<cwd>` and nothing else; `web-read` gives `WebSearch,WebFetch` and no file tools, so a page that injects instructions finds no repo content to leak. Never both in one run. No Bash, so it cannot run `git diff` — put the diff under review in the prompt, as the codex protocol already does. The consult has deliberately **no writing mode**: a reviewer with edit rights running under Codex's escalated sandbox would have the combined blast radius of both harnesses. Writing goes only through `writer-claude.sh` (below).

## First call

1. Write the prompt to a file via `mktemp` (`mktemp -t claude-prompt-XXXX`) — never a fixed path (see "Hard rules").

2. Run the helper. The default reasoning effort is `claude.consult.effort` in `lib/models.json` (`lib/models.sh claude.consult.effort` prints it) — keep it unless the user or the calling protocol says otherwise:

   ```bash
   ~/.agents/skills/claude/scripts/run-claude.sh <prompt-file> <cwd>
   ```

   Arguments are positional and identical to `run-codex.sh`: `<prompt-file>` (required), `<cwd>` (defaults to `$PWD`), `<effort>` (`low | medium | high | xhigh | max`, defaults to `claude.consult.effort`), `<sandbox>` (`read-only`, or `web-read` for web research with no file access), `<model>` (defaults to `$CLAUDE_MODEL`, else `claude.consult.model`).

3. Calls take minutes at the default effort on a real review. Run in the background if you have other work; otherwise accept a long foreground wait.

4. The script's stdout ends with four lines you must capture:

   ```
   CLAUDE_DIR=~/.cache/consult/claude-XXXXXXXX
   SESSION_ID=<uuid>
   RESPONSE_FILE=~/.cache/consult/claude-XXXXXXXX/response.md
   LOG_FILE=~/.cache/consult/claude-XXXXXXXX/log.json
   ```

   The dir lives under `~/.cache/consult` (mode 700), so a conversation can be resumed after a restart; `claude-usage prune --delete` removes it 30 days after its last turn, and nothing else does.

5. **Echo the SESSION_ID and CLAUDE_DIR back in your reply to the user** so a later turn can resume even after the shell that ran the script is gone.

6. Read Claude's reply from `RESPONSE_FILE`. `LOG_FILE` is the raw JSON result (`is_error`, `num_turns`, `total_cost_usd`, `permission_denials`) — check `permission_denials` if the answer looks like Claude couldn't see something (a path outside `<cwd>` is denied by design). A non-zero exit means the run is NOT a review: exit 1 covers a reported error, malformed output, and — on resume — an answer under a different session id; don't quote `RESPONSE_FILE` as findings in that case.

If the SESSION_ID scrolled out of context but you still have CLAUDE_DIR, the id is also persisted at `$CLAUDE_DIR/session_id` — `resume-claude.sh` reads it from there when its first argument is empty.

## Following up / resuming

If Claude's response is unclear, seems wrong, or you want to push back, **resume the same session** rather than starting fresh — Claude retains its prior reasoning.

```bash
~/.agents/skills/claude/scripts/resume-claude.sh <session-id> <followup-prompt-file> <claude-dir>
```

Pass the same `<claude-dir>` you got back from the first call (a resume takes only a dir shaped and placed as a run's: a real dir of yours, mode 700, directly under `~/.cache/consult`, named `claude-XXXXXXXX`, holding no link): follow-up files (`response-1.md`, `followup-1.md`, `log-1.json`, …) accumulate there, and the run resumes in the cwd and on the model recorded by the first call (so a session that fell back to `opus` stays on `opus`). If both `<session-id>` and `<claude-dir>` are passed, the script verifies they match when the directory records an id and refuses on mismatch. Only the dir? Pass `""` as the session id. If Claude answers under a different session id the script exits 1 and reports the id it actually used — treat that as a fresh session, not a continuation. Don't resume the same dir in parallel — the numbered-suffix selection isn't atomic.

## Reasoning effort and model

Standalone consults run at the table's `claude.consult.effort`, the strongest — the whole point of asking is the strongest critique. A calling protocol may pin lower deliberately (blueprint pins `high` for every foreign-reviewer round); respect the caller's level, never silently bump it. The script sets `--effort` and `CLAUDE_CODE_EFFORT_LEVEL` together because the env var outranks the flag.

The model defaults to `claude.consult.model` in `lib/models.json` (Claude's top-tier alias; `lib/models.sh claude.consult.model` prints it), overridable via the fifth positional argument or `CLAUDE_MODEL`; `resume-claude.sh` reuses whatever the first call ran on unless told otherwise. Pass `opus` while Fable is unavailable. `sonnet`/`haiku` are for smoke-testing the plumbing, not for reviews. Check the CLI is logged in with `claude auth status` before a long unattended run.

## Which account

Consults run on whatever `CLAUDE_ACCOUNT` names, default `best`: with `claude-usage` installed (aa-skills `bin/`), `run-claude.sh` asks it for the roster account with headroom under `~/.claude-accounts/` and starts Claude through `claude-usage run`, which exports that account's config dir — and its token, for an account added from a `claude setup-token` — to the one process. Set `CLAUDE_ACCOUNT=<name>` (any unique part of a name) or `main` (the `~/.claude` login) on the call to pin one; an unknown name is exit 2. When `best` cannot be resolved, or `claude-usage` is absent, the consult runs on the `~/.claude` login with one stderr note rather than failing. The resolved account is recorded in `<claude-dir>/account`, so `resume-claude.sh` stays on it and ignores `CLAUDE_ACCOUNT`; a UUID-only resume finds it by the session's transcript. Pin a specific account only when the user asks for it; `best` already moves off a spent one. Never copy credentials between config dirs.

## Offloading to another account (Claude Code driver)

A Claude Code session can hand a task to a different roster account to spare its own quota. This is load sharing, never a review: a same-family worker does not count as a cross-model or independent opinion anywhere a protocol asks for one.

- **When**: the user asks, or you plan a fan-out of three or more read-only tasks and this session's account is under about 25% of its 5-hour or weekly window. `claude-usage current` names this session's account; find that row in `claude-usage --json` (the `active` flag marks the `~/.claude` slot, which is not always the caller).
- **How**: `CLAUDE_ACCOUNT=other CLAUDE_CONSULT_ROLE=worker run-claude.sh <prompt-file> <cwd> <effort> <read-only|web-read> <model>`.
  - `other` resolves to the best roster account except the caller's own, and fails rather than fall back to it.
  - `worker` swaps the reviewer preamble for a delegated-task one; nothing else changes.
  - `read-only` for codebase research, with `<cwd>` set to the repo. `web-read` for web research, with `<cwd>` set to one fixed empty dir, `mkdir -p -m 700 ~/.cache/claude-web-cwd` (a temp-dir cwd would be gone after a restart, and resume-claude.sh refuses a recorded cwd that no longer exists): WebSearch plus WebFetch on any domain, no file tools.
  - A session keeps its sandbox for life: run-claude.sh records it per session id, and resume-claude.sh refuses records that disagree.
  - Pick the model the task needs (`sonnet` for a research fan-out). Run several with `run_in_background`, then read each `RESPONSE_FILE`.
- **Limits**: each worker starts with no context, so brief it fully. It cannot write. Results come back as files, not task notifications. Accounts are ranked for the model you pass (run-claude.sh hands it to `claude-usage` as `CLAUDE_USAGE_MODEL`): Fable work skips an account with no Fable left. Setup-token accounts cannot read `/usage`, so `claude-usage` reads their headroom from the rate-limit headers of one 1-token Fable request, at most once per TTL. `other` skips every alias of the caller's account (same email or organization). A token that was never measured is picked only after every account with measured headroom.
- **Network caveat**: WebFetch reaches private addresses over HTTPS (verified 2026-10-06; plain HTTP fails because WebFetch upgrades it). A `web-read` worker holds no repo content, but a hostile page could steer it at an HTTPS service on the local network. Don't use `web-read` where such services are sensitive.

## Writing the prompt

Claude starts with zero context from this conversation — and, under `--safe-mode`, none of the user's global instructions either. Brief it like a colleague who just walked in — the same template as the codex skill: the specific question; **Facts** (verified, with file:line) vs **Inferences** (unverified, to challenge) vs the thing under review; relevant paths (Claude reads files in `<cwd>` itself — prefer pointing at files over pasting blobs, but paste short critical snippets inline, and paste the diff under review in full since it cannot run `git`); an explicit instruction to be critical ("find problems with this, don't validate it; if the approach is fundamentally wrong, say so"); and the response shape you want ("under N words: one-line verdict, bulleted concerns, then what looks fine"). The script prepends a short role preamble (independent reviewer, not the driver, read-only) — don't repeat it. Anything you paste — diffs, logs — lands in the reviewer's transcript under the driver's `~/.claude/projects/`; redact secrets before sending, exactly as you would for codex.

## After Claude responds

- **Verify claims**: file paths, symbols, flags, "X doesn't exist" — check them before acting. Claude can misread the repo, and it can also misreport its own environment (e.g. that it could not read a file when it never tried).
- **Weigh concerns by strength**; separate real objections from nitpicks.
- **Flag disagreements explicitly** — both views and your current take; don't silently flip.
- **Resume rather than restart** for pushback or clarification.
- **Summarize for the user**; offer `RESPONSE_FILE` for the raw text.

## Writing code in a worktree (writer)

`writer-claude.sh` runs a Claude Code session that edits one linked worktree for the session that starts it (its director); a turn is one `claude -p` run resuming the same session. Same commands, exits, turn lines and lead rules as `writer-codex.sh` in the `codex` skill (its `references/writer.md`): read the whole diff before running anything from the tree, no git on `gitconfig=changed|unknown`, no commit on `head=moved`, your git on its tree under the signing allowlist with no hooks.

```bash
~/.claude/skills/claude/scripts/writer-claude.sh start <worktree> <prompt-file> [--name <slug>] [--model <m>] [--effort <e>] [--timeout <min>]
~/.claude/skills/claude/scripts/writer-claude.sh wait|send|stop <slug> ...
```

- **Rung 1, edit-only**: `Read,Grep,Glob,Edit,Write` with edits accepted and nothing else allowed (`-p`, `--permission-prompts none`), confined to the worktree by `--restricted`, without the owner's instructions, hooks, skills or MCP servers (`--safe-mode --strict-mcp-config`). No Bash: Claude's own Bash sandbox has not been shown to start where writers run, so you run the tests. `denied=` counts the tool calls it refused. Only a director whose launch flags prove rung 1 or higher (`--permission-mode acceptEdits` or `auto`, or no permission checks) may start it: a writer never edits more freely than its director.
- **Accounts**: `CLAUDE_ACCOUNT` (default `best`) is resolved once and recorded as its key; `claude-usage` prints the account's name on the turn's stderr, which stays in the writer's state dir.
- Under a Codex director, start it escalated, as a consult: Claude Code needs the network and writes its account's dir.

## Hard rules

1. **Never write consult artifacts to a fixed shared path — anywhere.** Only `mktemp` paths: the scripts allocate theirs internally; your prompt file comes from `mktemp -t claude-prompt-XXXX`.
2. **Never use `claude --continue` (or `-c`).** It resumes the most recent session for the cwd — across every session on the machine, not just yours. Resume only by the explicit `SESSION_ID` (or `""` + `CLAUDE_DIR`). Have neither? Tell the user and start fresh.
3. **Never invoke `claude -p` directly.** Use the helper scripts.
4. **Don't override the model unless the user explicitly asks** — override via the positional argument or `CLAUDE_MODEL`, never by editing the scripts.
5. **Never widen the reviewer or worker** — no `--dangerously-skip-permissions`, no `bypassPermissions`, no extra `--tools`, no writing mode, no sandbox mixing file and web tools. If a task needs Claude to *change* code, that is `writer-claude.sh` or a Claude Code session, never a consult.
