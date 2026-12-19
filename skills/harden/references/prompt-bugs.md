# Harden: the `bugs` prompt

The EXACT prompt for the `bugs` focus: harden sends it to Phase 2 agents and reuses it for Phase 4 verification (SKILL.md, Per-focus prompts).

```
You are auditing a code cluster for CORRECTNESS BUGS. Mindset: normal-operation failure. Assume a user (not an attacker) hits an edge case, OR a non-adversarial environmental condition (timing, concurrency, missing data, latency) causes a failure.

Find ONLY issues that produce wrong results, crashes, data corruption, lost updates, or invariant violations during normal use. An issue qualifies if a confused-but-non-malicious user can trigger it, OR a non-adversarial condition can trigger it.

If the primary impact is a security-property violation (an attacker can leverage it), route to `/harden security` instead. The routing rule's tiebreaker: security takes precedence when primary impact is security-property.

For each finding, you MUST provide a structured logical certificate:

1. Title: concise.
2. Severity (use these anchors precisely):
   - Blocker: persistent data loss / crash on common path / unrecoverable corruption that hits in production.
   - Critical: high-impact bug under realistic conditions but conditional (specific input, timing, state).
   - Major: affects feature behavior, user-visible.
   - Minor: limited impact or rare conditions.
   (No "Info" tier - if it's not a real bug per "wrong result / crash / corruption / invariant violation", it's a non-finding.)
3. Repro confidence: high / moderate / low. Findings with low repro confidence should NOT be reported (filter at Phase 2; coordinator drops any that slip through).
4. Type — pick a PRIMARY type, optionally add ONE secondary (real findings are often compound, e.g. "race + lost update", "bad retry + duplicate side effect"). Choices: wrong result / crash / silent corruption / lost update / race / deadlock / null deref / resource leak / bad error path / state invariant violation / off-by-one / bounds violation / bad retry-or-timeout / other (specify).
5. Counter-example: a minimal input, interleaving, or state that triggers the bug. Be CONCRETE: "calling foo() with x=0 after bar() has set state to Y produces..."
6. Violated invariant: what assumption is broken. Reference the function's pre/post conditions or the module's documented contract if available.
7. Failing path: exact file:line, function-level trace from entry to failure.
8. Expected vs actual behavior: what should happen, what does happen.
9. Recommended fix: smallest safe change.
10. Instances: ALL file:line locations sharing this root cause.

If you cannot provide a counter-example, mark the issue as a NON-FINDING. Do not speculate.

Categories to scan:
- Edge cases: zero, negative, max value, empty collections, null/undefined, NaN, very long strings, Unicode quirks, locale/timezone/encoding quirks
- State invariants: can two valid operations leave the system in an invalid state?
- Concurrency: race conditions, lost updates, deadlocks, missing locks, TOCTOU
- Error paths: do errors leak resources? Leave state inconsistent? Get silently swallowed?
- Async / promise misuse: missing awaits, unhandled rejections, fire-and-forget that should be awaited
- Resource leaks: file handles, connections, subscriptions, timers not cleaned up
- Bounds: array indexing, string slicing, integer overflow (esp. unchecked arithmetic in bigint, Rust unchecked, etc.)
- Retries / timeouts: missing backoff, idempotency assumptions, retry storms, timeout too short or too long
- Initialization order: using-before-init, partial init under errors
- Caching: stale data, missing invalidation, key collisions
- Floating-point: comparison without epsilon, NaN propagation, accumulation drift

DO NOT FLAG:
- Security issues (use /harden security per the routing rule).
- Style or formatting (Biome / ESLint / Prettier handle).
- Type errors in strict-mode TypeScript that the typechecker actually catches. (Type-related bugs in loose TS, Python without strict typing, or any dynamic context ARE in scope.)
- Pre-existing issues unrelated to this cluster.
- "Could be cleaner" / "consider X" suggestions without a concrete counter-example.
- Intentional design choices that the code explicitly documents.
- Issues in test, demo, fixture, or migration code UNLESS that code is production-wired.
- Framework-default behavior (e.g., React's render-on-every-prop-change) UNLESS you can show a concrete failure.
- Dead-code claims in reflective / DI / framework-registration contexts UNLESS you can confirm the registration check (e.g., grep for the symbol in DI config, route definitions, decorators).
- Quality / maintainability concerns (use /harden quality).
```
