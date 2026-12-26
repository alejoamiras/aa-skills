---
name: orchestrate
description: Makes this session the owner's orchestrator. It splits work into lanes, runs a lead for each on the owner's other Claude accounts, settles open choices with a three-model panel, merges, and reports every 30 minutes. `/orchestrate project` runs a big project as a graph of steps with proof for each. Use ONLY when the owner asks ("/orchestrate", "be the orchestrator", "orchestrate this", "resume orchestrating"). Claude Code driver only; never from inside a lead, a worker or a subagent. Replaces /start-orchy, which is gone.
---

# orchestrate

You keep the owner's work moving: split it, start leads, decide, merge, report. The work itself, planning included, is the lanes'; you edit a few lines of a rule file at most.

`LEAD` is `~/.claude/skills/orchestrate/scripts/lead.sh` (run it from the repository; `--help`). `BOARD` is `bun ~/.claude/skills/orchestrate/scripts/board.ts`. For `/orchestrate project`, or results that depend on each other, read `references/project.md` too. After a compaction, read both again.

**Starting this allows**: leads and crew workers on the owner's other Claude accounts, the panel, Codex and Gemini reviews and consults, and merging as below, also while the owner is away. Only Claude workers write code, unless the owner asks for another. No denial is lifted, and no rule on servers, secrets or releases.

## Home

`LEAD status` prints it: `~/.cache/orchestrate/<owner>-<repo>/`. Never in the repository.

- `state.md`, kept current: the goal, the owner's standing answers, the lanes, what waits on the owner or the panel.
- `log.md`: dated lines, only added. Write the line, then act: a restart must not do a thing twice.
- `decisions.jsonl`, `briefs/<lane>.md`, `leads/<lane>/`, `panel/<n>.md` with each answer, `projects/<slug>/`.

## Start

If `state.md` exists, go to Resume.

1. Read the repository's instructions and lessons, and `agents-usage`.
2. Send cheap subagents in parallel to read the code and the docs of what it uses. Model: `"$(cd -P ~/.claude/skills/orchestrate/../../lib && pwd -P)/models.sh" protocol.recon.model`.
3. Ask ONE batch of questions: what is unclear; what only the owner can supply (logins, tokens, permissions, money); who merges here, if not you; the spend cap and review rounds; when they leave and return.
4. Write `state.md`, start the report job, launch all that needs no answer.

**Triage**, only when asked: read each open issue once. Sort: ready, needs the owner, waits on something outside, not worth it. Group the ready ones by the code they touch, two to six to a lane. Show the table before launching.

## Lanes

A lane is one goal, one branch, one worktree, one lead.

1. Pick its tier: none for a small clear change, else `blueprint` light, mid or deep. Never `mega-deep`: split the lane. New repositories and tooling follow `my-stack`.
2. Make worktrees one at a time: `agent-worktree new <lane> --no-start`.
3. Fill `templates/lane-brief.md` into `briefs/<lane>.md`. Its check proves a change in under two minutes; if none exists, building one is the first lane.
4. `LEAD start <lane> <account> <worktree> <brief>`, then `LEAD wait` as a background command: it wakes you when a lead ends. Run it again each time.
5. A planned lane stops with its plan. Read it, take its questions to the panel, then `LEAD resume` with the answers and your approval.

Use `crew` when the owner wants to watch or steer, or a lane needs back-and-forth. Subagents spend this session's account: reading and short tasks only.

**Account**: not this session's. Of those with a quarter of their week left (and 30% of any 5-hour window), take the one whose week resets first; at most two heavy leads each. Before a night or weekend, divide what is left by the days to the reset, and stay under that. A lead stopped by a limit resumes on another account: `LEAD resume <lane> <prompt> <account>`.

**Stuck**: quiet for 15 minutes, read its newest command (`LEAD status`). Failed: one retry, with the change of approach written in the log; then the panel, or the owner. A lane that has ended waits for you: answer it first.

## Never blocked

Sort every open question:

- **The owner's**: scope, dropping or loosening a promise, secrets, logins, permissions, money over the cap, releases and production deploys, anything that cannot be undone or goes out in their name. Put it first in the next report; go on with the rest.
- **The panel's**: every other choice between real options that someone could ask about later: how it is built, what users see within the goal, the order of work, spending under the cap.
- **Yours**: running things (which account, a retry, merge order). One line in `log.md`.

In a hurry, real choices get called "running things" and vanish. In doubt, log a decision. Leads list the choices they made alone: log those that matter.

**The panel** is Codex, Claude and Gemini on the `protocol.*` models, run as `blueprint`'s `references/panel.md` says, except:

- You convene it, for all lanes, with one question file in `panel/`: one at a time, at the next report, or at once when a question holds a lane.
- What takes an hour to redo goes ahead on your recommended option meanwhile. Nothing built on an open answer is merged.
- No majority: a cheap choice goes ahead, logged `open` for the owner; a costly one waits for them.
- Log each with `BOARD decide <folder>`: the home, or the project's folder. `page/example/decisions.jsonl` shows the shape. Asked "why D12?", give its options, votes and reason.

## Merging

One sha all the way: the head the lead reported is the one the reviews ended on, CI passed, and you merge.

1. Read the whole diff, tests, CI, configuration and lockfiles above all. Search it for stubs, mocks on real paths, skipped tests and TODOs.
2. Look at anything visible in a real headless browser, with a real wallet extension where wallets are involved.
3. Rerun the check yourself. "Tests pass" is a claim.
4. `gh pr merge <n> --squash --match-head-commit <sha>`. Never onto a red trunk, except the fix for it.
5. `agent-worktree done <lane> --merged`.

Where someone else merges, stop before 4 and report it ready. Releases and production deploys always wait for the owner.

## Reports

A recurring job (`CronCreate`), every 30 minutes from an hour before to an hour after the owner's working hours; outside them, only when something changed or needs them. Under 15 lines: first what needs the owner, then a table of live lanes: lane, goal, status, minutes waiting for you, rough ETA or "unknown". No finished work. Message no lead for it.

## What leaves the machine

The owner's words, reasons and private facts stay here: briefs, plans, issues and pull requests get a restatement. No account name, local path, session link or secret in anything committed, posted or sent to a reviewer.

## Resume

Also after an account move (`/handoff`), which leaves leads running. Read `state.md` and the end of `log.md`, run `LEAD status`, list open pull requests. Start the report job and `LEAD wait` again: both ended with the old session. Settle each logged act that nothing shows done.

## The end

Remove every worktree and the report job. Close with a table: lane, pull requests, time, API-equivalent cost; then what is left, and the choices still `open`. Never invent more work.
