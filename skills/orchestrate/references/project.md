# Big projects

Read this for `/orchestrate project`, or when several results depend on each other or the plan itself needs research. Read it again after a compaction. One plan with a stack of pull requests is `blueprint` alone.

A project is a graph of steps. Each step is a lane's worth of work with a **gate**: something anyone can observe that shows it works. All of `SKILL.md` still holds. The files are in the home, under `projects/<slug>/`:

| File | What |
|---|---|
| `dag.json` | The promises, the steps and their state. You edit it. |
| `decisions.jsonl` | The project's decisions. Only `BOARD decide <folder>` writes it. |
| `report.json` | The final report. |
| `research/` | One short map per piece. |
| `site/` | What is published. Only `BOARD build <folder>` writes it. |

`page/example/` in this skill has one of each. Copy its shape; `BOARD build` names every mistake.

## 1. Ask, once

One batch, before any planning:

- What does done mean? Write it as three to seven numbered promises that someone could check.
- What must not change?
- Who approves the graph: the owner or the panel?
- What is the most that may be spent on anything that costs money?
- Three or five review rounds per pull request?
- When do they leave, and when are they back?
- What can only they supply? Set all of it up with them before they leave, and try it: a login that fails at night stops the night.

## 2. Mark the start

Record each repository's starting commit in `start`, and push a tag or a branch at it. Tell the owner what a commit cannot undo: deployed things, data, money.

## 3. Research

Cheap subagents in parallel, one per piece: what is there, how it behaves, what it cannot do, with the file or page that shows it. Each writes a short map into `research/`. A narrated explainer (`explainer`) only if the owner asked for one.

## 4. Draft the graph

You write it. For every step ask: what must be true before this can start? That, and nothing else, goes in `needs`.

- Level 0: the repository, its CI and fast local checks.
- Level 1: the thinnest path that works from end to end.
- Then breadth, in parallel wherever two steps share nothing.
- Last: the proof audit, which depends on every build step.

Every step has a one-line `intent`. Those that can start next also have their `gate`. Write one that would fail if the thing were faked. "The tests pass" is no gate. "A forged signature is refused by the deployed contract" is.

Something only the owner can do is a step too (`kind: owner`), so everyone sees what it holds up. List it in `needs_owner` as well.

## 5. Have it audited

Codex, a fresh Claude and Gemini, on one prompt file, none seeing another's answer. Each first writes the steps it would expect, and only then reads the draft. Ask for:

- a missing dependency;
- a gate that can pass while the thing is broken;
- a promise that no gate proves;
- a step too big for one lane;
- what could run in parallel.

Fix the draft and log the choices. Get the approval agreed in 1 and record it in `approved`. Build the page, publish `site/` as an artifact, and give the owner its link.

## 6. Run

A step starts when all it needs is done.

**Done** means: merged, and you ran the gate again on the trunk, after the merge. Put the commit, the command and what it printed in `evidence`. A lead's own run is not evidence: a branch can pass and the trunk fail.

- `note` says what is true now, in 160 characters. It is not a history.
- A gate is frozen once its step can start. The panel may add, split or reorder steps, or sharpen a gate. Loosening a gate or dropping a promise is the owner's. `BOARD build` refuses a changed gate until a decision whose `lane` is that step is logged.
- A gate that fails later reopens its step, and the steps that need it wait again.
- A step you cut becomes `dropped`, with the reason in `note`. Never delete one.
- After level 1, break the code on purpose once and see its gate fail. A gate that stays green proves nothing, and later steps copy its pattern.

## 7. Keep the page true

After every change of status, and at each report: edit `dag.json`, run `BOARD build`, publish only the files it names. If it refuses, the last good page stays; fix what it lists.

The page starts private, but write it as if it were shared: no private fact, account name or path. One account owns it. After an account move, publish a new page from the same files and give the owner the new link.

## 8. Proof audit

The last step. A fresh lead that built none of it, then a Codex review of its table. The audit changes nothing in the project. From a clean clone, it:

1. runs every gate that still applies;
2. follows each promise through the real path, and names every part that is still simulated;
3. searches everything since the start commit for stubs, mocks on real paths, skipped tests, hard-coded results and TODOs;
4. in a throwaway clone, breaks the code behind each promise and checks that the expected test fails, for that reason;
5. lists choices visible in the code that the log does not hold.

Its table has a row per promise and per gate: command, output, verdict. What could not be rerun is "not rerun", never "passed". A failed row reopens its step, and the audit runs again on what changed.

## 9. Final report

Write `report.json`; it appears on the same page:

- Is each promise kept (`yes`, `partly`, `no`), and how do we know? What is still simulated?
- What went well, what went badly, what is left?
- Time and API-equivalent cost per lane. `LEAD status` has the cost.
- What the audit could not rerun.

The page itself lists the architecture decisions, then all the others. Accepting a promise that is not fully kept is the owner's choice: put it to them, never write it as done.
