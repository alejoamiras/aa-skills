## CI/CD Conventions

### GitHub Actions

- **Per-package workflows** with gate jobs (one workflow per package in a monorepo)
- **Reusable workflows** prefixed with `_` (e.g., `_build-base.yml`, `_publish.yml`)
- **Always lint workflows** with actionlint locally before pushing
- **Change detection**: only run package workflows when relevant files change
- **`bun audit`** as a CI step. Default behavior fails on vulnerabilities; if blocking is too noisy, use `continue-on-error: true` and surface findings in the step summary:

```yaml
- name: bun audit
  run: bun audit
  continue-on-error: true            # advisory; remove to make blocking
```

### Workflow file naming

| Type | Pattern | Examples |
|---|---|---|
| Per-package PR gate | `<package>.yml` | `accelerator.yml`, `sdk.yml`, `app.yml` |
| Reusable workflows | `_<thing>.yml` | `_e2e.yml`, `_publish-sdk.yml`, `_aztec-update.yml` |
| Deploy | `deploy-*.yml` | `deploy-landing.yml` |
| Publish | `publish-*.yml` | `publish-testnet.yml`, `publish-nightlies.yml` |
| Release | `release.yml`; `release-<target>.yml` when there are several | `release.yml`, `release-accelerator.yml` |
| Backport | `backport-*.yml` | `backport-nightlies.yml` |
| Automation (upstream-tracking) | `<upstream>-*.yml` | `aztec-nightlies.yml`, `aztec-stable.yml` |
| Standalone lint | `actionlint.yml` | `actionlint.yml` |

Reusable composite actions live in `.github/actions/<name>/action.yml`.

### Per-package PR gate template

Every per-package workflow starts with a `changes` job that gates the rest of the pipeline on path-filtered file changes. Manual `workflow_dispatch` always bypasses the filter so you can force-run from the Actions UI.

```yaml
name: <Package>

on:
  workflow_dispatch:
  pull_request: # no branches: filter: a stacked PR targets its parent branch, not main

jobs:
  changes:
    name: Detect changes
    runs-on: ubuntu-latest
    timeout-minutes: 2
    outputs:
      relevant: ${{ steps.override.outputs.relevant || steps.filter.outputs.relevant }}
    steps:
      - uses: actions/checkout@v6
      - uses: dorny/paths-filter@v4
        id: filter
        with:
          filters: |
            relevant:
              - 'packages/<package>/**'
              - '!packages/<package>/**/*.md'
              - 'packages/<dependent-package>/src/**'
              - 'biome.json'
              - 'package.json'
              - 'bun.lock'
              - '.github/workflows/<package>.yml'
              - '.github/workflows/_<reusable>.yml'
              - '.github/actions/**'
      - name: Override for manual dispatch
        if: github.event_name == 'workflow_dispatch'
        id: override
        run: echo "relevant=true" >> "$GITHUB_OUTPUT"

  test:
    name: Test
    needs: changes
    if: needs.changes.outputs.relevant == 'true'
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v6
      - uses: ./.github/actions/setup-<package>
      - run: bun run --cwd packages/<package> test
```

### Secret scan

`gitleaks.yml`, beside the pre-commit hook, which `--no-verify` skips. It runs the binary, not `gitleaks/gitleaks-action`: on a pull request v2 of the action scans up to the last commit on the API's first page, so it misses every commit after the 30th, and it needs a license in a repository an organization owns.

```yaml
name: gitleaks
on:
  workflow_dispatch:
  push:
    branches: [main]                 # [dev, main] in the promote shape
  pull_request:
permissions:
  contents: read
jobs:
  scan:
    runs-on: ubuntu-latest
    timeout-minutes: 5
    steps:
      - uses: actions/checkout@v6
        with:
          fetch-depth: 0
      - name: Fetch gitleaks, checked against its published checksum
        env:
          VERSION: 8.24.3
          SHA256: 9991e0b2903da4c8f6122b5c3186448b927a5da4deef1fe45271c3793f4ee29c
        run: |
          curl -fsSL -o "$RUNNER_TEMP/gitleaks.tgz" "https://github.com/gitleaks/gitleaks/releases/download/v$VERSION/gitleaks_${VERSION}_linux_x64.tar.gz"
          echo "$SHA256  $RUNNER_TEMP/gitleaks.tgz" | sha256sum -c -
          tar -xzf "$RUNNER_TEMP/gitleaks.tgz" -C "$RUNNER_TEMP" gitleaks
      # all of HEAD's history: a commit range is invalid on a branch's first push. git log shows no merge's diff unless asked
      - run: '"$RUNNER_TEMP/gitleaks" git --redact --no-banner --log-opts="--diff-merges=first-parent HEAD"'
```

### Reusable workflow template

```yaml
name: _<Thing> (reusable)

on:
  workflow_call:
    inputs:
      ref:
        description: Git ref to checkout
        required: false
        type: string
        default: ""
      target_url:
        description: Target service URL (e.g. an Aztec node)
        required: false
        type: string
        default: "http://localhost:8080"
      build_extras:
        description: Optional flag to build supplementary artifacts
        required: false
        type: boolean
        default: false
    secrets:
      SOME_SECRET:
        required: false

jobs:
  do-the-thing:
    runs-on: ubuntu-latest
    timeout-minutes: 45
    steps:
      - uses: actions/checkout@v6
        with:
          ref: ${{ inputs.ref || github.ref }}
      - uses: ./.github/actions/setup-<thing>
      - name: Run
        env:
          TARGET_URL: ${{ inputs.target_url }}
          SOME_SECRET: ${{ secrets.SOME_SECRET }}
        run: bun run e2e:<thing>
```

Call from a per-package workflow:

```yaml
e2e:
  needs: changes
  if: needs.changes.outputs.relevant == 'true'
  uses: ./.github/workflows/_<thing>.yml
  with:
    target_url: http://localhost:8080
    build_extras: true
  secrets: inherit
```

### Path-filter discipline

A per-package workflow's `paths-filter` block should include:

- **Own source tree**: `packages/<pkg>/**`
- **Doc exclusions**: `!packages/<pkg>/**/*.md` so doc-only changes don't trigger the gate
- **Upstream-dep source paths**: `packages/<dep>/src/**` so a change in a dependency re-runs this gate
- **Shared lint/format config**: `biome.json`, `package.json`, `bun.lock`
- **The workflow file itself**: `.github/workflows/<package>.yml` (so workflow tweaks trigger validation)
- **Any reusable workflows it calls**: `.github/workflows/_<reusable>.yml`
- **Shared composite actions**: `.github/actions/**`

If a path filter starts gating things you don't expect (over- or under-triggering), check this list before adjusting the job logic.

### NPM Publishing: Trusted Publisher

Use GitHub Actions OIDC with npm trusted publisher — **no npm tokens stored as secrets** wherever the package is eligible.

1. Configure trusted publisher in npm registry settings (link GitHub repo + workflow)
2. Use `provenance: true` in the publish step
3. No `NPM_TOKEN` secret needed

```yaml
- uses: actions/setup-node@v4
  with:
    registry-url: 'https://registry.npmjs.org'
- run: npm publish --provenance --access public
  # OIDC handles auth — no NODE_AUTH_TOKEN needed
```

If the package isn't eligible for trusted publishing, fall back to `NPM_TOKEN` — that's the documented escape hatch. The publish job may still need npm/Node tooling even in a Bun-first repo; trusted publishing is npm-side.

### OIDC Everywhere

**Always use OIDC when available** instead of long-lived credentials:

- **AWS**: `aws-actions/configure-aws-credentials` with OIDC role
- **npm**: Trusted publisher (OIDC-based)
- **Vercel / cloud providers**: OIDC where supported
- Never store long-lived access keys, tokens, or credentials as GitHub secrets when OIDC is an option

**When OIDC is not an option, try to remove the credential before settling for guarding it.** A provider that can pull from the repo itself (Cloudflare Workers Builds, below) needs no secret in GitHub at all, which beats any amount of scoping on a token that still has to live somewhere. Only once neither federation nor a pull model exists does a stored token become the answer — scoped to one account and one capability, given a TTL, and rotated.

### Least-privilege for GitHub Actions tokens

Default workflow `permissions:` to `contents: read`. Grant write scopes only on the specific job that needs it (and only the specific scope — e.g. `id-token: write` for OIDC, not blanket `write-all`).

### Cloudflare deploy in CI (Tier 1 — the common case)

**Default: connect the repo to Workers Builds, and keep no Cloudflare credential in GitHub at all.**

Cloudflare has no OIDC or workload-identity path for Workers deploys — an API token is a long-lived static credential, exactly what the OIDC-everywhere rule exists to avoid. Deploying from Actions means that token sits in repo secrets, reachable by every workflow and every future contributor with the right access. Letting Cloudflare pull the repo removes the credential instead of protecting it.

**Setup:** Workers & Pages → your Worker → Settings → Builds → Connect. Point it at the repo; the Worker `name` in the dashboard must match `name` in the Wrangler config or builds fail.

- **Production**: push to `main` builds and deploys.
- **PR previews**: non-production branches swap the deploy command for a preview deploy command (default `npx wrangler versions upload`), creating a preview version without promoting it.
- **GitHub Actions still runs `test`, `lint`, `typecheck` — and needs no Cloudflare secret to do it.** Deployment is the only step that ever wanted the token, and it has moved.

What actually moves to the dashboard is narrow: build command, root directory, preview deploy command. **The infrastructure stays committed** — Cloudflare's builder runs `wrangler deploy` against the repo, so routes, bindings, `vars` and asset config are still `wrangler.jsonc`, still reviewed as a diff. Three low-churn build fields is the whole price.

**Take the Actions path instead when:**
- the project uses **Durable Objects or Containers** — preview URLs are not generated for those, so dashboard-driven PR previews simply do not exist; or
- the build command genuinely needs review (an unusual multi-step build), and you accept holding the token.

If you do hold a token: scope it to **Workers Scripts:Edit on the one account**, never a global key, set a TTL, and rotate on schedule.

<details>
<summary>Fallback: deploy from GitHub Actions</summary>

`wrangler versions upload` publishes a version and returns its URL without touching production; `wrangler deploy` is what promotes. `--preview-alias` gives the PR a stable URL instead of a new hash per push.

```yaml
# .github/workflows/app.yml (excerpt — gate on `changes` as usual)
permissions:
  contents: read

jobs:
  preview:
    # Forks cannot read secrets; skip rather than fail the PR.
    if: github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name == github.repository
    runs-on: ubuntu-latest
    permissions:
      contents: read
      pull-requests: write        # solely to post the preview link
    steps:
      - uses: actions/checkout@v5
      - uses: oven-sh/setup-bun@v2
      - run: bun install --frozen-lockfile
      - run: bun run build
      - id: preview
        uses: cloudflare/wrangler-action@v4
        with:
          apiToken: ${{ secrets.CLOUDFLARE_API_TOKEN }}
          accountId: ${{ secrets.CLOUDFLARE_ACCOUNT_ID }}
          command: versions upload --preview-alias pr-${{ github.event.number }}
      # gh is preinstalled on runners — one less third-party action in the supply chain.
      # Folded scalar: the body contains ": ", which breaks an unquoted run:.
      - run: >-
          gh pr comment "$PR" --edit-last --create-if-none
          --body "Preview: $URL"
        env:
          GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}
          PR: ${{ github.event.number }}
          URL: ${{ steps.preview.outputs.deployment-url }}

  deploy:
    if: github.ref == 'refs/heads/main'
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v5
      - uses: oven-sh/setup-bun@v2
      - run: bun install --frozen-lockfile
      - run: bun run build
      - uses: cloudflare/wrangler-action@v4
        with:
          apiToken: ${{ secrets.CLOUDFLARE_API_TOKEN }}
          accountId: ${{ secrets.CLOUDFLARE_ACCOUNT_ID }}
          command: deploy
```


Preview URLs are on by default (`preview_urls` follows `workers_dev`); set `"preview_urls": false` in `wrangler.jsonc` for a Worker that must not be publicly reachable pre-merge.

</details>

- `wrangler.jsonc` is reviewed like code — a binding or route change is a diff, not a console click

**What lives in `wrangler.jsonc`, and what must not.** Routes, bindings (KV/R2/D1/DO/queues), `compatibility_date`, `vars`, asset config: all committed, all reviewed as a diff. **Secrets never go in it** — it is a tracked file. Use `wrangler secret put` (or the dashboard) so the value lives in Cloudflare and only its *name* appears in code. `vars` is for non-sensitive config; the moment a value would hurt if it leaked, it is a secret.

### OpenTofu in CI (Tier 3 only)

- `tofu plan` in CI for PRs (read-only preview)
- `tofu apply` on merge to main (or manual trigger)
- State stored remotely in S3
- OIDC for AWS credentials
