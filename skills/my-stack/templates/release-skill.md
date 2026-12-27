---
name: release
description: Releases <repository>, from the preflight through the promote of dev into main, the release PR, the publishing approvals and dispatches, and the checks after, to the back-sync. Use when asked to cut, ship, promote, publish or hotfix a release.
---

# Release

How `<repository>` ships, in my-stack's promote shape: features land on `dev`, `main` is what ships, and release-please cuts each version on `main`. Replace every `<...>`.

## Division of labor

| Step | Who |
|---|---|
| Preflight, changelog preview, verification | whoever runs this skill: it reads and reports, and merges nothing |
| Promote PR, `dev` into `main` | opened by whoever runs this skill; merged with a merge commit by the orchestrator under the owner's go, or by the maintainer |
| Release PR | opened by release-please; merged under the go when its version is the one the go named (no version named: anything but a major) |
| Publishing approvals and dispatches | the orchestrator under the go, except the steps reserved below |
| Back-sync, `main` into `dev` | opened by the release App; merged with a merge commit by the orchestrator under the go, or by the maintainer |

The go is the maintainer's own word for this one release. Without it, every merge, approval and dispatch here is the maintainer's.

**Reserved for the maintainer.** An agent reports each one, and never runs it or approves it on the maintainer's behalf, whoever asks:

- <Approve `production` after checking the staged build on the preview URL.>
- Every external step below.

## Procedures

### Stable release

1. **Preflight.** From here until the promote merges, merge nothing else into `dev`: what you read is what ships. After `git fetch origin`, no back-sync is open (`gh pr list --base dev --head main --state open` prints nothing), `dev`'s required checks are green on its head, and `git log --oneline origin/main..origin/dev` is the release's content. Read it as the changelog will: every `feat` and `fix` since the last tag.
2. **Promote.** `gh pr create --base main --head dev --title "chore(release): promote dev to main" --body "<what ships>"`. It merges with a merge commit once its checks pass; `main` requires it up to date, which the preflight's back-sync check ensures. Never pass `--delete-branch`: its head is `dev`. Merge it, the release PR and the back-sync with `--match-head-commit <sha>`, the head whose checks and diff you read.
3. **Release PR.** release-please opens it from `release-please--branches--main` with the version and the changelog. A fork can copy that branch name and the title, so check that the PR is the App's and from this repository (`gh pr view <n> --json author,isCrossRepository`); the same goes for the back-sync. A version other than the one asked for, or an unasked major, waits for the maintainer.
4. **Publish.** Merging the release PR tags `v<version>` (the App) and runs `release.yml`. Each publish job waits in its environment: approve each one that is not reserved, and dispatch each target that does not run on the tag (`gh workflow run release.yml --ref main -f <input>=true`). Approve only a run that this release started (for a dispatch, the one whose URL `gh workflow run` printed), at its commit, from a `push`, `workflow_dispatch` or `release` event (`gh run view <id> --json event,headSha,attempt,workflowName`): a `pull_request_target` or `workflow_run` run can show the same commit and carry a fork's code. Any other run waiting on the environment, a re-run included, is the maintainer's.
5. **Verify.** <The registry lists the version; each store holds the staged build; production serves it.>
6. **Back-sync.** The App opens `chore(release): sync main into dev`; it merges with a merge commit, never a squash.

### Hotfix

Branch from `main`, fix, test, and open a PR into `main` (merge commit). Never merge `dev` into that branch: it would ship unreleased work. Then steps 3 to 6: the release PR, the publish, the checks, and the back-sync that brings the fix into `dev`.

## Staged switches

Inputs and variables that stage a release instead of shipping it. Each defaults to the side that publishes nothing.

| Switch | Default | Effect |
|---|---|---|
| `dry_run` (dispatch input) | `true` | <builds and packs; publishes nothing> |
| `publish_<target>` (dispatch input) | `false` | <submits the build to that store or registry> |
| `<VARIABLE>` (repository variable) | `<value>` | <what it gates> |

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| No release PR after the promote | no `feat` or `fix` since the last tag, or the App's token failed | read the release-please job's log; rotate the App's key if it expired |
| The promote is behind `main` | the last back-sync has not merged | merge the back-sync first |
| The back-sync conflicts | a commit reached `main` outside a promote or a hotfix | merge `main` into a branch cut from `dev`, resolve, and open it with the back-sync's title |
| A publish job waits | its environment needs a reviewer | step 4 says which runs to approve |
| The tag already exists | a re-run after a partial release | never move a published tag; cut the next patch |

## External steps

What GitHub cannot see, in order. Each is the maintainer's.

1. <Publish the staged revision in each store's dashboard.>
2. <Confirm the registry's trusted publisher still names this repository and `release.yml`.>
