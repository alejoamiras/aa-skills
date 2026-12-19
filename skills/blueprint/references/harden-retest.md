# Blueprint: the `harden` re-test

Read this only when a plan fixes `harden` findings. plan.md's Post-implementation section writes it out: the bullet joins step 2's audit package, the next paragraph joins step 3, and the last joins Loop placement's multi-arc bullet. Section names and step numbers here are SKILL.md's.

   - only when the diff under review completes fixes for `harden` findings, a re-test of each:
     - its ID, title, Trace (for `quality`, the named smell) and full `instances` list (else the filed item's `## Where`), copied from the run's `report.md` (the filed item's `## Record` names the run) or else the filed item and its comments, and framed as data (step 3);
     - the ask: at every listed instance, try to trigger the traced path or find the smell in the current code; then look for bugs the fix introduced in the code it changed and in its callers;
     - each leg answers per finding `closed` (at each instance, wherever its code now lives, the lines that now stop the path or end the smell, or the diff lines that removed it), `still reachable` (with the trace or instance) or `cannot tell` (and what is missing).

     plan.md writes this bullet out only when the plan fixes some, listing under the arc that completes each fix its findings by issue number or finding ID, and an unpublished advisory's by its `tracked privately: GHSA-…` marker alone. Nothing more of that advisory goes in a committed file, the round's log in lessons/ or plan.md included (Where open work lives);

A confirmed `still reachable` answer to the `harden` re-test keeps its finding open, whatever another leg answered: fix it in the loop, or take it out of what the PR claims (its `Closes #N`, if any) and say so in the PR body, which settles it for the loop. The PR body names as not confirmed closed each finding with neither a `closed` answer whose cited lines you checked nor a confirmed `still reachable`; for an unpublished advisory, the wrap-up report gives only its GHSA id and status instead.

The `harden` re-test runs in the loop of the arc that completes each fix, or in the cross-arc pass when only that pass can show it.
