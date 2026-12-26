---
name: my-stack
description: "Use when scaffolding a new repository, configuring dev tooling, setting up CI/CD, or working on owned repositories. Covers bun 1.4+ native-first, biome, husky, commitlint, lint-staged, shellcheck, actionlint, sort-package-json, playwright, vitest, monorepos, npm trusted publisher, OIDC, branch and release shapes, React + Vite, optional Effect 4 (indexers, relayers, pollers, time logic), supply-chain hardening, parallel-safe E2E, Cloudflare Workers with static assets by default (not Pages), OpenTofu only for real cloud infra, keyed runs (a command that needs real secrets gets them from 1Password via env-exec/op-remote, never from a .env with values)."
---

# My Preferred Development Stack

Tooling, conventions, scaffolding, and CI/CD for repositories I own. Use when scaffolding new repos or configuring existing ones. Pair with `~/.claude/CLAUDE.md` for the operating principles (workflow, plan protocol, code organization, security mindset).

## Where each topic lives

This file holds the stack choices: core tooling, the Bun 1.4 baseline with its swap table of built-ins that replace dependencies, frontend defaults, Effect 4, dependency management and the safety considerations. Each other topic has its own file under `references/`. Read that file before you do the work it covers, and again after a compaction.

| Topic | File | What it holds |
|---|---|---|
| Scaffolding a New Repo | `references/scaffold.md` | The project structure (monorepo layout), then steps 1–13: initialize; monorepo structure; supply-chain hardening, before any prod dependency is installed (among them the 7-day minimum release age, `bun.lock` committed, a frozen lockfile in CI); Biome with `noExplicitAny` as an error and its complexity budgets (cognitive complexity 15, 80 non-blank lines per production function, test suites nested at most 5 deep; never suppressed in new code); commit hygiene; shell and workflow linting; testing setup (`bun:test`, Vitest, Playwright); run isolation (a pointer to `references/run-isolation.md`); frontend (Tailwind v4, shadcn/ui, Storybook); root scripts; project docs (`implementations-plan/`); infrastructure tiers (among them a Cloudflare Worker with static assets by default, OpenTofu only for real cloud infrastructure); creating it on GitHub, and collaborator-only pull requests on a public one. |
| Run isolation | `references/run-isolation.md` | The canonical code templates for parallel-safe local services and tests: `scripts/run/registry.ts` (copied unchanged from `templates/run/registry.ts`) with the registry contract, `resolve-ports.ts`, `agent.sh`, `tests/e2e/global-setup.ts` and the required principles, among them isolate by ownership, not technology, and two bans: no hardcoded ports on the run path, no by-name kills. The `run-isolation` skill retrofits a repository to them. |
| CI/CD conventions | `references/ci.md` | GitHub Actions rules, workflow file naming, the per-package PR gate template (the `changes` job with paths-filter), the secret scan, the reusable workflow template, path-filter discipline, npm trusted publisher, OIDC, least-privilege tokens, the Cloudflare deploy (Workers Builds by default; when to deploy from GitHub Actions instead, and how to scope its token) and OpenTofu in CI. |
| Branch and release shapes | `references/releases.md` | The single and promote shapes, the promote conventions with the commands that create the rulesets, and the release skill to copy from `templates/release-skill.md`. |
| Keyed runs | `references/keyed-runs.md` | How a command that needs real secrets gets them from 1Password through `env-exec` and `op-remote`: the three named exceptions, the template grammar, the flow, what it guarantees and what it does not, and the one-time setup. |

## Core Tooling

| Tool | Purpose | Replaces |
|------|---------|----------|
| **bun** | Package manager, runtime, test runner, workspaces | npm/yarn/pnpm, jest, and (as of 1.4) a pile of small deps — see Bun 1.4 baseline |
| **biome** | Linting + formatting (single tool) | eslint + prettier |
| **vitest** | React component test runner (when Vite is in play) | jest |
| **husky** | Git hooks | n/a |
| **lint-staged** | Run linters on staged files only | n/a |
| **commitlint** | Enforce conventional commits | n/a |
| **shellcheck** | Shell script linting | n/a |
| **actionlint** | GitHub Actions workflow linting | n/a |
| **sort-package-json** | Consistent package.json key ordering | n/a |
| **playwright** | E2E testing (browser) | cypress, puppeteer |
| **storybook** | Component catalog / visual docs (frontend) | n/a |
| **ncu** (npm-check-updates) | Dependency update checking | npm outdated |
| **Cloudflare Workers (static assets + wrangler)** | Default hosting for anything that's "just a web thing" | Pages for a new project; a VPS you'd have to patch |
| **OpenTofu** | Infrastructure as Code — only once real infra exists (see `references/scaffold.md`, step 12: Infrastructure) | Terraform |

## Bun 1.4 baseline (new projects)

**Minimum Bun is 1.4.** Pin it and prefer built-ins over dependencies: every dep not installed is one that can't be compromised, can't rot, and costs no install time. Bun 1.4 is a large release (the runtime itself was rewritten in Rust) — the practical rule is *check whether Bun already does it before adding a package*.

```jsonc
// package.json
{ "engines": { "bun": ">=1.4.0" }, "packageManager": "bun@1.4.0" }
```

CI pins the same floor: `oven-sh/setup-bun@v2` with `bun-version: 1.4.0` (or `latest` once the floor is old news).

**Replace deps with built-ins** (all stable in 1.4 unless noted):

| Instead of | Use | Notes |
|---|---|---|
| `node-cron`, a systemd timer | `Bun.cron()` | Registers with the OS scheduler (crontab / launchd / Task Scheduler), so jobs survive process death |
| `sharp`, `jimp` | `Bun.Image` | decode/resize/rotate/encode JPEG, PNG, WebP, GIF, BMP |
| `better-sqlite3` | `node:sqlite` (or `bun:sqlite`) | built in, no native build step |
| `tar`, `adm-zip` | `Bun.Archive` | tarball create/extract |
| `json5`, `jsonc-parser`, `fast-xml-parser`, `@iarna/toml` | `Bun.JSON5` / `Bun.JSONC` / `Bun.JSONL` / `Bun.XML` / `Bun.TOML` | `Bun.TOML.stringify()` is new |
| `zlib` wrappers, `pako` | `CompressionStream` / `DecompressionStream` | web-standard; gzip, deflate, deflate-raw, brotli, zstd |
| `string-width`, `wrap-ansi`, `slice-ansi` | `Bun.stringWidth()`, `Bun.wrapAnsi()`, `Bun.sliceAnsi()` | CLI output formatting |
| `marked` + a renderer | `Bun.markdown` (`.html()` / `.react()` / `.render()`) | |
| `express` + `serve-static` for static files | `Bun.serve()` routes with `{ dir: "./public" }` | sendfile, range requests (206), conditional 304/412 built in |

**Do NOT swap Playwright for `Bun.WebView`.** It is real headless browser automation built into Bun, but Playwright still owns cross-browser coverage, the test runner, tracing, and the fixtures our E2E patterns are built on. `Bun.WebView` is the right tool for scripting/scraping side-tasks, not for the E2E suite.

**Test runner** — use the 1.4 flags in CI:

- `bun test --parallel` — test files across worker processes (per-worker `BUN_TEST_WORKER_ID`).
- `bun test --isolate` — fresh global per file; use when tests leak state, not by default (slower).
- `bun test --shard=M/N` — split across CI runners; pair with `--timings=<path>` for balanced shards.
- `bun test --changed` — only files affected by uncommitted changes; the fast local pre-commit loop. `--changed=main` for branch-aware diffs.
- Flaky externals: `{ retry: n }`; stress: `{ repeats: n }`; time control: `jest.useFakeTimers()` / `jest.setSystemTime()`.

**Package manager** — `bun audit fix` (upgrades vulnerable deps and installs) in the security loop, `bun pm licenses --json` for license review, `bun dedupe` when the lockfile bloats, `bun prune --production` for slim deploy images, `bun pm diff` to see what a version bump actually changed.

**Bundler** — `optimizeImports` for barrel-heavy packages, `--react-compiler` (stable, ~20x faster than the Babel plugin) on React builds, `--metafile-md` when investigating bundle size.

## Frontend defaults (when project has UI)

- **Framework**: React (current stable) + TypeScript `strict`
- **Bundler / dev**: Vite (current stable), run via `bunx --bun vite`
- **Aztec wallet**: `@aztec-labs/wallet-sdk` directly (framework-agnostic; 5.x and older publish under `@aztec/*`)
- **Server state**: TanStack Query — handles API fetch/cache/refetch/invalidate/mutations. *Note:* TanStack ecosystem was hit by a May 11, 2026 npm supply-chain attack; `@tanstack/query` itself was clean, and the 7-day min-age (`references/scaffold.md`, step 3) catches such attacks regardless. Smaller-surface alternative: SWR (Vercel).
- **Client state (global)**: Jotai — atomic state, fine-grained subscriptions
- **Client state (medium scope)**: Context + Reducer with a `createReducerHook` factory
- **Visual catalog**: Storybook
- **CSS / styling**: Tailwind v4 + `@tailwindcss/vite` + `tailwind-variants` + `tailwind-merge` + `clsx`; **shadcn/ui** for accessible primitives (Dialog, DropdownMenu, Command, Sonner, Form, Sheet, Popover). Panda CSS + Park UI was considered as the type-safety-purist alternative but rejected pragmatically for ecosystem reasons.
- **Add only when needed**: wagmi v2 + viem (L1 work), Next.js (real SSR needs)

## Effect 4 (optional; strong for long-running services)

[Effect](https://effect.website) 4.x (`effect`, stable since 2026-10-01, bug fixes to 2029-09) gives TypeScript typed errors, retries, timeouts, structured concurrency, resource cleanup and dependency injection. It is never a default dependency. Suggest it when the work matches, and let the owner decide.

**Suggest it for:**
- A new service with several concurrent loops: an indexer, relayer, poller or queue worker. `Stream`, `Schedule` (retry, backoff), `Scope` (clean shutdown) and `Layer` (swappable dependencies) replace code that is otherwise hand-made and drifts.
- Time-dependent logic that must be tested: `@effect/vitest` with `TestClock` runs backoff, polling and timeouts deterministically, without fake timers.
- An existing codebase full of hand-made timeout, retry and sleep helpers, or polls with no deadline: pilot it in ONE service, measure the bundle and the test change, then decide.

**Skip it for:** UI components (React, Vue), content scripts, thin hono APIs, a single cron Worker. It also adds little around promise APIs that cannot be cancelled: interrupting an Effect does not stop Aztec's `pxe.proveTx`.

**When it is used:**
- **Write v4 only.** Models default to v3 names (`Context.Tag` is now `Context.Service`, `FiberRef` is now `Context.Reference`, the `catch*` family was renamed). Read the v4 docs and migration guide first, and review agent output for v3 idioms.
- **Pin exact versions.** In 4.0.1, `Schema` and the `effect/http`, `sql`, `rpc`, `cluster`, `workflow`, `ai` and `cli` modules carry `@stability unstable` tags and may change in minors. Core `effect` has zero runtime dependencies; the 7-day min-age applies as usual.
- **Adopt at the edges.** `Effect.tryPromise` around promise APIs, with one mapper to tagged errors; `Effect.runPromise` at handler boundaries; core logic stays in plain functions, so backing out stays cheap.
- **Keep one schema system per boundary.** Where a dependency ships its own schemas (Aztec ships zod 4), validate with those; use Effect `Schema` only for your own types.
- **Platform:** `@effect/platform-bun`, `@effect/sql-sqlite-bun`, `@effect/vitest`, `@effect/opentelemetry`. On Cloudflare, `effect-cf` (third-party, young) wraps Workers, Durable Objects, D1 and Workflows; pin it. In an MV3 service worker, no fiber outlives the worker: keep state in storage and periodic work on `chrome.alarms`.

## Dependency Management

- Run **ncu** periodically (when starting a new project, or as a dedicated dependency-update task) — NOT per feature branch
- `bunx npm-check-updates -u` to update, then `bun install`, then run full test suite to catch breakage
- Dependency updates should be their own PRs, separate from feature work

---

## Adversarial / safety considerations

For non-trivial work, the `blueprint` skill requires a "Security & Adversarial Considerations" section in every plan, drawing from the personal CLAUDE.md "Security & Adversarial mindset" checklist (threat model, least privilege, cryptography, input validation, supply chain, domain-specific risks).

This skill's scaffolding already enforces part of that checklist: 7-day npm min-age, frozen lockfile, trusted publisher + provenance, OIDC, least-privilege Actions tokens, scoped IAM. Apply the rest per-plan.

**Every public repository I own takes pull requests from collaborators only.** A stranger's pull request is untrusted code and text that CI and agents would process. `gh repo create` cannot set this, so run the command as soon as a repository is created public or made public, and when you configure an existing public one:

```bash
gh api -X PATCH "repos/<owner>/<name>" -f pull_request_creation_policy=collaborators_only --jq .pull_request_creation_policy   # must print collaborators_only
```

Anyone can still read and comment on pull requests, and open issues. Dependabot still opens its own (GitHub, 2026-02). Users report the same of release-please and a GitHub App (2026-12); GitHub does not document it, so check that the next release PR opens.
