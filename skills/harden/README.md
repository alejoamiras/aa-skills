# harden

A **whole-codebase audit** skill — not a diff review. Three focuses (`security` / `bugs` / `quality`), five effort levels (`low` → `ultra`). Built as a map-reduce over parallel cross-model agents with a coordinator-of-specialists shape, drawing on the multi-agent auditing literature (RepoAudit's inter-procedural context caps, Cloudflare's coordinator pattern and ~1.2-findings-per-cluster density target, diverse-ensemble verification).

> This README explains the concepts. The exact protocol lives in [`SKILL.md`](SKILL.md), and the exact prompts and the filing phase in the [`references/`](references/) files it names — if they ever disagree with this README, they win.

## Invocation

```
/harden <security|bugs|quality> [low|medium|high|max|ultra]   # effort defaults to high
```

The routing rule, since every finding belongs to exactly one focus: **security** if an untrusted or over-privileged actor can violate confidentiality, integrity, authorization, or availability; **bugs** if normal operation produces wrong results without an adversary; **quality** only if behavior is correct and the issue is change cost. Ties go to security.

## How the harness works

```mermaid
flowchart TD
    S0["Phase 0 — scope confirm, then the headroom gate"] --> H["Phase 0.5 — home into its own worktree (harden-focus)"]
    H --> S1["Phase 1 — repo map (hierarchical for monorepos)"]
    S1 --> CL["Main agent clusters the repo — by entrypoint/sink (security), state owner (bugs), or boundary/similarity (quality)"]
    CL --> A["Claude agent per cluster, spread over accounts with headroom"]
    CL --> B["Codex agent per cluster"]
    CL --> G["Gemini agent per cluster, when it is on"]
    A --> R["Phase 2.5 — cross-rebuttal (high effort and above)"]
    B --> R
    G --> R
    R --> S3["Phase 3 — coordinator reduce: dedupe by root cause, resolve cross-model disagreements, assign severity"]
    S3 --> S4["Phase 4 — verifier pass, by severity bucket"]
    S4 --> S5["Phase 5 — report.md + findings.json + stakeholder report (Claude Artifact on Claude Code, report.html elsewhere)"]
    S5 --> S6["Phase 6 (opt-in) — file issues and private draft advisories, only the list the owner approves"]
```

The design decisions that matter:

- **Its own worktree.** Once scope is confirmed the run moves into a task-named git worktree (`harden-<focus>`), cut from origin's default branch unless told otherwise, and records the commit it audited. Nothing lands in the checkout everyone else shares, and a branch switch there cannot change the code mid-audit. The report is committed on the worktree branch and never pushed without a say-so: landing, keeping or discarding it is the user's call.
- **Map before audit.** A structured repo map (entrypoints, trust boundaries, dependency edges, generated-code exclusions) is built first; agents audit *clusters* derived from it, never random files. Monorepos get two-level hierarchical mapping so one bad map can't poison every downstream phase.
- **Cross-model always.** Every cluster gets a Claude agent *and* a Codex agent, at every effort level, and a Gemini agent unless Gemini is off: the `gemini` skill's review leg, on Neon or Carbon as picked at Phase 0, running every pass Codex runs. Gemini spends the owner's Google AI plan quota (in key mode, money per token) and reaches every file of the repository, not only the audit's scope; the Phase 0 question says so and offers `off`. Two same-family agents agreeing means nothing; cross-family convergence is the strongest confidence signal available, and a `high` confidence needs two families to have checked the trace in the source. Disagreement is itself recorded as a signal.
- **Evidence or it doesn't exist.** Security findings need a concrete source→sink trace; bugs need a minimal counter-example; quality needs a named smell (Fowler catalog or a mapped analog). "Could be vulnerable" is a non-finding by construction. Negative lists (what NOT to flag) cut more false positives than any prompting trick.
- **Bounded context.** In-cluster traces cap at ~4 functions of inter-procedural depth (beyond that, hallucination rates spike), with an escalation rule for handoff edges (event→listener, DI inject→consumer, hook→handler) so event-driven flows don't vanish at cluster boundaries.
- **Headroom first, load spread.** On Claude Code a run starts only when its account clears the floors on the window its plan has (no 5-hour window: its week), and Phase 2's Claude cluster agents go round-robin to the roster accounts that clear them too, this session's account last. Both read claude-usage's cached snapshot, never a probe.
- **Findings as data.** Beside `report.md`, every run writes `findings.json` (`harden.findings/1`): per finding its heading, impact, category, files, confidence and a script-computed fingerprint (focus, category, primary file, symbol), so the next run marks each new, recurring or gone against the newest earlier run of the same focus and coverage.
- **Dedupe by root cause, not location.** The same flaw in 5 places is one finding with 5 `instances` — remediation scope stays accurate without inflating counts.
- **Findings outlive the run, on your say-so.** After the report, Phase 6 proposes the following:
  - an issue per significant bug or quality finding;
  - a private draft security advisory for anything exploitable, never a public issue or comment.

  It files only what you approve, for the one repository it names. It matches what is already tracked, so a rerun comments instead of duplicating. Unattended runs only write the proposal.
- **Anchoring-guarded verification.** The verifier re-reads the source and states its own conclusion *before* seeing the original claim, ordered by severity bucket so a lone Critical is never crowded out by many Highs. Low-confidence Criticals get relabeled `Potential Critical`, never silently kept.

## What each effort level differentiates

Effort scales **agent intelligence and depth**; it changes phase composition only at Phase 2.5 (cross-rebuttal, `high` and above), and Phase 6 (filing) runs only when filing is `ask`.

| Effort | Map | Per-cluster agents | Gemini, when on | Cross-rebuttal | Coordinator | Verification |
|---|---|---|---|---|---|---|
| `low` | Haiku | Claude Haiku + Codex (low) | +1 pass | — | Sonnet | top 3 |
| `medium` | Sonnet | Claude Sonnet + Codex (medium) | +1 pass | — | Sonnet | top 5 |
| `high` ← default | Sonnet | Claude Sonnet + Codex (xhigh) | +1 pass | light | Fable | top 10 |
| `max` | Fable | Claude Fable + Codex (xhigh) | +1 pass | full | Codex xhigh | all Medium+ |
| `ultra` | Fable | 2× Claude Fable + 2× Codex, independent passes | +2 independent passes | full + Round 2 push-back | Codex xhigh | everything |

The coordinator deliberately switches family at `max`+: the map phase becomes Claude-heavy there, so a Codex judge at the reduce stage catches what Anthropic-family models share as blind spots.

> **Models:** the top-tier slot the table calls Fable runs on the model you pick at Phase 0 — **Opus 5.6** or **Fable 5.2** (slower and more expensive), the default being `protocol.claude_leg.model` in `lib/models.json`. Sonnet and Haiku are aliases that track the newest of each. The Codex legs run on the model you pick at Phase 0 too — **GPT-6.2 Sol** (OpenAI's everyday tier) or **GPT-6.3 Astra** (strongest, at a higher credit cost; OpenAI's dated estimates are in the codex skill's `references/models.md`), the default being `protocol.codex_leg.model`.

## Severity, per focus

- **security** — cluster agents report impact + exploitability *factors*; the coordinator assigns the CVSS v4.0 band centrally (bands drift when assigned per-agent).
- **bugs** — anchored ladder: Blocker (data loss / crash on a common path) → Critical (high-impact but conditional) → Major → Minor. No "Info" tier: not a real bug, not a finding.
- **quality** — priority = scope bucket (architectural/structural/local/cosmetic) × blast radius × change frequency. A local smell touched weekly outranks a dormant architectural one.

## Output

```
audit/<focus>/<YYYY-MM-DD>-<run-id>/
├── raw/          # repo map + per-cluster agent outputs (+ rebuttals)
├── findings/     # consolidated.md, verified.md, filing.md (Phase 6)
├── report.md     # engineering-facing
├── findings.json # the same findings as data, with statuses against the last run
└── report.html   # stakeholder-facing source, every focus (see report-template.html)
```

The stakeholder report leads each finding with a three-paragraph plain-language ELI5 (what it is; what an attacker would do / a user would trigger / gets harder to change, per focus; the fix) and tucks the technical trace behind a collapsible — built for the person who must prioritize fixes without reading code. When Claude Code drives and the user allows it, the page is published as a default-private **Claude Artifact** (URL recorded in `report.md`); on Codex, without the Artifact tool, or when findings must stay on the machine, it is the standalone `report.html` — decided once at Phase 0. A generic scaffold ships with this skill as [`report-template.html`](report-template.html).

## What it is NOT

Not a diff reviewer (use a code-review tool), not idempotent (cross-run agreement is signal), and not a substitute for human judgment on Critical findings. It is domain-agnostic — app, backend, and smart-contract code (Solidity / Noir / Aztec.nr) are all in scope.
