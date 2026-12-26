# Harden: Phase 6, File (opt-in, owner-approved)

Read this at the start of Phase 6 when `filing` is `ask`, before the approval list is built, and before any step of it that another prompt names. Other section names and phase numbers here are SKILL.md's.

Until the audit dir lands, it is a finding's only record, and an unlanded worktree takes its findings with it. Filing gives the findings worth tracking a home that outlives the run. The homes are defined once, in the blueprint skill's **Where open work lives**: a GitHub issue for actionable work, and a **private draft security advisory** for anything exploitable, never a public issue or comment. This phase applies that section.

**When it runs**: only with `filing: ask`, after the stakeholder report exists. It writes the plan (step 1) and files nothing in these cases:
- the run is unattended;
- the authenticated `gh` user does not administer the repository (`viewerPermission` other than `ADMIN`);
- for issue rows only, issues are disabled.

**Pin the target first**: run `gh repo view --json nameWithOwner,viewerPermission,hasIssuesEnabled` once, from the worktree. Pass that `owner/repo` explicitly to every later call (`--repo`, or the literal path in `gh api`) and show it in the plan: the owner approves a list for one named repository.

1. **Plan**: write `findings/filing.md` with one row per verified finding: id, title, route, fingerprint, candidate matches, proposed action. Route by the first matching row:

   | Finding | Route |
   |---|---|
   | `Potential …`, or confidence `low` | report only |
   | `security` | private draft advisory |
   | `bugs` or `quality` that the Routing rule sends to `security` on a second look, or that you are unsure about | private draft advisory. Give it a CVSS band and CWE per the `security` framework first, and say why in the plan |
   | `bugs` Blocker / Critical / Major; `quality` architectural / structural | issue |
   | the rest | report only; the owner may promote any row to an issue |

   Findings NOT pursued are never filed.
2. **Match existing items**. This step only proposes; it writes nothing. A skip-filed run (one asked to leave out what is already filed) does this step before its report: a verified finding that an open issue, or a draft or triage advisory, already tracks goes under `## Already tracked` with that number, and stays out of the findings and the counts.
   - Each filed item carries `harden-fp: <focus>/<mapping>/<path>#<symbol>` in plain text under `## Record`. Mapping is the CWE, bug type or smell. Path and symbol are the primary sink or location. Leave out line numbers, because they drift.
   - Collect candidates from the complete lists, not from search:
     - issues: `gh api --paginate "repos/<owner>/<repo>/issues?state=all&per_page=100"`, dropping entries that have `pull_request`;
     - advisories: `gh api --paginate "repos/<owner>/<repo>/security-advisories?per_page=100"`.

     Candidates are items whose body or description holds the fingerprint, and items that name the same path, symbol or behavior. Items filed by hand rarely carry a fingerprint, so read the plausible candidates; do not stop at string matches.
   - A candidate is a match only once you confirm the same root cause and boundary. The fingerprint is a hint, not an identity: two distinct findings may share one.
   - An **active** match owns the work:
     - an open issue gets a comment with this run's evidence;
     - a draft or triage advisory gets nothing, recorded as already tracked.
   - Only when there is no active match does a closed issue, or a closed or published advisory, make this a recurrence. Check the finding against that item's fix first, then propose a new item that names the old one.
   - **A finding routed to an advisory never touches a public item.** It gets no comment on, and no link from, an existing issue, even one it matched. Its advisory may name the issue.
3. **Approve**: show the owner the target repository and the plan, with action, route, title, severity and match for each row, and, for each row whose path runs through uncommitted code, the `## What happens` text its body will carry. Ask once with `AskUserQuestion`: file the proposed actions, or file nothing ("Other" edits the list). Nothing is created or commented on before an explicit yes, and the yes covers that list only.
4. **File** the approved actions in order. Write each body to a `mktemp` file and pass it by path (`--body-file`, `--input`), never inline. No body holds a local path or any link to the report or the audit folder, the Artifact URL and a remote-view URL included: they are private to the owner.
   - **Issue**: `gh issue create --repo <owner/repo> --title "<title>" --body-file <file>`.
     - Add `--label` only for labels that already exist (`gh label list`); never create one.
     - The body uses blueprint's five sections:
       - `## What happens`: the ELI5's first two paragraphs, then the finding's Trace written as the path (initial conditions, actions, order, the invariant broken, the consequence), each step's location written as `## Where` writes an instance. `quality` names the smell, gives its evidence at its locations in whatever form the smell takes, and writes the change it makes harder as the consequence. Label the path or the smell `demonstrated` when Phase 4 confirmed all of it in the source, saying it was read, not run, else `plausible but unverified`, naming the step or location left unconfirmed.
       - `## Where`: each instance as a permalink at the audited commit, `https://github.com/<owner>/<repo>/blob/<sha>/<path>#L<a>-L<b>`. When that commit is not on GitHub, use `path:line @ <short sha>`. A location in uncommitted code (a dirty guest worktree) is marked `uncommitted, relative to <sha>`. Never link it as if that commit holds it.
       - `## Impact`: severity, confidence, found by.
       - `## Possible fix`.
       - `## Record`: `/harden <focus> <effort>`, run id, commit, fingerprint.
   - **Comment**: `gh issue comment <N> --repo <owner/repo> --body-file <file>`, with the same `## Where` and `## Record`, and the labelled path only when neither the issue nor its comments carry one or this run's differs in a step, saying which: added, or differs from the one above.
   - **Advisory**: `gh api -X POST "repos/<owner>/<repo>/security-advisories" --input <json>`. Fields:
     - `summary`: the title.
     - `description`: the five sections, written as for an issue, so `## What happens` carries the full trace.
     - `severity`: `critical|high|medium|low`, from the CVSS band. Never set `cvss_vector_string` as well.
     - `cwe_ids`.
     - `vulnerabilities`: required even when nothing is published. Use the package's real ecosystem and name (`npm`, `pip`, `go`, `rust`, … per the API's list), or `[{"package":{"ecosystem":"other","name":"<repo>"}}]` when there is no package.

     It needs a token with `repo` (or `repository_advisories:write`) and admin or security-manager rights.
   - **A failed advisory never falls back to a public issue.**
   - After each action, write its result into `filing.md`: `#N`, `GHSA-…`, or `commented on #M`.
   - On a failure, stop and report. A retry starts from `filing.md`:
     - skip what is recorded as done;
     - check the tracker for any action whose outcome is unknown;
     - ask again before the rest.
5. **Record**: add one line to `report.md`'s Executive summary listing what was filed and which findings remain report-only.
