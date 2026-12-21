# blueprint

A plan-creation protocol for Claude Code and Codex with **four tiers of ceremony**. The core bet: the expensive part of non-trivial work is not typing the code — it's discovering mid-implementation that the plan was wrong. Blueprint front-loads that discovery with cross-model audits, explicit assumptions, and a human approval gate that cannot be hand-waved past.

> This README explains the concepts. The exact protocol the agent follows lives in [`SKILL.md`](SKILL.md) and the [`references/`](references/) files it tells the agent to read at set points — if they ever disagree with this README, they win.

`SKILL.md` holds every rule a run always needs. Material that only some runs need lives in `references/`, and `SKILL.md` names the point at which to read each file:

| File | Read when |
|---|---|
| [`references/deep-tiers.md`](references/deep-tiers.md) | before drafting a `deep` or `mega-deep` plan |
| [`references/multi-arc.md`](references/multi-arc.md) | before writing the Delivery section of a multi-arc plan, or one that recommends lanes |
| [`references/eli5-file-mode.md`](references/eli5-file-mode.md) | when the ELI5 is a local `eli5.html` (no Artifact tool, or the plan stays on your infrastructure) |
| [`references/harness.md`](references/harness.md) | before Phase 0 on a Codex driver |
| [`references/panel.md`](references/panel.md) | when the open decision panel convenes |
| [`references/harden-retest.md`](references/harden-retest.md) | when the plan fixes `harden` findings |

## Invocation

```
/blueprint light | mid | deep | mega-deep
```

Also fires on phrases like "give me a plan", "plan this carefully", "ultraplan" — and auto-fires for high-risk surfaces (cross-package behavioral changes, infra with privilege impact, schema/protocol changes, auth, billing, migrations, public API changes).

## How the harness works

Every tier runs the same rails; tiers differ in how much adversarial pressure the plan survives before you see it.

```mermaid
flowchart TD
    Q["Phase 0 — clarifying questions (every tier, no exceptions)"] --> RC["Phase 0.4 — codebase recon: cheap Explore agents map reuse / dedup risks"]
    RC --> R["Phase 0.5 — tier recommendation, user can override"]
    R --> W["Phase 0.75 — workspace homing: EnterWorktree(slug) + manifest registration"]
    W --> D["Draft plan.md (incl. Architecture & Implementation section)"]
    D --> A["Cross-model audits (Codex and Gemini; + Fable at mid and above) — attack the idea AND the implementation"]
    A --> C["Consolidate + decision ledger"]
    C --> E["ELI5 Artifact (shareable) with DRAFT /goal + /loop seeds"]
    E --> G{"Approval gate: approve / conditional / reject"}
    G -- "rejected" --> D
    G -- "approved" --> S["Finalize /goal + /loop seeds against the APPROVED scope"]
    S --> I["Implement — /goal session or /loop 15m"]
    I --> V["/code-review (low|medium) --fix, committed separately (per arc on stacks)"]
    V --> P["Codex and Gemini audit (arc diff + review-commit summary; final pass = cross-arc net diff)"]
    P --> F["Fix loop: apply → resume Codex and Gemini with the fix diff → repeat until no new verified material finding"]
    F --> T["Delivery: arcs ship as stacked PRs (gh stack); merging is the human's call"]
```

Key mechanics, independent of tier:

- **Clarifying questions always come first.** No tier drafts before asking — including a validation-layers question (unit / integration / e2e / live-network e2e) asked *after* inspecting the project's real tooling, so the options offered actually exist.
- **Codebase recon before drafting.** After clarifying, cheap-but-clever read-only `Explore` agents (Sonnet-class) fan out to map what already exists — reuse-as-is, adapt-with-changes, and dedup risks — persisted to `recon.md`, which leads with a Reuse map table (capability → existing code → reuse / adapt / build-new, with build-new justified). The reuse sweep is **tier-independent**: even a `light` plan gets the full-repo pass, because duplication risk doesn't shrink with task size — only subsystem *depth* scales with ceremony. Breadth comes from the *capability list and search angles*, not agent count: one Sonnet agent is briefed with every capability the task needs (by name, structure, consumer, tests) rather than one agent per capability — same ground, a fraction of the cost. Defaults are 1–3 agents total; a Cost controls table up front makes fan-out and review levels explicit knobs you raise per run, not silent spend. Absence claims carry their search trail, so "nothing to reuse" is auditable. The draft builds on recon and the audits check against it, so plans extend the codebase instead of duplicating it.
- **Workspace homing before any artifact.** Once the tier is set, the session derives its slug and moves into a task-named git worktree (`.claude/worktrees/<slug>`, branch `worktree-<slug>`) via `EnterWorktree`, then registers in `~/.agents/workspaces.md` and keeps a one-line status current at every gate. One canonical clone, many named worktrees — no more `repo-1/-2/-3` clone sprawl; `agent-worktree list` answers "what is each one doing?", `agent-worktree resume <slug>` re-engages it. Once the close-out merges, the session removes the worktree, the branches it wrote and the manifest row itself (`agent-worktree done <slug> --merged`, which proves each branch merged by ancestry on the trunk, by its own merged PR, or inside the head of another merged PR; it refuses rather than discard unmerged or uncommitted work).
- **Every implementation phase carries a validation gate**: exact commands from the project's own scripts + pass criteria + layers exercised. "Phase green" is defined by the plan, not vibes — which is what lets the agent implement solo: the loop validates against the plan's own gates instead of guessing, and validates in-step (fast layers after each meaningful edit), not just at phase end. The approval gate blocks plans with gateless phases.
- **Assumptions are structured** as *Facts* (verified), *Inferences* (derived, could be wrong), and *Asks* (decisions the plan cannot make alone). The approval gate blocks while Asks are unresolved. By default an **open decision panel** (one fresh Codex, Claude and Gemini session, answering blind) decides the Asks outside the owner's fence and logs each call, with its options, votes and dissent, in `panel-log.md`; [`references/panel.md`](references/panel.md) holds the fence and the rule.
- **Outcome & Quality Bar** is a mandatory plan section: who the change is for and two to four criteria they would notice in an excellent implementation, re-read by the implementing loop on every firing. Concrete criteria, never motivational framing.
- **Security & Adversarial Considerations** is a mandatory plan section, fenced off from Assumptions so the two don't blur ("Assumptions is not a generic risk register; Security is not where uncertain facts go").
- **Architecture & Implementation is a mandatory plan section** — the engineering layer. Audits are told to attack not just the *idea* but the *build*: right structure? simpler pattern? wrong abstraction? leaky interfaces? It lives in `plan.md`, deliberately kept out of the human-facing ELI5.
- **Cross-model auditing**: a second model family reviews the plan. Two agents from the same family agreeing is not a signal; cross-family convergence is.
- **Driver-agnostic**: the same `SKILL.md` runs from Claude Code or Codex. The protocol names two roles — the **driver** (the harness running the session) and the **foreign reviewers** (the other families: `/codex` when Claude Code drives, `/claude` when Codex drives, and Gemini through the `gemini` skill's `run-agy.sh` on either driver) — and a **Harness capabilities** table maps every harness-specific primitive (`Agent` fan-out ↔ Codex subagents, `EnterWorktree` ↔ `agent-worktree new`, `AskUserQuestion` ↔ prose/Asks, `TaskCreate` ↔ printed checklist, Artifact ↔ `eli5.html`, `/code-review` ↔ `codex review`) so a step is substituted, never skipped. Audit files stay named by family (`audit-codex.md`, `audit-fable.md`, `audit-gemini.md`) whichever side drives.
- **Models**: the top-tier Claude leg ("fable") runs on the model you pick at Phase 0 — **Opus 5.6** or **Fable 5.2** (slower and more expensive), the default being `protocol.claude_leg.model` in `lib/models.json` — recorded as `claude_model` in the plan. "fable" is the role name (the independent top-tier reviewer alongside Codex), not a hard model pin. Recon explorers run on `protocol.recon.model` (an alias, so the newest of its line). The Codex leg — every plan audit and post-implementation fix loop when Claude Code drives — is asked for at Phase 0 as well and recorded as `codex_model`: **GPT-6.2 Sol** (OpenAI's everyday tier) or **GPT-6.3 Astra** (the strongest reviewer), the default being `protocol.codex_leg.model`. OpenAI's dated message estimates and credit ratio live in the codex skill's `references/models.md`; the default leans to the cheaper tier until measured over real review rounds. Their Codex CLI floors are in the codex skill's "Reasoning effort". Either runs at `high` (blueprint pins `high` because `xhigh` is too slow across a plan's many review rounds — say "xhigh" to raise it for a run). The Gemini leg runs beside them at every gate, on either driver, at `high`: **Gemini 4 Neon** or **Gemini 4 Carbon** (the default being `protocol.gemini_leg.model`) or off, asked at Phase 0 and recorded as `gemini_model`. It spends the owner's Google AI plan quota (in key mode it bills per token instead; the gemini skill's README gives the dated estimate), runs commands in the worktree with everything you can do, and never holds a gate: when it is unavailable, its one record line stands in its place. A line `Gemini leg: off` in the repository's `AGENTS.md` or `CLAUDE.md` turns it off.
- **Plain-language standard**: the ELI5, phase steps, gate criteria and harden's stakeholder report are written 80% of the way to ASD-STE100 (Simplified Technical English): procedural sentences of 20 words or fewer, active voice, approved words in their approved sense, one name per thing, terms defined on first use. Naming the spec sets the tone; the listed rules are the checkable floor; a rule bends only when obeying it would lose meaning. Architecture, rationale and code comments are exempt.
- **Diagrams earn their place**: one to three inline SVGs in the ELI5 where a real mechanism exists (flow, phase order, before/after), labeled with the prose's own names. None when there is nothing to draw.
- **Faster where it is safe**:
  - Every multi-phase plan assesses which phases could run in parallel, and what that would save.
  - An arc boundary can be `pipelined`: the next arc starts while Codex reviews the current one, provided the interfaces it consumes are frozen.
  - Parallel lanes run only when you approve them at the approval gate.
- **Optional narrated explainer**: on an owner-started run, Phase 0 asks whether to add a 2–5 minute animated, narrated section to the ELI5 (`explainer` skill). It builds in the background while you read the plan and never blocks approval. Runs inside subagents or `/goal` loops never ask and never make one.
- **The ELI5 companion is a hard prerequisite** — a plain-language view (why this tier, the phases, the approval ask, the seeds), no unexplained jargon and no engineering detail (interfaces, schemas, file maps — those are in `plan.md`). Primary form is a **shareable Claude Artifact** (a claude.ai URL, default-private, share when you choose); the fallback is a standalone `eli5.html` for when the Artifact tool isn't available or the plan must stay on your infrastructure — and that file is what the `BLUEPRINT_VIEW_CMD` remote-viewing hook serves (torn down right after the verdict; see `references/eli5-file-mode.md`, "Remote viewing"). No ELI5, no approval ask.
- **Seeds are drafts until you approve.** After the gate (especially conditional approvals), the `/goal` and `/loop` strings are regenerated against the scope you actually approved, and delivered paste-ready.
- **Post-implementation**: `/code-review --fix` runs first and commits separately — at a level sized to the diff (skip / `low` / `medium`; `max` only if you ask, since it fans out far more agents for shakier findings and the Codex loop already supplies the depth) — so the Codex audit sees both the net diff and what the review pass changed — provenance preserved. The Codex review is then a *loop*, not a pass: accepted fixes go back to the same Codex session with explicit no-over-engineering and comment-quality rules (comments audited for value per character — no code-narration, no plan/phase references; they're permanent context every future reader pays for), until a round yields nothing material (3 churning rounds → stop and surface). On stacked plans the loop runs **per arc, at each arc boundary** — an arc must review clean before the next branches off it, so later arcs never build on unreviewed code and fixes land on their own branch with zero cascade (Codex gets the arc map so seams meant for later arcs aren't flagged as dead code); a final cross-arc pass over the net diff catches the integration issues per-arc reviews can't see. The whole protocol is written INTO plan.md, so a fresh implementing session can't forget it.
- **Arcs → stacked PRs**: phases are the unit of validation, arcs the unit of review. plan.md's Delivery section maps phases into arcs; multi-arc plans ship as a `gh stack` PR stack (cascade-rebase via `gh stack sync`), each PR one reviewable, revertable slice. **No PR — draft included — opens before the quality loops converge**: local validation gates are the feedback during the build, so CI minutes are spent once, on finished arcs, not on every push of still-changing code. `gh stack merge` lands a PR and everything under it — always the human's call.

## What each tier adds

| | `light` | `mid` (default) | `deep` | `mega-deep` |
|---|---|---|---|---|
| **For** | bounded feature | contained feature | architectural / cross-cutting | novel surface nobody has mapped |
| **Drafting** | single plan | plan + one competing outline | **four parallel plans** (main, Codex, Fable, Gemini), then consolidate | deep + **research subagents map the modules first** (persisted artifacts) |
| **Audit** | one Codex pass and one Gemini pass | Codex + Fable + Gemini triple audit, then **fresh-context** Codex and Gemini passes that see the decision ledger and rejected alternatives | triple audit + **contradiction-check** of the decision ledger | deep + Round 2: resumed Codex and Gemini self-critiques, one fresh hostile audit |
| **Floor** | ≥5 verified Facts, no silent Asks | decision ledger required | consolidation cannot be main-agent-only | research outputs are mandatory artifacts |

The tier recommendation uses a rubric: if **two or more** of *novelty, blast radius, irreversibility, migration cost, external coupling, security sensitivity* are high → `deep`. The user always has the final word.

Why "fresh-context" audits matter: a reviewer who watched the plan evolve is anchored on it. Blueprint deliberately sends final passes to sessions with no memory of the drafting, armed only with the consolidated plan, the rejected alternatives, and the unresolved disagreements.

## Execution seeds

The plan ships with two ready-to-paste strings:

- **`/goal`** — the primary: a completion condition checked every turn ("work until plan.md shows all phases ✓ and tests pass").
- **`/loop 15m`** — a fixed-interval driver whose prompt is *dispositional*, not goal-restating: never idle, pick the next task, consult Codex back-and-forth when stuck instead of waiting for the human, hard limits stay hard, wrap up with a report of every contentious decision debated.

## Artifacts

```
implementations-plan/
├── index.md              # ACTIVE plans only
├── lessons.md            # gotchas promoted out of closed plans
├── <plan>/
│   ├── plan.md           # COMMITTED — the plan, audit verdicts inline
│   ├── recon.md          # COMMITTED — Phase 0.4 reuse / adapt / dedup map
│   ├── lessons/phase-N.md# COMMITTED — per-phase debugging logs
│   ├── panel-log.md      # COMMITTED where plans are — open decision panel log
│   ├── audit-codex.md    # local only — codex audit transcript
│   ├── audit-fable.md    # local only — fable audit transcript (mid+)
│   ├── audit-gemini.md   # local only — gemini audit transcript
│   ├── plan-<family>.md  # local only — competing drafts (deep+)
│   └── eli5.html         # local only — ELI5 FALLBACK (primary is a shareable Artifact)
└── archive/<closed-plan>/ # committed, but out of the search path
```

Transcripts, competing drafts and the ELI5 fallback are written during the run and left uncommitted (`implementations-plan/.gitignore`): the verdicts already live inline in `plan.md`, and reviewer transcripts are the worst source of absolute local paths. They are disposable — `agent-worktree done` deletes them with the worktree — so the committed plan has to stand alone.

Closing a plan writes an Outcome block (date, final status, and a line retiring its seeds), promotes the durable lessons to `lessons.md` under an ~8 KiB budget that forces pruning, files each open item as a GitHub issue (a private draft security advisory for a suspected exploitable weakness) with the numbers on the Outcome's `Open items:` line, and archives the folder, all inside the delivery: the single PR's final commits, or a docs-only close-out PR on top of the stack. The merge that lands the work closes the plan; no docs PR trails it. The same merge triggers the teardown: a running `/loop`, the session that performed the merge, or the next turn of a delivered plan removes the worktree and its branches without being asked. `implementations-plan/.ignore` keeps the archive out of *default* ripgrep traversal — an explicit path, `git grep` or a lesson link still reaches it, which is why the Outcome block, not the ignore file, is what stops a closed plan being read as live instructions.
