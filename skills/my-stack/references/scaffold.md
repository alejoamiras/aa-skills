## Project Structure (Monorepo)

```
├── packages/
│   ├── <package-a>/
│   │   ├── src/
│   │   │   ├── *.ts
│   │   │   └── *.test.ts            # Unit tests colocated
│   │   ├── e2e/                      # E2E tests
│   │   └── package.json
│   └── <package-b>/
├── wrangler.jsonc                    # Cloudflare config (web-only projects — this IS the infra)
├── infra/tofu/                       # OpenTofu IaC (ONLY once real infra exists — see Infrastructure)
├── implementations-plan/             # Committed plan artifacts
│   ├── index.md                      # ACTIVE plans only
│   ├── lessons.md                    # Curated gotchas (~8 KiB budget, pruned on every promotion)
│   ├── .gitignore                    # Transcripts, drafts, eli5.html — never committed
│   ├── .ignore                       # /archive/ — committed, out of default rg traversal
│   ├── <plan-name>/
│   │   ├── plan.md
│   │   └── lessons/
│   │       └── phase-N.md
│   └── archive/<closed-plan>/
├── docs/
│   ├── roadmap.md                    # Phases, decisions, backlog
│   └── ci-pipeline.md                # CI/CD reference
├── scripts/run/                      # Run isolation (parallel-safe local services)
│   ├── registry.ts                   # Shared ~/.agents port registry + allocator
│   ├── resolve-ports.ts              # Claims ports per service from the registry
│   └── agent.sh                      # Per-worktree runner
├── .github/workflows/
├── CLAUDE.md                         # Project instructions
├── biome.json
├── bunfig.toml                       # Supply-chain settings (min-age etc.)
├── commitlint.config.ts
├── .husky/
└── package.json                      # Root workspace config
```

For single-package repos, flatten (no `packages/` dir) but keep all other conventions.

## Scaffolding a New Repo

### 1. Initialize

```bash
mkdir <project-name> && cd <project-name>
git init
printf '[install]\nminimumReleaseAge = 604800\n' > bunfig.toml   # before anything installs; step 3 completes it
bun init -y
bunx npm-check-updates -u --cooldown 7   # the newest versions the age gate lets in
bun install
```

### 2. Monorepo structure (if multi-package)

```bash
mkdir -p packages/<pkg>/src
```

Root `package.json`:

```json
{
  "workspaces": ["packages/*"]
}
```

### 3. Supply-chain hardening (do this BEFORE installing prod deps)

Complete `bunfig.toml`:

```toml
[install]
minimumReleaseAge = 604800        # 7 days — blocks fresh npm publishes (supply-chain protection)
# minimumReleaseAgeExcludes = ["@org/internal-pkg"]  # CVE bypass: add here, install, follow-up PR removes
linker = "isolated"               # 1.4 global virtual store: symlink dedup, no phantom deps. Opt-in, so set it explicitly

[install.lockfile]
frozen = false                    # local dev allows lockfile updates
```

The isolated linker also kills phantom dependencies (a package can only import what it declares), which is worth more than the install speedup on a monorepo. If a stubborn dep breaks under symlinks, drop `linker` for that repo and note why.

In CI workflows, use `bun install --frozen-lockfile` (or `bun ci`) so any un-committed dependency change fails the pipeline.

Commit `bun.lock`.

`bun audit` can fail on a transitive package whose fixed version is younger than the minimum age. `bun audit fix` installs it past the gate, and frozen installs accept the lockfile afterwards. That is a deliberate bypass: name the advisory, the package, its version and its age in the commit message, and never lower the age.

### 4. Biome (lint + format — replaces ESLint + Prettier)

```bash
bun add -d @biomejs/biome
bunx biome init
```

In `biome.json`, enable `noExplicitAny` as error, plus the complexity budgets:

```json
{
  "linter": {
    "rules": {
      "suspicious": {
        "noExplicitAny": "error"
      },
      "complexity": {
        "noExcessiveCognitiveComplexity": { "level": "error", "options": { "maxAllowedComplexity": 15 } },
        "noExcessiveLinesPerFunction": {
          "level": "error",
          "options": { "maxLines": 80, "skipBlankLines": true, "skipIifes": false }
        },
        "noExcessiveNestedTestSuites": "error"
      }
    }
  },
  "overrides": [
    {
      "includes": ["**/*.test.*", "**/*.spec.*", "**/tests/**", "**/e2e/**"],
      "linter": { "rules": { "complexity": { "noExcessiveLinesPerFunction": "off" } } }
    }
  ]
}
```

#### Complexity budgets — why these three, at these ceilings

LLM-generated code trends verbose and over-branched; error-severity budgets in the local lint loop are the counterweight — an agent hits the ceiling *while writing* and refactors, instead of an audit finding slop after merge. Warnings shape nothing (agent loops react to failures).

- **Cognitive complexity 15** (Sonar's S3776 spec + default, Biome's default): the understandability metric — charges nesting pyramids, forgives flat `switch`/`&&`-run dispatch. Applies everywhere, tests included (complex test logic is a real smell).
- **80 non-blank lines per production function**: length is the *most* documented LLM-slop signature (more than branching). `skipBlankLines: true` is anti-gaming — counting blanks would reward deleting whitespace instead of shortening. Tests are exempt (declarative bodies are legitimately long); adjust the override globs to the repo's test taxonomy.
- **`noExcessiveNestedTestSuites`** (depth 5): free guard against describe-pyramids.

Deliberately NOT added: a cyclomatic gate (near-total overlap with cognitive — it measures testability, over-charges readable dispatch, and needs a second linter), max-params (API-shape churn), Maintainability Index (unexplained 1994 coefficients, no maintained JS tooling), dashboards/SonarQube (slower than the edit loop).

Also state the budgets in the project's CLAUDE.md — the cheapest enforcement ring is the agent never exceeding them in the first draft:

> Complexity budgets: cognitive ≤ 15 everywhere; ≤ 80 non-blank lines per production function. Never suppress complexity rules in new code.

**Retrofitting an existing repo** (greenfield needs none of this): don't weaken the ceilings and don't fix everything up front — generate function-scoped `// biome-ignore lint/complexity/<rule>: baseline YYYY-MM (score N) — refactor when touched` directives from `biome lint --reporter=json` output for current offenders, plus a checked-in shrink-only manifest (per-rule × per-file directive counts + the pinned Biome version) enforced by a small test: counts may only decrease, and a Biome version bump forces deliberate regeneration (implementations drift — scores are not portable across tools or versions). New code is gated at full strictness from day one; the backlog burns down when touched.

### 5. Commit hygiene

```bash
bun add -d husky lint-staged @commitlint/cli @commitlint/config-conventional
bunx husky init
```

`package.json`:

```json
{
  "lint-staged": {
    "*.{ts,tsx,js,jsx}": ["biome check --write"],
    "*.sh": ["shellcheck"],
    ".github/workflows/*.yml": ["actionlint"],
    "**/package.json": ["sort-package-json"],
    "infra/tofu/*.tf": ["tofu fmt"]
  }
}
```

`commitlint.config.ts`:

```ts
export default { extends: ['@commitlint/config-conventional'] };
```

Hooks:

```bash
echo "bunx commitlint --edit \$1" > .husky/commit-msg
echo "gitleaks git --pre-commit --staged --redact --no-banner" > .husky/pre-commit
echo "bunx lint-staged" >> .husky/pre-commit
```

GitHub's squash appends ` (#123)` to the PR title and commitlint caps a header at 100 characters, so keep PR titles to 93.

### 6. Shell & workflow linting

```bash
brew install shellcheck actionlint gitleaks     # macOS; use apt/dnf/etc. otherwise
bun add -d sort-package-json
```

### 7. Testing

**Backend / SDK / pure TS — `bun:test`** (built-in, zero config):

```bash
# Tests run via `bun test`. Colocate as *.test.ts next to source.
```

`bun test` exits 1 when it finds no test, so the first gate needs one test that asserts a real behavior.

**React component tests — Vitest** (when Vite is the bundler):

```bash
bun add -d vitest @vitest/ui jsdom @testing-library/react @testing-library/jest-dom @testing-library/user-event
```

`vitest.config.ts`:

```ts
import { defineConfig } from 'vitest/config';
import react from '@vitejs/plugin-react';

export default defineConfig({
  plugins: [react()],
  test: {
    environment: 'jsdom',
    setupFiles: ['./tests/setup.ts'],
  },
});
```

`tests/setup.ts`:

```ts
import '@testing-library/jest-dom/vitest';
```

**Pure-Bun React alternative — `bun:test` + happy-dom + RTL** (for intentionally Bun-pure projects):

```bash
bun add -d happy-dom @happy-dom/global-registrator @testing-library/react
```

`tests/dom-setup.ts`:

```ts
import { GlobalRegistrator } from "@happy-dom/global-registrator";
GlobalRegistrator.register();
```

`bunfig.toml`:

```toml
[test]
preload = "./tests/dom-setup.ts"
```

**Important:** the setup file MUST NOT import `@testing-library/react` — preload files run sequentially; DOM globals need to be on `globalThis` before RTL evaluates.

**E2E — Playwright**:

```bash
bun add -d @playwright/test
bunx playwright install
```

**Test structure convention** — group by subject, nest by variant:

```ts
describe("ProverClient", () => {
  describe("Local", () => { /* ... */ });
  describe("Remote", () => { /* ... */ });
  describe.skipIf(!process.env.AZTEC_NETWORK)("Network", () => { /* ... */ });
});
```

Pair an assertion that something never happens with a control where it does: alone, it also passes when the probe is broken.

Extract shared logic (e.g. `deploySchnorrAccount()`) into in-file helpers. Promote to a shared file only when reused across files.

### 8. Run isolation (parallel-safe local services & tests)

This step's rules and canonical code templates are in `references/run-isolation.md`: read it before you start any local service, and before you add or change one, a test runner or an E2E setup.

### 9. Frontend (when project has UI)

```bash
bun create vite@latest .              # pick React + TypeScript
bun add @aztec-labs/wallet-sdk @tanstack/react-query jotai
bun add -d @vitejs/plugin-react vitest @testing-library/react @testing-library/jest-dom @testing-library/user-event jsdom
```

#### CSS / styling — Tailwind v4 + shadcn/ui

```bash
# Tailwind v4 (Oxide engine, CSS-first config)
bun add -d tailwindcss @tailwindcss/vite
bun add tailwind-variants tailwind-merge clsx
```

`src/index.css` (CSS-first config — no `tailwind.config.js`):

```css
@import "tailwindcss";

@theme {
  --color-brand-500: oklch(0.72 0.18 250);
  --color-brand-600: oklch(0.62 0.20 250);
  /* design tokens go here as CSS variables */
}
```

`vite.config.ts`:

```ts
import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
import tailwindcss from '@tailwindcss/vite';

export default defineConfig({
  plugins: [react(), tailwindcss()],
});
```

**shadcn/ui** (copy-paste accessible primitives):

```bash
bunx shadcn@latest init                # one-time setup; picks Base UI or Radix
bunx shadcn@latest add button dialog dropdown-menu command sonner form input
```

**Typed component variants** with `tailwind-variants`:

```ts
import { tv, type VariantProps } from 'tailwind-variants';

const button = tv({
  base: 'inline-flex items-center justify-center rounded-md text-sm font-medium',
  variants: {
    variant: {
      primary: 'bg-brand-500 text-white hover:bg-brand-600',
      ghost: 'hover:bg-neutral-100',
    },
    size: { sm: 'h-8 px-3', md: 'h-10 px-4' },
  },
  defaultVariants: { variant: 'primary', size: 'md' },
});

type ButtonProps = VariantProps<typeof button> & React.ButtonHTMLAttributes<HTMLButtonElement>;
```

**Storybook (component catalog)**:

```bash
bunx storybook@latest init
```

**Discipline**: define design tokens in one `@theme` block — `bg-brand-500`, not raw hex. If you write the same 3+ utility classes twice, promote to a `tv()` variant in `src/components/ui/`.

### 10. Root scripts

`package.json`:

```json
{
  "scripts": {
    "lint": "biome check . && sort-package-json --check **/package.json",
    "lint:fix": "biome check --write . && sort-package-json **/package.json",
    "lint:shell": "shellcheck **/*.sh",
    "lint:actions": "actionlint",
    "test": "bun run lint && bun test",
    "test:components": "vitest run",
    "test:e2e": "playwright test",
    "e2e:agent": "scripts/run/agent.sh"
  }
}
```

Add `lint:tofu` only on Tier 3 projects (see Infrastructure):

```json
{ "lint:tofu": "cd infra/tofu && tofu fmt -check -diff && tofu validate" }
```

### 11. Project docs

```bash
mkdir -p docs implementations-plan/archive
touch implementations-plan/index.md        # ACTIVE plans only, one line each
touch implementations-plan/lessons.md      # Curated gotchas promoted out of closed plans
touch implementations-plan/archive/index.md

# Transcripts, competing drafts and the ELI5 fallback: written locally, never committed.
# `plan-*.md` never matches `plan.md`. Patterns are unanchored on purpose so they also
# catch nested sub-plans and research/ drafts; `!**/lessons/**` protects the debugging logs.
cat > implementations-plan/.gitignore <<'EOF'
audit-*.md
plan-*.md
_*.md
eli5.html
!**/lessons/**
EOF

# Closed plans stay committed but leave the DEFAULT search path: ripgrep honours
# `.ignore` for tracked files, and both harnesses reach for ripgrep. An explicit path
# (`rg <pattern> implementations-plan/archive`), `--no-ignore` and `git grep` all still
# see it. Leading slash anchors to this one dir, not every descendant named `archive`.
# NEVER ignore the whole folder — active plans must stay findable.
echo '/archive/' > implementations-plan/.ignore

# Collapse plan diffs in GitHub review, but keep the curated layer reviewable.
cat >> .gitattributes <<'EOF'
implementations-plan/** linguist-generated=true
implementations-plan/lessons.md -linguist-generated
EOF
```

**This snippet is for a fresh repo.** On an existing one it would clobber files and duplicate attribute lines: append only the rules that are missing, and treat it as a migration. `.gitignore` never untracks what is already committed, so inventory the half-state with `git ls-files -ci --exclude-standard -- implementations-plan`, `git rm --cached` the intended artifacts, and re-run until it returns nothing.

Why plans stay in git at all: the lessons logs are what stop a future run repeating a dead end, and a plan committed with its code keeps provenance (`git log -- <file>` leads to the plan that changed it). What they must not do is pollute search or masquerade as live instructions — hence the archive, the two ignore files, and the Outcome block every closed plan carries. Open work never gets a file here: it lives in GitHub issues, or a private draft security advisory for a suspected exploitable weakness. Full discipline, including the close-out that promotes lessons and files open work before archiving and the size budget that stops `lessons.md` rotting into the same problem, lives in the `blueprint` skill and the personal `AGENTS.md`.

`linguist-generated=true` does two things: collapses the diff in GitHub review AND drops the files from the repo's language statistics. `linguist-documentation=true` only does the latter — it does **not** collapse diffs, so it is not a substitute here. Use neither for `docs/`, which should stay visible in review. Add no `merge=union` for the index or the lessons file: git honours it locally and GitHub ignores it, so the pull request still conflicts. Keep both sides' lines by hand.

Create `CLAUDE.md` at repo root describing:
- Current state (packages, architecture)
- Quick start commands
- Project-specific conventions (deviations from personal CLAUDE.md)
- Validation commands

Create `docs/roadmap.md` for tracking phases, decisions, and backlog.

### 12. Infrastructure — pick the tier, don't default to IaC

IaC is not a starter-kit checkbox. OpenTofu means state files, backends, locking, drift, plan/apply review, and a permanent maintenance surface. Most projects never earn it. Pick by what the thing actually is:

**Tier 1 — it's a web thing (default).** Static site, SPA, landing page, docs, an API that fits an edge function: **a Cloudflare Worker with static assets, configured by `wrangler.jsonc`, deployed from CI**. That file *is* the infrastructure definition (routes, bindings, KV/R2/D1, env vars) — version-controlled, reviewable, no state backend. **No `infra/tofu/` at all.** Skip to the CI section (`references/ci.md`). Use the Cloudflare skills for anything beyond a plain deploy.

**Workers, not Pages.** Cloudflare's own guidance on the Pages docs: *"Workers supports most Pages use cases and offers a broader feature set. It is Cloudflare's primary platform for building applications. Start new projects with Workers."* Pages is not deprecated and existing Pages projects can stay put, but new ones start on Workers — which also gets the newer platform features, and versioned preview URLs (`references/ci.md`) rather than Pages' branch deploys.

A static-only site needs no Worker code at all — omit `main` and the assets are served directly:

```jsonc
{
  "$schema": "./node_modules/wrangler/config-schema.json",
  "name": "my-app",
  "compatibility_date": "2026-09-16",
  "assets": {
    "directory": "./dist",
    // SPA routing: serve index.html instead of 404 so client-side routes resolve.
    // Use "404-page" for a static site with a real 404.html.
    "not_found_handling": "single-page-application"
  }
}
```

Add `main` plus `"binding": "ASSETS"` only when you need code in front of the assets (an API route, auth, headers) — the binding lets the Worker serve them via `env.ASSETS.fetch(request)`, and `run_worker_first` takes the route patterns that must hit the Worker before the asset lookup.

**Tier 2 — managed platform.** Needs a long-running server, a real database, or a container: Railway / Fly / Vercel with a committed config file. Still no OpenTofu; the platform's config is the source of truth. Deployment stays CI-driven and reviewable.

**Tier 3 — real cloud infrastructure.** EC2/VPC/IAM/RDS, multi-environment, anything with security groups or where a click-op is unrecoverable: **now** OpenTofu is correct, because at this point untracked infra IS the risk.

```bash
mkdir -p infra/tofu
```

- Remote state in S3 with locking; one state per environment
- `tofu fmt` + `tofu validate` in lint-staged + CI
- OIDC for AWS credentials in CI, never static keys (see `references/ci.md`)
- `tofu plan` on PRs, `apply` gated on an environment approval

**Moving up a tier is a decision, not a drift.** If a Tier 1 project sprouts a VPS, that's a plan-worthy change (blueprint it) — retrofitting IaC over hand-clicked resources is the expensive path.

### 13. On GitHub

The owner settles the name, the visibility (private first) and the public description. Before the repository is created:

1. `gh auth status` lists the scopes `repo` and `workflow` (pushing `.github/workflows/` needs the second). The owner adds a missing one: `gh auth refresh -h github.com -s repo,workflow`.
2. The secret scan is in (`references/ci.md`) and the local gates are green.
3. The scaffold's paths are staged by name, never `git add -A`, in one signed commit.
4. `gitleaks dir . --redact --no-banner` and `gitleaks git --redact --no-banner` find nothing.

```bash
gh repo create <owner>/<name> --<visibility> --description "<description>" --source . --remote origin
# public: restrict pull requests here, before anything is pushed (below)
git ls-remote origin                   # origin takes gh's git_protocol; plain git must be able to read it
git push -u origin HEAD
```

**Public repository: collaborator-only pull requests.** Before that push, or as soon as a private repository turns public, run the command in [`SKILL.md`](../SKILL.md) § Adversarial / safety considerations.

Once the gates have run green, require their checks with a ruleset (`references/releases.md`).
