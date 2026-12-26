# Blueprint: open decision panel

Read this when the panel convenes. `SKILL.md`'s section "Open decision panel" says when that is.

## The fence

The owner decides these, never the panel:

- scope changes;
- secrets and credentials;
- IAM and permissions;
- set-up only the owner can do (logins, tokens);
- Phase 0's settings (models, tier, budget, the explainer, `/code-review`): their own Phase 0 rules decide them, and the explainer and `/code-review` need the owner's own words;
- a risk only the owner can weigh, named by a member and confirmed by the driver.

A brief, a Phase 0 answer or another skill may reserve more for the owner, never less, and Required: Proportion keeps its plan changes unless the owner predelegated them in writing, as `/orchestrate` does to its orchestrator. The panel answers questions. It never passes an owner gate (plan approval, a merge, filing, publishing). The owner may take up any panel decision, and their word then decides.

## Members

One decision maker per model family, each a fresh session, never the driver itself:

| Member | Claude Code driver | Codex driver |
|---|---|---|
| Codex | `~/.claude/skills/codex/scripts/run-codex.sh <q> <worktree> high read-only <codex_model>` | `harness.md`'s same-family row, on `<codex_model>` |
| Claude | `Agent`, `subagent_type: 'Plan'`, `model: <claude_model>`, the question file's text as its prompt | `~/.agents/skills/claude/scripts/run-claude.sh <q> <worktree> high read-only <claude_model>`, escalated |
| Gemini | `~/.claude/skills/gemini/scripts/run-agy.sh <q> <worktree> high open <gemini_model>`, in the background | the same script under `~/.agents/skills/`, escalated |

- **Models** are the values the run recorded (plan.md's front matter, or a caller's config) under the Gemini leg's precedence (the gemini skill's `references/leg.md`), so a front matter without `gemini_model` reads `off`. A Claude or Codex model the tier never asked (at `light`: `claude_model` on Claude Code, `codex_model` on Codex) is the one `"$L/models.sh" protocol.claude_leg.model` or `protocol.codex_leg.model` prints (`L` as the Model note sets it); record it in the front matter.
- **Gemini** is the review leg, never a consult. Every rule of the Gemini leg holds: precedence and `off`, the skip rule, its record line logged in lessons (or the caller's log), the worktree frozen while it runs, the `tree=`/`conf=` accounting, no permission laundering (a refused call goes to the owner), and on a Codex driver the escalation `harness.md` words.
- Every prompt starts with `You are a subagent. Don't run memo.` (the scripts add it; a native subagent prompt, Claude's `Agent` or Codex's `spawn_agent`, carries it by hand) and tells the member to change no file.
- An unavailable member is out for that convening; the log shows its record line or `unavailable`.

## Before convening

Sort every open Ask against the fence. A fenced Ask goes to the owner at once; unattended, it goes where the run's brief routes it, or with no route, the part that depends on it waits while the rest goes on. The panel gets the rest. A caller that runs several lanes (`orchestrate`) may convene the panel itself, with one question file and one log for all of them: a lane's brief says so, and the lane then sends its Asks up and convenes nothing.

## The question file

`implementations-plan/<plan>/_panel-<n>.md`: one per convening, every open Ask batched, the same file for every member. Members answer blind: none sees another's answer. The file holds:

- the paths of plan.md and recon.md, and the instruction to read the code each question touches;
- the fence above and the run's never-open and other prohibition lines: a member started in safe mode sees none of the owner's instructions;
- per question: its Ask id, its context in at most five lines, and lettered options plus `other`, with the plan's recommendation marked when it has one;
- the answer format, per question:
  - `pick`: a letter, or `other` with the option in one line (each `other` is its own option, never merged with another);
  - `why`: one line;
  - `facts`: each fact the pick rests on, and any fact against another option, with `file:line`;
  - `owner`: `none`, a fence category, or the risk only the owner can weigh;
  - `premise`: `none`, or a premise of the question that the code contradicts, with `file:line`.

## The decision

1. Verify every cited fact in the worktree. A pick with any failed cited fact does not count; a pick that cites none counts on its reasoning. A verified contradiction of a question's premise voids that question's vote: correct the premise and put it to a later convening.
2. An option that a verified fact shows breaking a stated rule, invariant or test is out, with every pick for it.
3. Check the leading option against the fence yourself, and each `owner` claim on its own, whatever happened to that member's pick. A confirmed fence touch or owner-only risk sends the question to the owner, even at 3 of 3. An unconfirmed claim is logged and vetoes nothing.
4. The option with at least two counted votes, and more than any other, is the decision. With two members, both must agree. Otherwise the owner decides.
5. One round, and the driver casts no vote.
6. Mark each decided Ask in plan.md (`Decided by the panel: (b), 2 of 3`) and act on it. An Ask for the owner stays open for the approval gate, or the run's route.

## The log

`implementations-plan/<plan>/panel-log.md`, created at the first convening and kept with the plan: committed where plans are committed; where plans are git-ignored, it stays beside the plan and is archived with it. Its first line names the members and their models. Then one block per convening, newest last, its heading naming the stage (`plan`, `phase N`):

```markdown
## 2026-12-18 14:05Z · plan · export batching

- A3 date format in the CSV: **(a) ISO 8601** over (b) epoch seconds, 3 of 3. Why: the importer already parses it.

| Question | Options | Codex | Claude | Gemini | Decision |
|---|---|---|---|---|---|
| A1 batch size | (a) 100 (b) 500 | b: fewer round trips | a: the API caps a response at 1 MB | b: the fixtures already use 500 | **(b), 2 of 3**, against Claude and the plan. Why: rows are small, so 500 stays under the cap |

To the owner: A4 (permissions: the bucket's write role). Not counted: Gemini's A2 pick (the limit it cites is per user, not per organization).
```

- A unanimous answer is one line; a split is one row. Name every member a decision went against, and the plan when it overrides the plan's recommendation.
- Record what went to the owner and why, each pick that did not count and why, and each unconfirmed `owner` claim.
- When the owner answers or takes up a decision, add one line under its block: `Owner: A1 → (a)`.
- The log holds only what could be published with the plan, as restatements (a private fact paraphrased is still private): never a local path, a session id, an account name, an artifact link, a secret or token, the owner's own words, or an unpublished advisory's finding (write `tracked privately: GHSA-…`).
