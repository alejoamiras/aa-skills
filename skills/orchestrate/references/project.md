# Big projects

Read this for `/orchestrate project`, or when several results depend on each other or the plan itself needs research. Read it again after a compaction. One plan with a stack of pull requests is `blueprint` alone.

A project is a graph of steps. A **step** is one piece of the project with one proof, its **gate**: something anyone can observe that shows it works. A step is not a lane: who does it is chosen when it starts (6). All of `SKILL.md` still holds. The files are in the home, under `projects/<slug>/`:

| File | What |
|---|---|
| `dag.json` | The promises, the steps and their state. You edit it. |
| `decisions.jsonl` | The project's decisions. Only `BOARD decide <folder>` writes it. |
| `report.json` | The final report. |
| `research/` | One short map per piece. |
| `site/` | What is published. Only `BOARD build <folder>` writes it. |

`page/example/` in this skill has one of each. Copy its shape; `BOARD build` names every mistake.

## 1. Ask, once

Before any planning, in the same batch as the questions of `SKILL.md`'s Start:

- What does done mean? Write it as three to seven promises that someone could check.
- What must not change?
- Who approves the graph: the owner or the panel?

## 2. Mark the start

Record each repository's starting commit in `start`, and push a tag or a branch at it. Tell the owner what a commit cannot undo: deployed things, data, money.

## 3. Research

Cheap subagents in parallel, one per piece: what is there, how it behaves, what it cannot do, with the file or page that shows it. Each writes a short map into `research/`. A narrated explainer (`explainer`) only if the owner asked for one.

Where the design is open, ask Codex and Gemini (unless it is off) for a design each before you settle on yours, and try the riskiest part in a throwaway.

## 4. Draft the graph

You write it. For every step ask: what must be true before this can start? That, and nothing else, goes in `needs`.

- Level 0: the repository, its CI and fast local checks, set up as the `my-stack` skill says.
- Level 1: the thinnest path that works from end to end.
- Then breadth, in parallel wherever two steps share nothing.
- Last: the proof audit, which depends on every build step.

The owner reads every text on the page: write names and plain words there, never an id, a lane's name, a command or a code in a sentence. An id is a few lower-case words joined by hyphens, such as `no-double-booking`. A title has at most 40 characters, because it has to fit its box; a decision's `name` has two to four words ("Date picker").

Every step has a one-line `intent`. Those that can start next also have their `gate`. Write one that would fail if the thing were faked. "The tests pass" is no gate. "A forged signature is refused by the deployed contract" is.

Something only the owner can do is a step too (`kind: owner`), so everyone sees what it holds up. List it in `needs_owner` as well: `what` starts with what to do, in at most 80 characters.

## 5. Have it audited

Codex, a fresh Claude and Gemini (its review leg, unless it is off), on one prompt file, none seeing another's answer. The goal and promises come first in it, the draft last. Ask each to write the steps it would expect before it judges the draft, then to look for:

- a missing dependency;
- a gate that can pass while the thing is broken;
- a promise that no gate proves;
- a step too big for one proof;
- what could run in parallel.

Fix the draft and log the choices. Get the approval agreed in 1 and record it in `approved`. Build the page, publish `site/` as an artifact, and give the owner its link.

## 6. Run

No build step starts before `approved` is set; research and set-up may. After that, a step starts when all it needs is done. Then choose how it gets done: one lane for all of it, several lanes at once, or one lane that takes several small parts or steps in a row. Each lane gets its own planning, as in `SKILL.md`; something small and clear needs none.

A step may have **parts**, listed in `parts` once you know them. "End-to-end tests for the app" is one step with one part per view of the app. Parts go one level deep: a part that needs parts of its own means the step should be several steps. So does a part that another step waits for. Listing, adding or dropping a part is running things, as long as the step's gate stays the same.

**Done** means: you ran the gate again yourself, for a build on a fresh checkout of the merged trunk. Put the commit, the command and what it printed in `evidence`. A lead's own run is not evidence: a branch can pass and the trunk fail. With parts, each must be done or dropped too, but that is not enough: seven views that pass one by one do not prove the app.

- `note` says what is true now, not a history, in 160 characters.
- A gate is frozen once its step can start. The panel may add, split or reorder steps, or sharpen a gate. Loosening a gate or dropping a promise is the owner's. `BOARD build` refuses a changed gate until a settled decision with that step as its `lane` is logged.
- A gate that fails later reopens its step. The steps that need it go back to `planned`; one with a part that has started becomes `blocked`, says why in `note`, and keeps its parts.
- A step you cut becomes `dropped`, with the reason in `note`, and so do its open parts. Never delete a step or a part.
- After level 1, break the code on purpose once and see its gate fail. A gate that stays green proves nothing.

## 7. Keep the page true

After every change of status, and at each report: edit `dag.json`, run `BOARD build`, publish only the files it names. If it refuses, the last good page stays; fix what it lists. A published decision is never edited: log one that replaces it.

The page starts private, but write it as if it were shared: no private fact, account name or path. One account owns it. After an account move, publish all of `site/` as a new page, even when the build finds no change, and give the owner the new link.

## 8. Proof audit

The last step. A fresh lead that built none of it, then a Codex review of its table. The audit changes nothing in the project, so its brief drops "Review", "Finish" and the report's lines on them, and there `ready` means that the table is complete. From a clean clone, it:

1. runs every gate that still applies;
2. follows each promise through the real path, and names every part that is still simulated;
3. searches everything since the start commit for stubs, mocks on real paths, skipped tests, hard-coded results and TODOs;
4. in a throwaway clone, breaks the code behind each promise and checks that the expected test fails, for that reason;
5. lists choices visible in the code that the log does not hold.

Its table has a row per promise and per gate: command, output, verdict. What could not be rerun is "not rerun", never "passed". A failed row reopens its step, and the audit runs again on what changed.

## 9. Final report

Write `report.json`; it appears on the same page. Once published, correct it, never remove it.

- Is each promise kept (`yes`, `partly`, `no`), and how do we know? What is still simulated?
- What went well, what went badly, what is left?
- Time and API-equivalent cost per lane. `LEAD status --json` has the cost.
- What the audit could not rerun.

The page itself lists the architecture decisions, then all the others. Accepting a promise that is not fully kept is the owner's choice: put it to them, never write it as done.
