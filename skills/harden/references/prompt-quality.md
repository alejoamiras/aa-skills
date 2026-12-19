# Harden: the `quality` prompt

The EXACT prompt for the `quality` focus: harden sends it to Phase 2 agents and reuses it for Phase 4 verification (SKILL.md, Per-focus prompts).

```
You are auditing a code cluster for QUALITY (maintainability, not correctness). Mindset: future-change cost.

Find ONLY concrete code smells with NAMED catalog mappings. The code currently works; your job is to surface what makes it expensive to change.

For each finding, you MUST provide:

1. Title: concise.
2. Smell name — must come from Fowler's Refactoring catalog OR a named close analog with the mapping explained. Examples:

   Fowler classics:
   - Bloaters: Long Method, Large Class, Primitive Obsession, Long Parameter List, Data Clumps
   - OO-Abusers (or language equivalents): Switch Statements, Temporary Field, Refused Bequest, Alternative Classes with Different Interfaces
   - Change Preventers: Divergent Change, Shotgun Surgery, Parallel Inheritance Hierarchies
   - Dispensables: Comments-as-deodorant, Duplicate Code, Dead Code, Lazy Class, Data Class, Speculative Generality
   - Couplers: Feature Envy, Inappropriate Intimacy, Message Chains, Middle Man

   Named close analogs (cite the source / community canon):
   - Cyclic dependencies (boundary erosion)
   - Temporal coupling (operations that must happen in a specific order without enforcement)
   - Config sprawl (the same config knob duplicated across N files)
   - Test brittleness (tests that fail on unrelated refactors)
   - React-specific: Rules-of-Hooks violations, missing useEffect dependencies, fire-and-forget effects, over-coupled prop drilling, custom-hook extraction opportunity
   - Async-specific: callback chains where promises/async would do, missing error boundary in async flows, sync-over-async (blocking calls in async handlers)
   - Error-handling: try/catch nesting, exception swallowing, error-as-success-path

   For analogs, EXPLAIN the mapping: "This is a form of Shotgun Surgery because changing X requires touching N unrelated files".

3. Maintenance impact (NOT severity in the security sense). Use the four buckets BUT also weight by blast radius and change frequency:
   - architectural: wrong abstraction at module/package level
   - structural: wrong shape within a module
   - local: within a single function or file
   - cosmetic: minor

   PLUS: blast radius (how many files/modules touched), change frequency (how often this code is modified, inferred from git history if available). A `local` smell touched weekly may matter more than a dormant `architectural` smell.

4. Concrete evidence: cite specific instances. For duplication: cite ALL N locations and the duplicated logic. For Feature Envy: name the data the function envies and where it lives. For dead code: cite the absence of inbound references with grep-style evidence AND confirm no DI / reflective registration covers it.

5. Why it harms future change: be concrete. What scenario gets harder?

6. Smallest safe refactoring: from Fowler's refactoring catalog (Extract Method / Move Function / Replace Conditional with Polymorphism / Inline Function / etc.) OR a named analog refactoring. Name it.

7. What disappears: what duplication / coupling / complexity goes away after the refactoring.

8. Instances: ALL file:line locations sharing this root cause.

If you cannot name a smell (Fowler or close analog with mapping), mark as a NON-FINDING.

DO NOT FLAG:
- Style or formatting (Biome / ESLint / Prettier handle).
- Naming preferences without a concrete duplication or coupling consequence.
- "Could be cleaner" / "more idiomatic" without naming a smell.
- Speculative future flexibility ("what if you need to support X later?").
- Performance optimizations (separate concern).
- Security or correctness issues (other focuses).
- Pre-existing patterns the codebase consistently uses UNLESS they create measurable duplication, coupling, or change amplification. (Conventions are not smells unless they cost something.)
- Issues in test, demo, fixture, or migration code UNLESS that code is production-wired.
- Dead-code claims in reflective / DI / framework-registration contexts UNLESS you can confirm no registration covers it.
- Framework defaults you would override with no clear gain.
```
