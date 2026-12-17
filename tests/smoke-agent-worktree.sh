#!/usr/bin/env bash
# Smoke test for bin/agent-worktree — throwaway repos + isolated AGENTS_DIR.
# Covers every subcommand plus hostile inputs (links, forged manifest rows, foreign branches). Runs anywhere:
# fixture commits skip signing; the real ~/.agents is never touched.
set -uo pipefail

AW="$(cd "$(dirname "${BASH_SOURCE[0]}")/../bin" && pwd)/agent-worktree"
S="$(mktemp -d)"
export AGENTS_DIR="$S/agents"
REPO="$S/fakerepo"
REPO2="$S/otherrepo"
FAIL=0

t() { local label="$1"; shift; if "$@" >/dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
# SMOKE_VERBOSE=1 prints why each expected failure failed: a refusal for the wrong reason still exits non-zero.
tn() { local label="$1" out; shift; if out="$("$@" 2>&1)"; then echo "FAIL  $label (expected failure)"; FAIL=1; else echo "ok    $label"; [ -z "${SMOKE_VERBOSE:-}" ] || echo "        ${out##*$'\n'}"; fi; }

mkrepo() { # mkrepo <dir>
  mkdir -p "$1" && cd "$1" || return 1
  git init -q -b main
  { echo "node_modules/"; echo ".env"; } > .gitignore
  echo ".env" > .worktreeinclude
  echo "SECRET=1" > .env
  echo "hi" > README.md
  git add README.md .gitignore .worktreeinclude
  git -c commit.gpgsign=false -c user.email=t@t -c user.name=t commit -qm init
}

mkrepo "$REPO"

# --- new ---
"$AW" new escrow-refund --no-start > "$S/new.out" 2>&1
t "new: exit 0" test $? -eq 0
t "new: worktree dir exists" test -d "$REPO/.claude/worktrees/escrow-refund"
t "new: on branch worktree-escrow-refund" test "$(git -C "$REPO/.claude/worktrees/escrow-refund" branch --show-current)" = "worktree-escrow-refund"
t "new: .env carried over" test -f "$REPO/.claude/worktrees/escrow-refund/.env"
t "new: manifest row exists" grep -q "^| escrow-refund |" "$AGENTS_DIR/workspaces.md"
t "new: exclude has worktrees" grep -qxF ".claude/worktrees/" "$REPO/.git/info/exclude"
t "new: git status clean in root" test -z "$(git -C "$REPO" status --porcelain)"
tn "new: duplicate slug refused" "$AW" new escrow-refund --no-start
tn "new: bad slug refused" "$AW" new "Bad Slug!" --no-start
tn "new: from-inside-worktree refused" env -C "$REPO/.claude/worktrees/escrow-refund" "$AW" new other --no-start

# --- new: symlinked .env is skipped ---
cd "$REPO" || exit 1
ln -s /etc/hosts .env.local 2>/dev/null
echo ".env.local" >> .gitignore && echo ".env.local" >> .worktreeinclude
git add .gitignore .worktreeinclude && git -c commit.gpgsign=false -c user.email=t@t -c user.name=t commit -qm inc
"$AW" new symlink-case --no-start > "$S/symlink.out" 2>&1
t "carry: symlinked file NOT copied" test ! -e "$REPO/.claude/worktrees/symlink-case/.env.local"
t "carry: regular .env still copied" test -f "$REPO/.claude/worktrees/symlink-case/.env"
"$AW" 'done' symlink-case --force >/dev/null 2>&1
"$AW" new nocarry-case --no-start --no-carry > "$S/nocarry.out" 2>&1
t "new --no-carry: exit 0, the worktree made and nothing carried" sh -c '[ "$0" -eq 0 ] && [ -f "$1/README.md" ] && [ ! -e "$1/.env" ] && ! grep -q "^carried:" "$2"' \
  "$?" "$REPO/.claude/worktrees/nocarry-case" "$S/nocarry.out"
"$AW" 'done' nocarry-case --force >/dev/null 2>&1

# --- unborn repo refused ---
mkdir -p "$S/unborn" && git -C "$S/unborn" init -q -b main
tn "new: unborn repo refused" env -C "$S/unborn" "$AW" new some-task --no-start

# --- status ---
cd "$REPO" || exit 1
"$AW" status escrow-refund "phase 2: wiring refunds" >/dev/null 2>&1
t "status: exit 0" test $? -eq 0
t "status: text landed" grep -q "phase 2: wiring refunds" "$AGENTS_DIR/workspaces.md"
tn "status: unknown slug dies" "$AW" status nope "x"
"$AW" status escrow-refund "pipe | injection attempt" >/dev/null 2>&1
t "status: pipes sanitized" grep -q "pipe / injection attempt" "$AGENTS_DIR/workspaces.md"
"$AW" status escrow-refund 'octal \174 x \174 /elsewhere' >/dev/null 2>&1
# git records the physical path, which differs from $REPO when the temp dir is reached through a symlink (macOS /var).
t "status: a backslash escape stays text" bash -c 'grep -qF "| octal \174 x \174 /elsewhere |" "$1" && "$2" resume escrow-refund 2>&1 | grep -qF "cd \"$3/.claude/worktrees/escrow-refund\""' _ "$AGENTS_DIR/workspaces.md" "$AW" "$(cd "$REPO" && pwd -P)"

# --- register (upsert from inside worktree, simulating blueprint) ---
env -C "$REPO/.claude/worktrees/escrow-refund" "$AW" register escrow-refund --status "homed by blueprint" >/dev/null 2>&1
t "register: exit 0" test $? -eq 0
t "register: upserted (one row)" test "$(grep -c "^| escrow-refund |" "$AGENTS_DIR/workspaces.md")" = 1
t "register: default plan filled" grep -q "implementations-plan/escrow-refund" "$AGENTS_DIR/workspaces.md"
tn "register: refused from canonical clone" env -C "$REPO" "$AW" register escrow-refund
tn "register: refused on slug/path mismatch" env -C "$REPO/.claude/worktrees/escrow-refund" "$AW" register wrong-name

# --- cross-repo same slug ---
mkrepo "$REPO2"
env -C "$REPO" "$AW" new docs --no-start >/dev/null 2>&1
env -C "$REPO2" "$AW" new docs --no-start >/dev/null 2>&1
t "collision: both rows present" test "$(grep -c "^| docs |" "$AGENTS_DIR/workspaces.md")" = 2
tn "collision: unqualified status dies ambiguous" "$AW" status docs "x"
t "collision: qualified status works" "$AW" status otherrepo/docs "working in repo2"
"$AW" 'done' fakerepo/docs >/dev/null 2>&1
t "collision: qualified done removed only fakerepo's" test ! -d "$REPO/.claude/worktrees/docs"
t "collision: otherrepo's worktree survives" test -d "$REPO2/.claude/worktrees/docs"
t "collision: otherrepo's row survives" grep -q "^| docs | otherrepo |" "$AGENTS_DIR/workspaces.md"
"$AW" 'done' otherrepo/docs >/dev/null 2>&1

# --- done verification: tampered manifest path refused ---
env -C "$REPO" "$AW" new tamper-me --no-start >/dev/null 2>&1
# point the row's path at the OTHER repo's canonical root (a real dir, wrong layout)
awk -F'|' -v OFS='|' -v bad=" $REPO2 " '$2 == " tamper-me " { $8 = bad } { print }' "$AGENTS_DIR/workspaces.md" > "$S/m.tmp" && mv "$S/m.tmp" "$AGENTS_DIR/workspaces.md"
tn "done: tampered path (wrong layout) refused" "$AW" 'done' tamper-me
t "done: tampered target untouched" test -d "$REPO2"
# re-register the real worktree → slug now ambiguous (poisoned row + real row)
env -C "$REPO/.claude/worktrees/tamper-me" "$AW" register tamper-me >/dev/null 2>&1
tn "done: ambiguous after re-register dies" "$AW" 'done' tamper-me
t "done: poisoned row dropped via --forget" "$AW" 'done' "$REPO2" --forget
t "done: forget touched no disk" test -d "$REPO2"
t "done: real one still removable" "$AW" 'done' tamper-me

# --- same-basename repos (path-keyed identity) ---
mkrepo "$S/x/twin"
mkrepo "$S/y/twin"
env -C "$S/x/twin" "$AW" new docs --no-start >/dev/null 2>&1
env -C "$S/y/twin" "$AW" new docs --no-start >/dev/null 2>&1
t "twin: both rows survive (path-keyed)" test "$(grep -c "^| docs | twin |" "$AGENTS_DIR/workspaces.md")" = 2
tn "twin: repo/slug still ambiguous dies" "$AW" status twin/docs "x"
t "twin: path-form status works" "$AW" status "$S/x/twin/.claude/worktrees/docs" "via path"
t "twin: path-form done removes only one" "$AW" 'done' "$S/x/twin/.claude/worktrees/docs"
t "twin: other twin survives" test -d "$S/y/twin/.claude/worktrees/docs"
"$AW" 'done' "$S/y/twin/.claude/worktrees/docs" >/dev/null 2>&1

# --- branch ownership enforced ---
git -C "$REPO" worktree add "$REPO/.claude/worktrees/rogue" -b other-branch >/dev/null 2>&1
tn "rogue: register refused on wrong branch" env -C "$REPO/.claude/worktrees/rogue" "$AW" register rogue
git -C "$REPO" worktree remove --force "$REPO/.claude/worktrees/rogue" >/dev/null 2>&1
git -C "$REPO" branch -D other-branch >/dev/null 2>&1

env -C "$REPO" "$AW" new hijack-me --no-start >/dev/null 2>&1
git -C "$REPO/.claude/worktrees/hijack-me" checkout -q -b hijacked
tn "hijack: done refused on wrong live branch (even --force)" "$AW" 'done' hijack-me --force
t "hijack: worktree untouched after refusal" test -d "$REPO/.claude/worktrees/hijack-me"
git -C "$REPO/.claude/worktrees/hijack-me" checkout -q worktree-hijack-me
git -C "$REPO" branch -D hijacked >/dev/null 2>&1
t "hijack: done works back on our branch" "$AW" 'done' hijack-me --force

# --- symlinked dir component in target not traversed ---
mkrepo "$S/symrepo"
mkdir -p "$S/outside-target"
cd "$S/symrepo" || exit 1
ln -s "$S/outside-target" config
git add config && git -c commit.gpgsign=false -c user.email=t@t -c user.name=t commit -qm symlink
rm config && mkdir -p config/sub && echo "x" > config/sub/.env
echo "config/sub/.env" >> .gitignore
echo "config/sub/.env" >> .worktreeinclude
"$AW" new sym-attack --no-start > "$S/sym.out" 2>&1
t "symdir: outside dir NOT created by mkdir traversal" test ! -e "$S/outside-target/sub"
t "symdir: target's tracked symlink intact" test -L "$S/symrepo/.claude/worktrees/sym-attack/config"
t "symdir: skip reason logged" grep -q "symlinked dir component" "$S/sym.out"
"$AW" 'done' sym-attack --force >/dev/null 2>&1

# --- resume (non-TTY → prints command) ---
OUT="$("$AW" resume escrow-refund 2>&1)"
t "resume: prints cd+claude" bash -c "echo \"\$1\" | grep -q 'claude --continue'" _ "$OUT"

# --- list ---
t "list: shows row" bash -c "\"$AW\" list | grep -q escrow-refund"

# --- done happy path ---
"$AW" 'done' escrow-refund > "$S/done.out" 2>&1
t "done: exit 0" test $? -eq 0
t "done: worktree removed" test ! -d "$REPO/.claude/worktrees/escrow-refund"
t "done: branch deleted" bash -c "! git -C \"$REPO\" show-ref --verify --quiet refs/heads/worktree-escrow-refund"
t "done: row removed" bash -c "! grep -q '^| escrow-refund |' \"$AGENTS_DIR/workspaces.md\""

# --- done refuses dirty ---
env -C "$REPO" "$AW" new dirty-task --no-start >/dev/null 2>&1
echo "wip" > "$REPO/.claude/worktrees/dirty-task/wip.txt"
tn "done: dirty refused without --force" "$AW" 'done' dirty-task
t "done: --force removes dirty" "$AW" 'done' dirty-task --force

# --- done --merged: proven against origin's trunk; squash merges through GitHub ---
# origin is git@github.com:o/r.git, served from a local bare repository by a fake ssh, so fetch, ls-remote and push
# use the real effective URL. The gh stub prints every row of $GH_ROWS for any --head, as a server that ignored the
# filter would; a row is what gh's --jq prints, fields joined by \037.
GC=(git -c commit.gpgsign=false -c user.email=t@t -c user.name=t)
GHB="$S/ghbin" GB="$S/ghroot/o/r.git"
mkdir -p "$GHB" "$S/ghroot/o" && git init -q --bare -b main "$GB"
cat > "$GHB/fakessh" <<'STUB'
#!/bin/sh
for a; do c=$a; done
cd "$GHROOT" && PATH="$(git --exec-path):$PATH" exec sh -c "$c"
STUB
cat > "$GHB/gh" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$GH_LOG"
[ -z "$GH_HOOK" ] || sh -c "$GH_HOOK"
[ ! -f "$GH_ROWS" ] || cat "$GH_ROWS"
[ -z "$GH_FAIL" ]
STUB
chmod +x "$GHB/fakessh" "$GHB/gh"
export GHROOT="$S/ghroot" GIT_SSH_COMMAND="$GHB/fakessh" GIT_SSH_VARIANT=simple GH_ROWS="$S/gh.rows" GH_LOG="$S/gh.log" PATH="$GHB:$PATH"
MR="$S/mergerepo"
mkrepo "$MR"
echo v0 > "$MR/shared.txt" && git -C "$MR" add shared.txt && "${GC[@]}" -C "$MR" commit -qm shared
git -C "$MR" remote add origin git@github.com:o/r.git && git -C "$MR" push -q -u origin main
wt() { echo "$MR/.claude/worktrees/$1"; }
work() { echo "$2" > "$(wt "$1")/$2" && git -C "$(wt "$1")" add "$2" && "${GC[@]}" -C "$(wt "$1")" commit -qm "$2"; }   # work <slug> <file>
has_branch() { git -C "$MR" show-ref --verify --quiet "refs/heads/$1"; }
on_origin() { git -C "$GB" show-ref --verify --quiet "refs/heads/$1"; }
pr_row() { local IFS=$'\037'; printf '%s\n' "$*"; }   # <n> <state> <url> <base> <head> <head oid> <cross> <merge commit>
# merge_pr <n> <branch>: squash-merges the local <branch> into origin's main as PR #n, with origin's refs/pull/<n>/head.
merge_pr() {
  local h; h="$(git -C "$MR" rev-parse "refs/heads/$2")"
  git -C "$MR" merge -q --squash "$2" >/dev/null 2>&1 && "${GC[@]}" -C "$MR" commit -qm "squash $2 (#$1)" && git -C "$MR" push -q origin main
  git -C "$GB" update-ref "refs/pull/$1/head" "$h"
  pr_row "$1" MERGED "https://github.com/o/r/pull/$1" main "$2" "$h" false "$(git -C "$MR" rev-parse HEAD)" >> "$GH_ROWS"
}
# merged_wt <slug> <n>: a worktree with one commit, pushed and merged as PR #n.
merged_wt() { env -C "$MR" "$AW" new "$1" --no-start >/dev/null 2>&1 && work "$1" "$1.txt" && git -C "$(wt "$1")" push -q origin "worktree-$1" && merge_pr "$2" "worktree-$1"; }
bump() { echo "$1" >> "$MR/$1.txt" && git -C "$MR" add "$1.txt" && "${GC[@]}" -C "$MR" commit -qm "$1" && git -C "$MR" push -q origin main; }
# refused <label> <reason text> <cmd...>: the command fails and says why.
refused() { local l="$1" r="$2" o; shift 2; if o="$("$@" 2>&1)"; then echo "FAIL  $l (succeeded)"; FAIL=1; elif [ "${o#*"$r"}" != "$o" ]; then echo "ok    $l"; else echo "FAIL  $l: ${o##*$'\n'}"; FAIL=1; fi; }

env -C "$MR" "$AW" new solo --no-start >/dev/null 2>&1
work solo solo.txt && git -C "$(wt solo)" push -q origin worktree-solo
refused "merged: refused before the PR lands" "worktree-solo is not proven merged" "$AW" 'done' solo --merged
t "merged: refusal removed nothing" test -d "$(wt solo)"
merge_pr 1 worktree-solo
echo "transcript" > "$(wt solo)/.env"   # gitignored: disposable by design
refused "merged: --force is rejected" "--merged never forces" "$AW" 'done' solo --merged --force
echo "wip" > "$(wt solo)/wip.txt"
refused "merged: untracked work refused" "uncommitted or untracked files" "$AW" 'done' solo --merged
rm "$(wt solo)/wip.txt"
refused "merged: --trunk must be an exact branch" "--trunk needs an exact branch name" "$AW" 'done' solo --merged --trunk HEAD
t "merged: squash-merged worktree torn down" env -C "$(wt solo)" "$AW" 'done' solo --merged
t "merged: worktree gone" test ! -d "$(wt solo)"
tn "merged: squashed branch deleted" has_branch worktree-solo
tn "merged: remote branch deleted" on_origin worktree-solo
t "merged: row removed" bash -c "! grep -q '^| solo |' \"$AGENTS_DIR/workspaces.md\""
t "merged: gh asked about this repository only" grep -q -- "--repo=github.com/o/r --head=worktree-solo --base=main --state=merged" "$GH_LOG"

# A stack ends on its top branch; each layer is merged as its own PR. A bystander at the fork point must survive,
# and so must a remote branch someone else pushed to after its PR merged.
env -C "$MR" "$AW" new stk --no-start >/dev/null 2>&1
git -C "$MR" branch -q --no-track bystander origin/main
work stk arc1.txt
git -C "$(wt stk)" checkout -q -b stk-arc2 && work stk arc2.txt
git -C "$(wt stk)" checkout -q -b stk-close-out && work stk close.txt
git -C "$(wt stk)" push -q origin worktree-stk stk-arc2 stk-close-out
FOREIGN="$("${GC[@]}" -C "$GB" commit-tree "$(git -C "$GB" rev-parse "refs/heads/stk-arc2^{tree}")" -p refs/heads/stk-arc2 -m foreign)"
git -C "$GB" update-ref refs/heads/stk-arc2 "$FOREIGN"
merge_pr 2 worktree-stk && merge_pr 3 stk-arc2 && merge_pr 4 stk-close-out
"$AW" 'done' stk --merged > "$S/stk.out" 2>&1
t "stack: exit 0" test $? -eq 0
t "stack: worktree gone" test ! -d "$(wt stk)"
tn "stack: adopted layer deleted" has_branch worktree-stk
tn "stack: middle arc deleted" has_branch stk-arc2
tn "stack: top layer deleted" has_branch stk-close-out
t "stack: bystander at the fork point survives" has_branch bystander
t "stack: trunk survives" has_branch main
tn "stack: merged remote branches deleted" bash -c 'git -C "$1" show-ref --verify --quiet refs/heads/stk-close-out || git -C "$1" show-ref --verify --quiet refs/heads/worktree-stk' _ "$GB"
t "stack: remote branch with a foreign commit kept" on_origin stk-arc2
t "stack: kept remote is reported" grep -q "remote branch kept (its tip is not PR #3's merged head): origin/stk-arc2" "$S/stk.out"

# One worktree hosted three PR branches, each squash-merged; main then rewrote a line the first one
# carried, so no content comparison could prove it. Every branch the worktree wrote to goes, with its remote.
env -C "$MR" "$AW" new hf --no-start >/dev/null 2>&1
echo v1 > "$(wt hf)/shared.txt" && "${GC[@]}" -C "$(wt hf)" commit -qam v1
git -C "$(wt hf)" checkout -q -b hf-two main && work hf two.txt
git -C "$(wt hf)" checkout -q -b hf-three main && work hf three.txt
git -C "$(wt hf)" push -q origin worktree-hf hf-two hf-three
merge_pr 5 hf-two && merge_pr 6 worktree-hf
echo v2 > "$MR/shared.txt" && "${GC[@]}" -C "$MR" commit -qam v2 && git -C "$MR" push -q origin main
merge_pr 7 hf-three
"$AW" 'done' hf --merged > "$S/hf.out" 2>&1
t "three PRs: exit 0, worktree gone" test $? -eq 0 -a ! -d "$(wt hf)"
t "three PRs: every branch deleted" bash -c '! git -C "$1" show-ref --verify --quiet refs/heads/worktree-hf && ! git -C "$1" show-ref --verify --quiet refs/heads/hf-two && ! git -C "$1" show-ref --verify --quiet refs/heads/hf-three' _ "$MR"
t "three PRs: every remote deleted" bash -c '[ -z "$(git -C "$1" for-each-ref refs/heads/worktree-hf refs/heads/hf-two refs/heads/hf-three)" ]' _ "$GB"

env -C "$MR" "$AW" new sib --no-start >/dev/null 2>&1
git -C "$MR" branch -q --no-track release origin/main
git -C "$(wt sib)" checkout -q release && git -C "$(wt sib)" checkout -q -b sib-ff && work sib ff.txt
git -C "$(wt sib)" push -q origin sib-ff && git -C "$MR" merge -q --ff-only sib-ff && git -C "$MR" push -q origin main
git -C "$(wt sib)" checkout -q worktree-sib && work sib own.txt && git -C "$(wt sib)" push -q origin worktree-sib && merge_pr 8 worktree-sib
t "sibling: done exit 0" "$AW" 'done' sib --merged
tn "sibling: fast-forwarded sibling deleted" has_branch sib-ff
tn "sibling: its remote deleted" on_origin sib-ff
t "sibling: a branch only visited survives" has_branch release

# A tip behind its PR's head (someone pushed after it), whose head commit only origin's refs/pull holds.
merged_wt bh 9
LATE="$("${GC[@]}" -C "$GB" commit-tree "$(git -C "$GB" rev-parse "refs/heads/worktree-bh^{tree}")" -p refs/heads/worktree-bh -m late)"
git -C "$GB" update-ref refs/pull/9/head "$LATE" && git -C "$GB" update-ref -d refs/heads/worktree-bh
sed -i.bak "s/$(git -C "$MR" rev-parse worktree-bh)/$LATE/" "$GH_ROWS" && rm -f "$GH_ROWS.bak"
t "behind its PR head: done exit 0" "$AW" 'done' bh --merged
tn "behind its PR head: branch deleted" has_branch worktree-bh

# One answer per way a merged-PR row must not prove the branch; HEAD stays unproven and nothing is removed.
env -C "$MR" "$AW" new rj --no-start >/dev/null 2>&1 && work rj rj.txt && git -C "$(wt rj)" push -q origin worktree-rj
H="$(git -C "$MR" rev-parse worktree-rj)" M="$(git -C "$MR" rev-parse main)"
for n in 20 21 22 24 25 27; do git -C "$GB" update-ref "refs/pull/$n/head" "$H"; done
git -C "$GB" update-ref refs/pull/23/head "$M" && git -C "$GB" update-ref refs/pull/28/head "$M" && git -C "$GB" update-ref refs/pull/29/head "$H" && git -C "$GB" update-ref refs/heads/decoy/refs/pull/26/head "$H"
U=https://github.com/o/r/pull
while IFS='|' read -r label why row; do
  printf '%s\n' "$row" > "$S/gh.case"
  refused "PR row refused: $label" "$why" env GH_ROWS="$S/gh.case" "$AW" 'done' rj --merged
done <<ROWS
fork|PR #20 comes from a fork|$(pr_row 20 MERGED $U/20 main worktree-rj "$H" true "$M")
other head|PR #29 is MERGED from someone-else into main|$(pr_row 29 MERGED $U/29 main someone-else "$H" false "$M")
other base|PR #21 is MERGED from worktree-rj into release|$(pr_row 21 MERGED $U/21 release worktree-rj "$H" false "$M")
other repository|PR #22 belongs to another repository|$(pr_row 22 MERGED https://github.com/x/r/pull/22 main worktree-rj "$H" false "$M")
head without the tip|PR #23's head ${M:0:9} does not hold|$(pr_row 23 MERGED $U/23 main worktree-rj "$M" false "$M")
non-digit number|PR number '24x' is not a number|$(pr_row 24x MERGED $U/24 main worktree-rj "$H" false "$M")
merge commit off the trunk|PR #25's merge commit ${H:0:9} is not on origin/main|$(pr_row 25 MERGED $U/25 main worktree-rj "$H" false "$H")
decoy pull ref|origin's refs/pull/26/head is not|$(pr_row 26 MERGED $U/26 main worktree-rj "$H" false "$M")
pull ref at another commit|origin's refs/pull/28/head is not|$(pr_row 28 MERGED $U/28 main worktree-rj "$H" false "$M")
open, not merged|PR #20 is OPEN|$(pr_row 20 OPEN $U/20 main worktree-rj "$H" false "$M")
merge commit given as a ref name|PR #27 has no head or merge commit|$(pr_row 27 MERGED $U/27 main worktree-rj "$H" false main)
ROWS
printf '%s\n' "$(pr_row 20 MERGED $U/20 main worktree-rj "$H" false "$M")" > "$S/gh.case"
refused "PR row refused: gh failing after a good row" "GitHub proof unavailable (gh failed)" env GH_ROWS="$S/gh.case" GH_FAIL=1 "$AW" 'done' rj --merged
"${GC[@]}" -C "$(wt rj)" revert --no-edit HEAD >/dev/null && git -C "$(wt rj)" push -q origin worktree-rj
refused "a commit and its revert are not merged work" "worktree-rj is not proven merged" "$AW" 'done' rj --merged
t "refusals removed nothing" test -d "$(wt rj)" -a "$(git -C "$MR" rev-parse worktree-rj)" != "$H"
GD="$(git -C "$MR" rev-parse --path-format=absolute --git-common-dir)"
mkdir -p "$GD/info" && : > "$GD/info/grafts"
refused "a clone with info/grafts refuses" "info/grafts" "$AW" 'done' rj --merged
rm "$GD/info/grafts"
M0="$(git -C "$GB" rev-parse refs/heads/main)" T0="$(git -C "$MR" rev-parse refs/remotes/origin/main)"
git -C "$GB" update-ref refs/heads/main "$("${GC[@]}" -C "$GB" commit-tree "$(git -C "$GB" rev-parse "$M0^{tree}")" -p "$M0^" -m rewritten)"
refused "a rewritten trunk refuses" "no longer fast-forwards" "$AW" 'done' rj --merged
t "...and leaves origin/main here where it was" test "$(git -C "$MR" rev-parse refs/remotes/origin/main)" = "$T0"
git -C "$GB" update-ref refs/heads/main "$M0"

merged_wt det 30
git -C "$(wt det)" checkout -q --detach && work det loose.txt && git -C "$(wt det)" checkout -q worktree-det
refused "left behind: a detached commit" "commit(s) no proof covers" "$AW" 'done' det --merged
merged_wt dr 31
git -C "$(wt dr)" checkout -q --detach && work dr loose.txt && git -C "$(wt dr)" reset -q --hard origin/main
git -C "$(wt dr)" reflog delete 'HEAD@{1}'   # the commit's own entry: only the reset's old oid names it now
refused "left behind: a detached commit, then reset to a merged one" "commit(s) no proof covers" "$AW" 'done' dr --merged
merged_wt pv 32
git -C "$(wt pv)" update-ref refs/worktree/keep "$("${GC[@]}" -C "$(wt pv)" commit-tree "HEAD^{tree}" -p HEAD -m private)"
refused "left behind: a commit under refs/worktree/" "commit(s) no proof covers" "$AW" 'done' pv --merged
merged_wt au 33
git -C "$(wt au)" update-index --assume-unchanged README.md && echo edit >> "$(wt au)/README.md"
refused "hidden: an assume-unchanged edit" "index flags" "$AW" 'done' au --merged
env -C "$MR" "$AW" new sc --no-start >/dev/null 2>&1 && work sc s.txt
git -C "$(wt sc)" checkout -q -b sc-top main && git -C "$(wt sc)" branch -q -D worktree-sc
refused "left behind: the last commit of a deleted worktree branch" "commit(s) no proof covers" "$AW" 'done' sc --merged
printf '#!/bin/sh\n{ echo break; cat "$1"; } > "$1.new" && mv "$1.new" "$1"\n' > "$S/seqbreak" && chmod +x "$S/seqbreak"
env -C "$MR" "$AW" new ri --no-start >/dev/null 2>&1
git -C "$(wt ri)" checkout -q -b scr && work ri u.txt && git -C "$(wt ri)" checkout -q worktree-ri && git -C "$(wt ri)" checkout -q scr
GIT_SEQUENCE_EDITOR="$S/seqbreak" "${GC[@]}" -C "$(wt ri)" rebase -q -i main >/dev/null 2>&1 || true
"${GC[@]}" -C "$(wt ri)" rebase --abort && git -C "$(wt ri)" reset -q --hard scr   # neither gives up u.txt
git -C "$(wt ri)" checkout -q worktree-ri && git -C "$(wt ri)" branch -q -D scr
git -C "$(wt ri)" checkout -q -b scr main && work ri v.txt && git -C "$(wt ri)" checkout -q worktree-ri
refused "left behind: a commit from a name's earlier life" "commit(s) no proof covers" "$AW" 'done' ri --merged
env -C "$MR" "$AW" new rt --no-start >/dev/null 2>&1
git -C "$(wt rt)" checkout -q -b scr2 && work rt a2.txt && A2="$(git -C "$(wt rt)" rev-parse HEAD)" && git -C "$(wt rt)" reset -q --hard main
git -C "$(wt rt)" checkout -q worktree-rt && git -C "$(wt rt)" checkout -q scr2 && git -C "$(wt rt)" reset -q --hard "$A2"
git -C "$(wt rt)" checkout -q worktree-rt && git -C "$(wt rt)" branch -q -D scr2
git -C "$(wt rt)" checkout -q -b scr2 main && work rt v2.txt && git -C "$(wt rt)" checkout -q worktree-rt
refused "left behind: a commit restored after an earlier reset" "commit(s) no proof covers" "$AW" 'done' rt --merged
env -C "$MR" "$AW" new rk --no-start >/dev/null 2>&1
git -C "$(wt rk)" checkout -q -b scr3 && work rk k1.txt && work rk k2.txt && git -C "$(wt rk)" reset -q --hard HEAD~1   # keeps k1
git -C "$(wt rk)" checkout -q worktree-rk && git -C "$(wt rk)" branch -q -D scr3
git -C "$(wt rk)" checkout -q -b scr3 main && work rk k3.txt && git -C "$(wt rk)" checkout -q worktree-rk
refused "left behind: a commit a backward reset kept" "commit(s) no proof covers" "$AW" 'done' rk --merged
env -C "$MR" "$AW" new rn --no-start >/dev/null 2>&1
git -C "$(wt rn)" checkout -q -b topic2 && work rn t2.txt && git -C "$(wt rn)" checkout -q worktree-rn
git -C "$MR" branch -q -D topic2 && git -C "$MR" branch -q --no-track topic2 origin/main
refused "left behind: the last commit of a name recreated since" "commit(s) no proof covers" "$AW" 'done' rn --merged
env -C "$MR" "$AW" new pr2 --no-start >/dev/null 2>&1
git -C "$(wt pr2)" checkout -q --detach && work pr2 loose2.txt && git -C "$(wt pr2)" checkout -q worktree-pr2 && work pr2 p2.txt
env GIT_REFLOG_ACTION="pull --rebase" GIT_SEQUENCE_EDITOR="$S/seqbreak" "${GC[@]}" -C "$(wt pr2)" rebase -q -i main >/dev/null 2>&1 || true
"${GC[@]}" -C "$(wt pr2)" rebase --continue >/dev/null 2>&1
git -C "$(wt pr2)" push -q origin worktree-pr2 && merge_pr 45 worktree-pr2
refused "left behind: a detached commit older than a pull --rebase" "commit(s) no proof covers" "$AW" 'done' pr2 --merged
env -C "$MR" "$AW" new dw --no-start >/dev/null 2>&1
bump dw
git -C "$(wt dw)" checkout -q --detach main && work dw dwa.txt && "${GC[@]}" -C "$(wt dw)" rebase -q main worktree-dw
refused "left behind: a detached commit, then a rebase of the branch named" "commit(s) no proof covers" "$AW" 'done' dw --merged
env -C "$MR" "$AW" new du --no-start >/dev/null 2>&1
git -C "$(wt du)" checkout -q --detach && work du dub.txt && "${GC[@]}" -C "$(wt du)" rebase -q main worktree-du
refused "...and when that branch was up to date" "commit(s) no proof covers" "$AW" 'done' du --merged
merged_wt sk 47
git -C "$(wt sk)" update-index --skip-worktree README.md && echo edit >> "$(wt sk)/README.md"
refused "hidden: a skip-worktree edit outside a sparse checkout" "index flags" "$AW" 'done' sk --merged
t "left-behind and hidden work kept every worktree" test -d "$(wt det)" -a -d "$(wt dr)" -a -d "$(wt pv)" -a -d "$(wt au)" -a -d "$(wt sc)" -a -d "$(wt ri)" -a -d "$(wt rt)" -a -d "$(wt rk)" -a -d "$(wt rn)" -a -d "$(wt pr2)" -a -d "$(wt dw)" -a -d "$(wt du)" -a -d "$(wt sk)"
merged_wt sq 43
mkdir "$(git -C "$(wt sq)" rev-parse --path-format=absolute --git-path sequencer)"
refused "a pending cherry-pick sequence refuses" "sequencer in progress" "$AW" 'done' sq --merged
merged_wt hm 34
G="git -c user.email=t@t -c user.name=t -c commit.gpgsign=false -C '$(wt hm)'"
refused "HEAD moved during the GitHub check" "HEAD moved while" env GH_HOOK="$G commit -q --allow-empty -m late" "$AW" 'done' hm --merged
merged_wt hd 41
G="git -c user.email=t@t -c user.name=t -c commit.gpgsign=false -C '$(wt hd)'"
refused "a detached commit made during the GitHub check" "commit(s) no proof covers" \
  env GH_HOOK="$G checkout -q --detach && $G commit -q --allow-empty -m loose && $G checkout -q worktree-hd" "$AW" 'done' hd --merged

env -C "$MR" "$AW" new rc --no-start >/dev/null 2>&1
git -C "$(wt rc)" checkout -q -b topic && work rc t.txt && git -C "$(wt rc)" push -q origin topic && git -C "$(wt rc)" checkout -q worktree-rc
git -C "$MR" branch -q -D topic && git -C "$MR" branch -q --no-track topic origin/main
work rc rc.txt && git -C "$(wt rc)" push -q origin worktree-rc && merge_pr 35 worktree-rc
"$AW" 'done' rc --merged > "$S/rc.out" 2>&1; t "recreated name: done exit 0, worktree gone" test $? = 0 -a ! -d "$(wt rc)"
t "recreated name: left alone and reported" bash -c 'git -C "$1" show-ref --verify --quiet refs/heads/topic && grep -q "recreated after this worktree.*: topic" "$2"' _ "$MR" "$S/rc.out"

env -C "$MR" "$AW" new tk --no-start >/dev/null 2>&1
git -C "$(wt tk)" checkout -q --ignore-other-worktrees main && work tk on-main.txt && git -C "$(wt tk)" push -q origin main
git -C "$(wt tk)" checkout -q worktree-tk && git -C "$(wt tk)" merge -q --ff-only main && git -C "$MR" reset -q --hard
work tk low.txt && git -C "$MR" update-ref refs/heads/-x "$(git -C "$MR" rev-parse worktree-tk)" && git -C "$MR" push -q origin refs/heads/-x
work tk top.txt && git -C "$(wt tk)" push -q origin worktree-tk && merge_pr 36 worktree-tk
git -C "$MR" checkout -q --detach   # so git's own guard for a checked-out branch is not what keeps main
"$AW" 'done' tk --merged > "$S/tk.out" 2>&1; t "trunk in the reflog: done exit 0" test $? = 0
git -C "$MR" checkout -q main
t "trunk in the reflog: main survives here and on origin" bash -c 'git -C "$1" show-ref --verify --quiet refs/heads/main && git -C "$2" show-ref --verify --quiet refs/heads/main && ! grep -q "branch: main " "$3"' _ "$MR" "$GB" "$S/tk.out"
t "a lower layer the clone made with update-ref survives here and on origin" bash -c 'git -C "$1" show-ref --verify --quiet refs/heads/-x && git -C "$2" show-ref --verify --quiet refs/heads/-x' _ "$MR" "$GB"

merged_wt lv 37
(cd "$(wt lv)" && exec sleep 300) & SP=$!
refused "live: a process inside refuses, whatever ls's quoting" "run inside" env QUOTING_STYLE=c "$AW" 'done' lv --merged
kill "$SP"; wait "$SP" 2>/dev/null
t "live: the caller's own shell inside passes" bash -c 'cd "$1" && "$2" done lv --merged; exit $?' _ "$(wt lv)" "$AW"
t "live: gone" test ! -d "$(wt lv)"
merged_wt lf 38
mkdir -p "$S/badlsof" && printf '#!/bin/sh\n[ -n "$LSOF_EMPTY" ]\n' > "$S/badlsof/lsof" && chmod +x "$S/badlsof/lsof"
refused "live: a failing lsof refuses" "lsof failed" env AW_PROC="$S/noproc" PATH="$S/badlsof:$PATH" "$AW" 'done' lf --merged
refused "live: an lsof listing without this shell refuses" "lsof failed" env AW_PROC="$S/noproc" LSOF_EMPTY=1 PATH="$S/badlsof:$PATH" "$AW" 'done' lf --merged
if command -v lsof >/dev/null; then
  (cd "$(wt lf)" && exec sleep 300) & SP=$!
  refused "live: lsof finds a process inside" "run inside" env AW_PROC="$S/noproc" "$AW" 'done' lf --merged
  kill "$SP"; wait "$SP" 2>/dev/null
fi
t "live: lsof refusals removed nothing" test -d "$(wt lf)"

env -C "$MR" "$AW" new pu --no-start >/dev/null 2>&1 && work pu pu.txt && git -C "$(wt pu)" push -q origin worktree-pu
git -C "$MR" merge -q --ff-only worktree-pu && git -C "$MR" push -q origin main
git -C "$MR" config remote.origin.pushurl git@github.com:o/other.git
"$AW" 'done' pu --merged > "$S/pu.out" 2>&1
git -C "$MR" config --unset remote.origin.pushurl
t "pushurl elsewhere: local branch deleted, remote kept" bash -c '! git -C "$1" show-ref --verify --quiet refs/heads/worktree-pu && git -C "$2" show-ref --verify --quiet refs/heads/worktree-pu && grep -q "remote branches left alone: origin fetches from" "$3"' _ "$MR" "$GB" "$S/pu.out"
git init -q "$S/eu" && git -C "$S/eu" remote add origin git@github.com:o/r.git && git -C "$S/eu" config --add remote.origin.url ""
git init -q "$S/e2" && git -C "$S/e2" remote add origin git@github.com:o/r.git && git -C "$S/e2" config --add remote.origin.url git@github.com:o/r2.git
# git >= 2.46 reads an empty url as a reset, then answers the remote's name; older git prints an empty line.
t "origin URLs: one owner/repo on github.com, exactly one URL each way" bash -c '. "$1" && [ "$(aw_github https://github.com/o/r.git)" = o/r ] \
  && ! aw_github https://github.com/sample && ! aw_github https://github.com/o/r/x && ! aw_url "$3" \
  && ! { u=$(aw_url "$2") && aw_github "$u"; }' _ "$(dirname "$AW")/../lib/worktree.sh" "$S/eu" "$S/e2"

env -C "$MR" "$AW" new af --no-start >/dev/null 2>&1 && work af af.txt && git -C "$(wt af)" push -q origin worktree-af
git -C "$MR" merge -q --ff-only worktree-af && git -C "$MR" push -q origin main
LATE="$("${GC[@]}" -C "$GB" commit-tree "$(git -C "$GB" rev-parse "refs/heads/worktree-af^{tree}")" -p refs/heads/worktree-af -m late)"
git -C "$GB" update-ref refs/heads/worktree-af "$LATE"
"$AW" 'done' af --merged > "$S/af.out" 2>&1
t "on the trunk, remote ahead: local deleted, remote kept" bash -c '! git -C "$1" show-ref --verify --quiet refs/heads/worktree-af && [ "$(git -C "$2" rev-parse refs/heads/worktree-af)" = "$3" ] && grep -q "has commits not on origin/main): origin/worktree-af" "$4"' _ "$MR" "$GB" "$LATE" "$S/af.out"

# A fetch refspec that maps a branch to another local ref keeps the remote: its delete would delete that ref too.
# Mapped first (the match a push uses), and read past a GIT_CONFIG that points `git config` elsewhere.
merged_wt rs 42
git -C "$MR" branch -q keep-rs main && git -C "$MR" config --replace-all remote.origin.fetch '+refs/heads/worktree-rs:refs/heads/keep-rs'
git -C "$MR" config --add remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
GIT_CONFIG=/dev/null "$AW" 'done' rs --merged > "$S/rs.out" 2>&1
git -C "$MR" config --replace-all remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
t "custom fetch refspec: remote and the ref it maps to kept" bash -c 'git -C "$1" show-ref --verify --quiet refs/heads/keep-rs && git -C "$2" show-ref --verify --quiet refs/heads/worktree-rs && grep -q "maps a branch outside" "$3"' _ "$MR" "$GB" "$S/rs.out"

# A tracking ref that holds work no proof covers keeps the remote: the delete would drop that ref.
env -C "$MR" "$AW" new tr --no-start >/dev/null 2>&1 && work tr tr.txt && git -C "$(wt tr)" push -q origin worktree-tr
git -C "$MR" merge -q --ff-only worktree-tr && git -C "$MR" push -q origin main
TU="$("${GC[@]}" -C "$MR" commit-tree "$(git -C "$MR" rev-parse "worktree-tr^{tree}")" -p worktree-tr -m stale)"
git -C "$MR" update-ref refs/remotes/origin/worktree-tr "$TU"
"$AW" 'done' tr --merged > "$S/tr.out" 2>&1
t "a tracking ref holding unproven work: it and the remote kept" bash -c '[ "$(git -C "$1" rev-parse refs/remotes/origin/worktree-tr)" = "$3" ] && git -C "$2" show-ref --verify --quiet refs/heads/worktree-tr && grep -q "holds commits no proof covers" "$4"' _ "$MR" "$GB" "$TU" "$S/tr.out"

merged_wt st 52
git -C "$(wt st)" checkout -q --detach && work st loose-st.txt && echo wip >> "$(wt st)/st.txt"
"${GC[@]}" -C "$(wt st)" stash -q && git -C "$(wt st)" checkout -q worktree-st
echo wip2 >> "$(wt st)/st.txt" && "${GC[@]}" -C "$(wt st)" stash -q   # the first entry is now stash@{1}
t "a detached commit an older stash entry holds: done exit 0" "$AW" 'done' st --merged
git -C "$MR" stash clear
env -C "$MR" "$AW" new tq --no-start >/dev/null 2>&1 && work tq tq.txt && git -C "$(wt tq)" push -q origin worktree-tq
git -C "$MR" merge -q --ff-only worktree-tq && git -C "$MR" push -q origin main
git -C "$(wt tq)" checkout -q --detach && work tq loose-tq.txt && TQ="$(git -C "$(wt tq)" rev-parse HEAD)" && git -C "$(wt tq)" checkout -q worktree-tq
git -C "$MR" update-ref refs/remotes/origin/worktree-tq "$TQ"
"$AW" 'done' tq --merged > "$S/tq.out" 2>&1; t "a detached commit a tracking ref holds: done exit 0" test $? = 0
t "...that ref and its remote kept" bash -c '[ "$(git -C "$1" rev-parse refs/remotes/origin/worktree-tq)" = "$3" ] && git -C "$2" show-ref --verify --quiet refs/heads/worktree-tq' _ "$MR" "$GB" "$TQ"

env -C "$MR" "$AW" new rw --no-start >/dev/null 2>&1 && work rw w.txt && git -C "$(wt rw)" push -q origin worktree-rw
git -C "$(wt rw)" checkout -q -b rw-top main
git -C "$MR" branch -q -D worktree-rw && git -C "$MR" branch -q --no-track worktree-rw main
"$AW" 'done' rw --merged > "$S/rw.out" 2>&1; t "recreated worktree branch: done exit 0" test $? = 0
t "recreated worktree branch: left alone and reported" bash -c 'git -C "$1" show-ref --verify --quiet refs/heads/worktree-rw && grep -q "recreated after this worktree.*: worktree-rw" "$2"' _ "$MR" "$S/rw.out"
env -C "$MR" "$AW" new rb --no-start >/dev/null 2>&1 && work rb rb1.txt
git -C "$(wt rb)" checkout -q -b rb-side && git -C "$(wt rb)" checkout -q worktree-rb && git -C "$(wt rb)" branch -q -D rb-side
work rb rb2.txt   # the rebase replaces both stretches' commits
bump rb
"${GC[@]}" -C "$(wt rb)" rebase -q main && git -C "$(wt rb)" push -q origin worktree-rb && merge_pr 44 worktree-rb
t "rebased after switching back: done exit 0" "$AW" 'done' rb --merged
merged_wt ab 46
git -C "$MR" branch -q --no-track rel-ab main && git -C "$(wt ab)" checkout -q rel-ab
GIT_SEQUENCE_EDITOR="$S/seqbreak" "${GC[@]}" -C "$(wt ab)" rebase -q -i HEAD~1 >/dev/null 2>&1 || true
"${GC[@]}" -C "$(wt ab)" rebase --abort && git -C "$(wt ab)" checkout -q worktree-ab
t "aborted rebase on a visited branch: done exit 0" "$AW" 'done' ab --merged
t "aborted rebase on a visited branch: it survives" has_branch rel-ab
merged_wt nr 51
git -C "$MR" branch -q --no-track rel-nr main && git -C "$MR" push -q origin rel-nr
git -C "$(wt nr)" checkout -q rel-nr && git -C "$(wt nr)" reset -q --hard rel-nr && git -C "$(wt nr)" checkout -q worktree-nr
t "a no-op reset on a visited branch: done exit 0" "$AW" 'done' nr --merged
t "...the branch and its remote survive" bash -c 'git -C "$1" show-ref --verify --quiet refs/heads/rel-nr && git -C "$2" show-ref --verify --quiet refs/heads/rel-nr' _ "$MR" "$GB"
env -C "$MR" "$AW" new by --no-start >/dev/null 2>&1 && work by by.txt && git -C "$(wt by)" branch -q by-same
"${GC[@]}" -C "$(wt by)" rebase -q main by-same && git -C "$(wt by)" checkout -q worktree-by
git -C "$MR" merge -q --ff-only worktree-by && git -C "$MR" push -q origin main   # landed as is: no stack layer
t "a same-tip branch rebased while up to date: done exit 0" "$AW" 'done' by --merged
t "...and that branch, only visited, survives" has_branch by-same
env -C "$MR" "$AW" new xr --no-start >/dev/null 2>&1 && work xr xr.txt
git -C "$(wt xr)" checkout -q -b xr-other main && work xr junk.txt && git -C "$(wt xr)" reset -q --hard HEAD~1
"${GC[@]}" -C "$(wt xr)" rebase -q main worktree-xr && git -C "$(wt xr)" push -q origin worktree-xr && merge_pr 61 worktree-xr
t "a rebase named from another branch after a reset there: done exit 0" "$AW" 'done' xr --merged
env -C "$MR" "$AW" new ur --no-start >/dev/null 2>&1 && git -C "$(wt ur)" checkout -q -b ur-side && work ur s1.txt
git -C "$(wt ur)" checkout -q worktree-ur && git -C "$(wt ur)" merge -q --ff-only ur-side && work ur s2.txt && bump ur
"${GC[@]}" -C "$(wt ur)" rebase -q --update-refs main && git -C "$(wt ur)" push -q origin worktree-ur && merge_pr 62 worktree-ur
t "a stack rebased with --update-refs: done exit 0" "$AW" 'done' ur --merged
env -C "$MR" "$AW" new mv --no-start >/dev/null 2>&1 && git -C "$(wt mv)" checkout -q -b mv-topic && work mv mv1.txt && bump mv
"${GC[@]}" -C "$(wt mv)" rebase -q main && git -C "$(wt mv)" branch -q -m mv-topic mv/renamed
git -C "$(wt mv)" checkout -q worktree-mv && git -C "$(wt mv)" merge -q --ff-only mv/renamed
git -C "$(wt mv)" push -q origin worktree-mv && merge_pr 63 worktree-mv
t "a rebased branch renamed since: done exit 0" "$AW" 'done' mv --merged
env -C "$MR" "$AW" new pl --no-start >/dev/null 2>&1 && work pl pl.txt && echo main > "$MR/pl.txt" && bump pl
"${GC[@]}" -C "$(wt pl)" pull -q --rebase "file://$GB" main >/dev/null 2>&1; echo both > "$(wt pl)/pl.txt"
git -C "$(wt pl)" add pl.txt && GIT_EDITOR=true "${GC[@]}" -C "$(wt pl)" rebase --continue >/dev/null 2>&1
git -C "$(wt pl)" push -q origin worktree-pl && merge_pr 64 worktree-pl
t "a pull --rebase from a URL, its conflict resolved: done exit 0" "$AW" 'done' pl --merged
env -C "$MR" "$AW" new ff --no-start >/dev/null 2>&1 && bump ff
git -C "$(wt ff)" checkout -q --detach main && "${GC[@]}" -C "$(wt ff)" rebase -q main worktree-ff
t "a rebase that only fast-forwarded its branch: done exit 0" "$AW" 'done' ff --merged
env -C "$MR" "$AW" new dt --no-start >/dev/null 2>&1 && work dt dt1.txt && work dt dt2.txt && bump dt
git -C "$(wt dt)" checkout -q --detach HEAD~1 && git -C "$(wt dt)" checkout -q worktree-dt
"${GC[@]}" -C "$(wt dt)" rebase -q main && git -C "$(wt dt)" push -q origin worktree-dt && merge_pr 66 worktree-dt
t "a detached look at a branch commit, then a rebase: done exit 0" "$AW" 'done' dt --merged
env -C "$MR" "$AW" new cp --no-start >/dev/null 2>&1 && work cp cp.txt && git -C "$(wt cp)" branch -q -c worktree-cp zz-cp-copy
git -C "$MR" merge -q --ff-only worktree-cp && git -C "$MR" push -q origin main
t "a copied branch: done exit 0" "$AW" 'done' cp --merged
t "...and the copy, never checked out, survives" has_branch zz-cp-copy
env -C "$MR" "$AW" new nl --no-start >/dev/null 2>&1 && NL=(-c core.logAllRefUpdates=false)
git "${NL[@]}" -C "$(wt nl)" checkout -q -b nl-topic && "${GC[@]}" "${NL[@]}" -C "$(wt nl)" commit -q --allow-empty -m junk
git "${NL[@]}" -C "$(wt nl)" reset -q --hard HEAD~1 && git -C "$(wt nl)" checkout -q worktree-nl
t "a reset on a branch with no reflog: done exit 0" "$AW" 'done' nl --merged
env -C "$MR" "$AW" new ko --no-start >/dev/null 2>&1
git -C "$MR" branch -q --no-track ko-other "$("${GC[@]}" -C "$MR" commit-tree "main^{tree}" -p main -m ko)"
git -C "$(wt ko)" checkout -q --detach ko-other && git -C "$(wt ko)" checkout -q worktree-ko
git -C "$MR" branch -q -f ko-other main && git -C "$MR" reflog delete 'ko-other@{1}'   # only the reset's old oid names it
t "a visited tip a branch's reflog names as its old value: done exit 0" "$AW" 'done' ko --merged
env -C "$MR" "$AW" new mb --no-start >/dev/null 2>&1
MB="mb/$(printf 'x%.0s' $(seq 100))" && MBC=$("${GC[@]}" -C "$MR" commit-tree "main^{tree}" -m bulk)
seq 1500 | sed "s#.*#create refs/heads/$MB-& $MBC#" | git -C "$MR" update-ref --stdin
t "1500 long branch names: done exit 0" "$AW" 'done' mb --merged
seq 1500 | sed "s#.*#delete refs/heads/$MB-&#" | git -C "$MR" update-ref --stdin
env -C "$MR" "$AW" new dv --no-start >/dev/null 2>&1 && git -C "$MR" push -q origin main:refs/heads/dv-develop
DV=$("${GC[@]}" -C "$MR" commit-tree "main^{tree}" -p main -m dev) && git -C "$MR" push -q origin "$DV:refs/heads/dv-develop"
git -C "$(wt dv)" checkout -q -b dv-develop origin/main && git -C "$(wt dv)" pull -q --ff-only origin dv-develop
git -C "$(wt dv)" checkout -q worktree-dv && git -C "$MR" merge -q --ff-only "$DV" && git -C "$MR" push -q origin main
t "a shared branch only fast-forwarded here: done exit 0" "$AW" 'done' dv --merged
t "...it survives here and on origin" bash -c 'git -C "$1" show-ref --verify --quiet refs/heads/dv-develop && git -C "$2" show-ref --verify --quiet refs/heads/dv-develop' _ "$MR" "$GB"
env -C "$MR" "$AW" new cy --no-start >/dev/null 2>&1 && git -C "$(wt cy)" checkout -q -b cy-topic && work cy cy.txt
git -C "$(wt cy)" branch -q -c cy-topic cy-keep && git -C "$(wt cy)" checkout -q worktree-cy && git -C "$(wt cy)" branch -q -D cy-topic
git -C "$(wt cy)" push -q origin cy-keep && merge_pr 68 cy-keep
t "a copy whose source was deleted: done exit 0" "$AW" 'done' cy --merged
t "...the copy survives here and on origin" bash -c 'git -C "$1" show-ref --verify --quiet refs/heads/cy-keep && git -C "$2" show-ref --verify --quiet refs/heads/cy-keep' _ "$MR" "$GB"
env -C "$MR" "$AW" new fm --no-start >/dev/null 2>&1 && git -C "$(wt fm)" checkout -q -b fm-feat && work fm fm.txt
git -C "$(wt fm)" checkout -q worktree-fm && git -C "$MR" merge -q --ff-only fm-feat && bump fm
git -C "$MR" branch -q -f fm-feat main && git -C "$MR" push -q origin fm-feat
t "a written branch repointed forward since: done exit 0" "$AW" 'done' fm --merged
t "...it survives here and on origin" bash -c 'git -C "$1" show-ref --verify --quiet refs/heads/fm-feat && git -C "$2" show-ref --verify --quiet refs/heads/fm-feat' _ "$MR" "$GB"
env -C "$MR" "$AW" new vr --no-start >/dev/null 2>&1 && work vr vr1.txt && work vr vr2.txt && bump vr
"${GC[@]}" -C "$(wt vr)" rebase -q main && git -C "$(wt vr)" checkout -q --detach HEAD~1 && git -C "$(wt vr)" checkout -q worktree-vr
bump vr && "${GC[@]}" -C "$(wt vr)" rebase -q main && git -C "$(wt vr)" push -q origin worktree-vr && merge_pr 69 worktree-vr
t "a detached look at a rebased interior commit, then a rebase: done exit 0" "$AW" 'done' vr --merged
env -C "$MR" "$AW" new sl --no-start >/dev/null 2>&1 && git -C "$(wt sl)" checkout -q -b sl-low && work sl sl-low1.txt && work sl sl-low2.txt
git -C "$(wt sl)" checkout -q worktree-sl && git -C "$(wt sl)" merge -q --ff-only sl-low && work sl sl-up.txt
git -C "$(wt sl)" push -q origin sl-low && merge_pr 70 sl-low && git -C "$(wt sl)" push -q origin :sl-low   # GitHub drops a merged head
git -C "$(wt sl)" branch -q -D sl-low && "${GC[@]}" -C "$(wt sl)" rebase -q main 2>/dev/null
git -C "$(wt sl)" push -q origin worktree-sl && merge_pr 71 worktree-sl
t "a lower layer squash-merged and deleted, the top rebased: done exit 0" "$AW" 'done' sl --merged
merged_wt th 72 && git -C "$GB" symbolic-ref HEAD refs/heads/th-missing
t "origin's HEAD names a missing branch: --trunk still proves" "$AW" 'done' th --merged --trunk main
env -C "$MR" "$AW" new td --no-start >/dev/null 2>&1 && git -C "$(wt td)" checkout -q --detach main
t "...and a detached HEAD there proves too" "$AW" 'done' td --merged --trunk main
git -C "$GB" symbolic-ref HEAD refs/heads/main
env -C "$MR" "$AW" new dc --no-start >/dev/null 2>&1 && git -C "$(wt dc)" checkout -q --detach && work dc dc1.txt
DCA=$(git -C "$(wt dc)" rev-parse HEAD) && work dc dc2.txt && DCB=$(git -C "$(wt dc)" rev-parse HEAD)
git -C "$(wt dc)" checkout -q worktree-dc && git -C "$(wt dc)" reset -q --hard "$DCB" && git -C "$(wt dc)" checkout -q --detach "$DCA"
git -C "$(wt dc)" checkout -q worktree-dc && git -C "$(wt dc)" reset -q --hard main && git -C "$(wt dc)" checkout -q --detach main
refused "a detached commit visited later from a branch that held it, then reset away, refuses" "would drop the last ref" "$AW" 'done' dc --merged
env -C "$MR" "$AW" new cw --no-start >/dev/null 2>&1 && work cw cw.txt && git -C "$(wt cw)" branch -q -c worktree-cw cw-copy
git -C "$(wt cw)" checkout -q -b cw-done main && work cw cw-done.txt && git -C "$(wt cw)" push -q origin cw-done && merge_pr 73 cw-done
git -C "$(wt cw)" branch -q -D worktree-cw && git -C "$(wt cw)" branch -q worktree-cw main && git -C "$(wt cw)" push -q origin worktree-cw
t "a copy of worktree-<slug>, then the branch recreated: done exit 0" "$AW" 'done' cw --merged
t "...the recreated branch survives here and on origin" bash -c 'git -C "$1" show-ref --verify --quiet refs/heads/worktree-cw && git -C "$2" show-ref --verify --quiet refs/heads/worktree-cw' _ "$MR" "$GB"
env -C "$MR" "$AW" new sf --no-start >/dev/null 2>&1 && git -C "$MR" branch -q sf-rebased main && git -C "$MR" branch -q sf-picked main && bump sf
git -C "$MR" push -q origin sf-rebased sf-picked && git -C "$(wt sf)" checkout -q sf-rebased && "${GC[@]}" -C "$(wt sf)" rebase -q main
git -C "$(wt sf)" checkout -q sf-picked && "${GC[@]}" -C "$(wt sf)" cherry-pick --ff main >/dev/null && git -C "$(wt sf)" checkout -q worktree-sf
t "shared branches a rebase or a cherry-pick only fast-forwarded: done exit 0" "$AW" 'done' sf --merged
t "...both survive here and on origin" bash -c 'for b in sf-rebased sf-picked; do git -C "$1" show-ref --verify --quiet refs/heads/$b && git -C "$2" show-ref --verify --quiet refs/heads/$b || exit 1; done' _ "$MR" "$GB"
env -C "$MR" "$AW" new bk --no-start >/dev/null 2>&1 && git -C "$(wt bk)" checkout -q -b bk-sib && work bk bk.txt && git -C "$(wt bk)" checkout -q worktree-bk
git -C "$MR" push -q origin bk-sib && git -C "$MR" merge -q --ff-only bk-sib && git -C "$MR" push -q origin main
git -C "$MR" branch -q -f bk-sib main~1 && git -C "$MR" branch -q -f bk-sib main
t "a written branch moved away and back since: done exit 0" "$AW" 'done' bk --merged
t "...it survives here and on origin" bash -c 'git -C "$1" show-ref --verify --quiet refs/heads/bk-sib && git -C "$2" show-ref --verify --quiet refs/heads/bk-sib' _ "$MR" "$GB"
env -C "$MR" "$AW" new rl --no-start >/dev/null 2>&1 && git -C "$(wt rl)" checkout -q -b rl-low && work rl rl-low1.txt && work rl rl-low2.txt
bump rl && "${GC[@]}" -C "$(wt rl)" rebase -q main && git -C "$(wt rl)" checkout -q worktree-rl && git -C "$(wt rl)" merge -q --ff-only rl-low && work rl rl-up.txt
git -C "$(wt rl)" push -q origin rl-low && merge_pr 74 rl-low && git -C "$(wt rl)" push -q origin :rl-low
git -C "$(wt rl)" branch -q -D rl-low && "${GC[@]}" -C "$(wt rl)" rebase -q main 2>/dev/null
git -C "$(wt rl)" push -q origin worktree-rl && merge_pr 75 worktree-rl
t "a lower layer rebased, squash-merged and deleted, the top rebased: done exit 0" "$AW" 'done' rl --merged
env -C "$MR" "$AW" new dg --no-start >/dev/null 2>&1 && git -C "$(wt dg)" checkout -q --detach && work dg dg1.txt && work dg dg2.txt
git -C "$(wt dg)" checkout -q -b dg-x && bump dg && "${GC[@]}" -C "$(wt dg)" rebase -q main && git -C "$(wt dg)" push -q origin dg-x
merge_pr 78 dg-x && git -C "$(wt dg)" checkout -q worktree-dg
t "commits made detached, then a branch started on them, rebased and merged: done exit 0" "$AW" 'done' dg --merged
env -C "$MR" "$AW" new dx --no-start >/dev/null 2>&1 && work dx dx1.txt && work dx dx2.txt && bump dx && "${GC[@]}" -C "$(wt dx)" rebase -q main
git -C "$(wt dx)" checkout -q --detach HEAD~1 && DX=$(git -C "$(wt dx)" rev-parse HEAD) && git -C "$(wt dx)" reset -q --hard main
git -C "$(wt dx)" reset -q --hard "$DX" && git -C "$(wt dx)" checkout -q worktree-dx && git -C "$(wt dx)" reset -q --hard main
t "a detached reset away and back inside a rebased branch, then a branch reset: done exit 0" "$AW" 'done' dx --merged
env -C "$MR" "$AW" new rx --no-start >/dev/null 2>&1 && git -C "$(wt rx)" checkout -q -b rx-low && work rx rx1.txt && bump rx
"${GC[@]}" -C "$(wt rx)" rebase -q main && git -C "$(wt rx)" checkout -q worktree-rx && git -C "$(wt rx)" branch -q -D rx-low
refused "a layer rebased, then deleted unmerged, refuses" "would drop the last ref" "$AW" 'done' rx --merged
env -C "$MR" "$AW" new ru --no-start >/dev/null 2>&1
for n in 76 77; do
  git -C "$(wt ru)" checkout -q -b ru-low && work ru "ru-$n.txt" && git -C "$(wt ru)" push -q origin ru-low && merge_pr "$n" ru-low
  git -C "$(wt ru)" push -q origin :ru-low && git -C "$(wt ru)" checkout -q worktree-ru && git -C "$(wt ru)" branch -q -D ru-low
done
t "a branch name reused by two merged PRs, both deleted: done exit 0" "$AW" 'done' ru --merged
both_have() { git -C "$MR" show-ref --verify --quiet "refs/heads/$1" && on_origin "$1"; }
env -C "$MR" "$AW" new ps --no-start >/dev/null 2>&1 && git -C "$MR" checkout -q -b ps-alice && echo a > "$MR/ps-alice.txt"
git -C "$MR" add ps-alice.txt && "${GC[@]}" -C "$MR" commit -qm alice && git -C "$MR" checkout -q main && git -C "$MR" push -q origin ps-alice
git -C "$(wt ps)" merge -q --ff-only ps-alice && git -C "$(wt ps)" branch -q -c worktree-ps ps-keep && work ps ps.txt
git -C "$(wt ps)" push -q origin worktree-ps && merge_pr 79 ps-alice && merge_pr 80 worktree-ps
t "branches between HEAD and the trunk that this worktree did not write: done exit 0" "$AW" 'done' ps --merged
t "...a clone's branch merged in survives here and on origin" both_have ps-alice
t "...and a copy of worktree-<slug> survives" has_branch ps-keep
env -C "$MR" "$AW" new cr --no-start >/dev/null 2>&1 && git -C "$MR" branch -q cr-release main && git -C "$MR" push -q origin cr-release
git -C "$(wt cr)" checkout -q cr-release
t "a shared branch checked out with no commit here: done exit 0" "$AW" 'done' cr --merged
t "...it survives here and on origin" both_have cr-release
env -C "$MR" "$AW" new rp --no-start >/dev/null 2>&1 && git -C "$(wt rp)" checkout -q -b rp-topic && work rp rp.txt && git -C "$(wt rp)" push -q origin rp-topic
git -C "$(wt rp)" checkout -q worktree-rp && git -C "$MR" branch -q -f rp-topic main && git -C "$MR" push -q -f origin rp-topic
git -C "$(wt rp)" checkout -q rp-topic
t "a written branch repointed since and checked out again: done exit 0" "$AW" 'done' rp --merged
t "...it survives here and on origin" both_have rp-topic
env -C "$MR" "$AW" new fx --no-start >/dev/null 2>&1 && git -C "$(wt fx)" checkout -q --detach && work fx fx.txt && echo more >> "$(wt fx)/fx.txt"
"${GC[@]}" -C "$(wt fx)" commit -qam "fixup! fx.txt" && git -C "$(wt fx)" switch -q -c fx-feat
GIT_SEQUENCE_EDITOR=true "${GC[@]}" -C "$(wt fx)" rebase -q -i --autosquash main && git -C "$(wt fx)" push -q origin fx-feat
merge_pr 81 fx-feat && git -C "$(wt fx)" switch -q worktree-fx
t "a detached commit and its fixup, a branch started on them, autosquashed and merged: done exit 0" "$AW" 'done' fx --merged
env -C "$MR" "$AW" new ry --no-start >/dev/null 2>&1 && git -C "$MR" checkout -q -b ry-source && for f in ry-one ry-two; do
  echo "$f" > "$MR/$f.txt" && git -C "$MR" add "$f.txt" && "${GC[@]}" -C "$MR" commit -qm "$f"; done
git -C "$MR" checkout -q main && bump ry && git -C "$(wt ry)" switch -q --detach ry-source && "${GC[@]}" -C "$(wt ry)" rebase -q --merge main
RY=$(git -C "$(wt ry)" rev-parse HEAD) && git -C "$(wt ry)" switch -q --detach HEAD^ && git -C "$(wt ry)" switch -q -c ry-replay "$RY"
bump ry && "${GC[@]}" -C "$(wt ry)" rebase -q --merge main && git -C "$MR" merge -q --ff-only ry-replay && git -C "$MR" push -q origin main
git -C "$(wt ry)" switch -q --detach main
refused "a detached rebase's interior commit, its tip branched and rebased again, refuses" "would drop the last ref" "$AW" 'done' ry --merged
env -C "$MR" "$AW" new rq --no-start >/dev/null 2>&1 && work rq rq1.txt && git -C "$(wt rq)" branch -q rq-keep && bump rq
"${GC[@]}" -C "$(wt rq)" rebase -q main && git -C "$MR" merge -q --ff-only worktree-rq && git -C "$MR" push -q origin main
git -C "$(wt rq)" checkout -q -b rq-done main && git -C "$MR" branch -q -D worktree-rq && git -C "$MR" branch -q --no-track worktree-rq main
git -C "$MR" push -q origin worktree-rq
t "worktree-<slug> rebased and landed, then recreated: done exit 0" "$AW" 'done' rq --merged
t "...the recreated branch survives here and on origin" both_have worktree-rq
env -C "$MR" "$AW" new rh --no-start >/dev/null 2>&1 && work rh rh1.txt && work rh rh2.txt && bump rh && "${GC[@]}" -C "$(wt rh)" rebase -q --merge main
git -C "$(wt rh)" switch -q --detach && git -C "$(wt rh)" reset -q --hard HEAD^ && git -C "$(wt rh)" switch -q worktree-rh && git -C "$(wt rh)" reset -q --hard main
t "a detached reset inside a rebased branch, then a branch reset: done exit 0" "$AW" 'done' rh --merged
env -C "$MR" "$AW" new tp --no-start >/dev/null 2>&1 && git -C "$(wt tp)" switch -q -c tp-topic && work tp tp.txt && git -C "$(wt tp)" push -q -u origin tp-topic
merge_pr 82 tp-topic && git -C "$(wt tp)" push -q origin :tp-topic && git -C "$(wt tp)" switch -q worktree-tp && git -C "$(wt tp)" branch -q -D tp-topic
git -C "$(wt tp)" branch -q tp-topic main
t "a merged branch deleted, then its name recreated: done exit 0" "$AW" 'done' tp --merged
env -C "$MR" "$AW" new ia --no-start >/dev/null 2>&1 && work ia ia1.txt && bump ia && "${GC[@]}" -C "$(wt ia)" rebase -q main
git -C "$(wt ia)" push -q origin worktree-ia && merge_pr 83 worktree-ia && git -C "$(wt ia)" checkout -q -b ia-arc2 main && work ia ia2.txt
git -C "$(wt ia)" push -q origin ia-arc2 && merge_pr 84 ia-arc2 && git -C "$(wt ia)" branch -q -D worktree-ia
t "the first arc rebased on worktree-<slug>, merged and deleted, a second merged: done exit 0" "$AW" 'done' ia --merged
env -C "$MR" "$AW" new hv --no-start >/dev/null 2>&1 && work hv hv1.txt && git -C "$(wt hv)" checkout -q -b hv-feat && work hv hv2.txt
git -C "$(wt hv)" push -q origin hv-feat && merge_pr 85 hv-feat && git -C "$(wt hv)" checkout -q worktree-hv
t "HEAD inside the head of a branch's merged PR proven after it: done exit 0" "$AW" 'done' hv --merged
env -C "$MR" "$AW" new hc --no-start >/dev/null 2>&1 && git -C "$(wt hc)" branch -q -c worktree-hc hc-copy && git -C "$(wt hc)" checkout -q hc-copy
work hc hc.txt && git -C "$(wt hc)" push -q origin hc-copy && merge_pr 86 hc-copy
git -C "$(wt hc)" checkout -q worktree-hc && git -C "$(wt hc)" merge -q --ff-only hc-copy
t "worktree-<slug> fast-forwarded to a merged copy: done exit 0" "$AW" 'done' hc --merged
env -C "$MR" "$AW" new pm --no-start >/dev/null 2>&1 && git -C "$MR" checkout -q -b pm-base && echo b > "$MR/pm-base.txt"
git -C "$MR" add pm-base.txt && "${GC[@]}" -C "$MR" commit -qm pm-base && PM=$(git -C "$MR" rev-parse HEAD) && git -C "$MR" checkout -q main && bump pm
git -C "$(wt pm)" checkout -q -b pm-side "$PM" && "${GC[@]}" -C "$(wt pm)" pull -q --no-rebase --no-edit "file://$GB" main
git -C "$(wt pm)" push -q origin pm-side && merge_pr 87 pm-side && git -C "$(wt pm)" checkout -q worktree-pm
t "a branch whose one commit here is a merge pulled from a URL: done exit 0" "$AW" 'done' pm --merged
tn "...it goes, as this worktree's" has_branch pm-side
env -C "$MR" "$AW" new ni --no-start >/dev/null 2>&1 && work ni ni.txt && GIT_SEQUENCE_EDITOR=true "${GC[@]}" -C "$(wt ni)" rebase -q -i main
git -C "$(wt ni)" push -q origin worktree-ni && merge_pr 88 worktree-ni
t "an interactive rebase that changed nothing: done exit 0" "$AW" 'done' ni --merged
tn "...worktree-<slug> still goes" has_branch worktree-ni
env -C "$MR" "$AW" new lr --no-start >/dev/null 2>&1 && git -C "$(wt lr)" checkout -q -b lr-topic && work lr lr.txt && git -C "$(wt lr)" checkout -q worktree-lr
git -C "$MR" branch -q -f lr-topic main && work lr lr2.txt
LR=$("$AW" 'done' lr --merged 2>&1) && echo "FAIL  ...lr unexpectedly succeeded"
t "a refusal reports no branch as left alone" bash -c 'case "$1" in *"left alone"*) exit 1 ;; *"not proven merged"*) exit 0 ;; *) exit 1 ;; esac' _ "$LR"
t "--help prints the whole header" bash -c '"$1" --help | grep -q "an authenticated gh"' _ "$AW"
env -C "$MR" "$AW" new ub --no-start >/dev/null 2>&1 && git -C "$(wt ub)" checkout -q --orphan ub-unborn
refused "an unborn branch refuses" "has no commit" "$AW" 'done' ub --merged
if git init -q --ref-format=reftable "$S/rft" 2>/dev/null; then
  "${GC[@]}" -C "$S/rft" commit -q --allow-empty -m base && env -C "$S/rft" "$AW" new rf --no-start >/dev/null 2>&1
  refused "a reftable repository refuses, naming why" "reftable" "$AW" 'done' rf --merged
else
  echo "skip  reftable: git $(git version | cut -d' ' -f3) cannot make one"
fi

env -C "$MR" "$AW" new ot --no-start >/dev/null 2>&1 && git -C "$(wt ot)" checkout -q --ignore-other-worktrees main
refused "a worktree on the trunk itself refuses" "on the trunk branch itself" "$AW" 'done' ot --merged
git -C "$(wt ot)" checkout -q worktree-ot
merged_wt dp 48
git -C "$(wt dp)" checkout -q --detach
t "detached inside a merged PR: done exit 0" "$AW" 'done' dp --merged
env -C "$MR" "$AW" new dn --no-start >/dev/null 2>&1 && work dn dn.txt && git -C "$(wt dn)" checkout -q --detach
refused "detached on unmerged work refuses" "is not on origin/main nor inside a merged PR" "$AW" 'done' dn --merged

merged_wt mv 49
git -C "$(wt mv)" checkout -q -b mv-sib main && work mv mvs.txt && git -C "$(wt mv)" checkout -q worktree-mv
git -C "$MR" merge -q --ff-only mv-sib && git -C "$MR" push -q origin main
refused "a written branch moved during the GitHub check" "mv-sib moved while" \
  env GH_HOOK="git -C '$MR' update-ref refs/heads/mv-sib $(git -C "$MR" rev-parse worktree-mv)" "$AW" 'done' mv --merged
merged_wt ou 50
refused "origin's URL changed during the GitHub check" "origin's URL changed during the run" \
  env GH_HOOK="git -C '$MR' config remote.origin.pushurl git@github.com:o/other.git" "$AW" 'done' ou --merged
git -C "$MR" config --unset remote.origin.pushurl

# A worktree's submodule repositories die with it, so one that holds any is
# left alone even though the superproject is clean and merged.
FILE_OK=(-c protocol.file.allow=always)
git init -q --bare -b main "$S/sub.git"
git clone -q "$S/sub.git" "$S/subsrc" 2>/dev/null
echo lib > "$S/subsrc/lib.txt" && git -C "$S/subsrc" add lib.txt \
  && "${GC[@]}" -C "$S/subsrc" commit -qm lib && git -C "$S/subsrc" push -q origin HEAD:main
git -C "$MR" "${FILE_OK[@]}" submodule --quiet add "$S/sub.git" vendor >/dev/null 2>&1
"${GC[@]}" -C "$MR" commit -qm "add submodule" && git -C "$MR" push -q origin main
env -C "$MR" "$AW" new subm --no-start >/dev/null 2>&1
git -C "$(wt subm)" "${FILE_OK[@]}" submodule --quiet update --init >/dev/null 2>&1
refused "submodule: a worktree holding one is not removed" "git would not remove" "$AW" 'done' subm --merged
t "submodule: refusal removed nothing" test -d "$(wt subm)/vendor"
t "submodule: branch and row survive the refusal" bash -c "git -C \"$MR\" show-ref --verify --quiet refs/heads/worktree-subm && grep -q '^| subm |' \"$AGENTS_DIR/workspaces.md\""

# --- prune on list ---
env -C "$REPO" "$AW" new gone-task --no-start >/dev/null 2>&1
rm -rf "$REPO/.claude/worktrees/gone-task"
"$AW" list >/dev/null 2>&1
t "prune: stale row dropped on list" bash -c "! grep -q '^| gone-task |' \"$AGENTS_DIR/workspaces.md\""

# --- lock: dead-owner reclaim ---
mkdir "$AGENTS_DIR/.workspaces.lock"
echo "4194000 $(hostname)" > "$AGENTS_DIR/.workspaces.lock/owner"   # surely-dead pid
t "lock: dead local owner reclaimed" "$AW" list
# --- lock: live/foreign lock times out ---
mkdir -p "$AGENTS_DIR/.workspaces.lock"
echo "$$ not-this-host" > "$AGENTS_DIR/.workspaces.lock/owner"
tn "lock: foreign-host lock times out (~10s)" "$AW" list
rm -rf "$AGENTS_DIR/.workspaces.lock"
# The hostname stub hands the dead owner's lock to a live holder between the waiter's read and its
# liveness check, then holds the waiter at its next call while the lock is sampled.
LA="$S/agents-lk"; LD="$LA/.workspaces.lock"; HN="$S/hn"; mkdir -p "$LA" "$HN" "$S/lk-wt"
printf '| slug | repo | branch | plan | status | updated | path |\n|---|---|---|---|---|---|---|\n| lk | r | worktree-lk | p | before | t | %s |\n' "$S/lk-wt" > "$LA/workspaces.md"
cat > "$HN/hostname" <<'STUB'
#!/bin/sh
n=$(($(cat "$HN/n" 2>/dev/null || echo 0) + 1)); echo "$n" > "$HN/n"
[ "$n" = 1 ] && echo "$HN_LIVE smokehost" > "$HN_LD/owner"
if [ "$n" = 2 ]; then : > "$HN/ready"; while [ ! -e "$HN/go" ]; do sleep 0.05; done; fi
echo smokehost
STUB
chmod +x "$HN/hostname"; sleep 300 & LIVE=$!
mkdir "$LD"; echo "4194000 smokehost" > "$LD/owner"
env PATH="$HN:$PATH" AGENTS_DIR="$LA" HN="$HN" HN_LIVE="$LIVE" HN_LD="$LD" "$AW" status lk after > /dev/null 2>&1 & W=$!
for _ in $(seq 100); do [ -e "$HN/ready" ] && break; sleep 0.1; done
held="$(cat "$LD/owner" 2>/dev/null)|$(grep -c '| after |' "$LA/workspaces.md")"
kill "$LIVE"; wait "$LIVE" 2>/dev/null; : > "$HN/go"; wait "$W"; rc=$?
t "lock: a live holder's lock read as dead is never taken (no lost update), then taken once dead" \
  test "$held|$rc|$(grep -c '| after |' "$LA/workspaces.md")" = "$LIVE smokehost|0|0|1"

# Under a Gemini worker on the subscription, HOME is the subscription home; the manifest belongs in the home above it.
GH="$S/gh"
mkdir -p "$GH/.gemini-accounts/sub"
(cd "$S" && env -u AGENTS_DIR HOME="$GH/.gemini-accounts/sub/" GEMINI_WORKER=1 "$AW" list) > /dev/null 2>&1
t "gemini worker: the manifest lands in the home above the subscription home" sh -c '[ -d "$0/.agents" ] && [ ! -e "$0/.gemini-accounts/sub/.agents" ]' "$GH"
(cd "$S" && env -u AGENTS_DIR -u GEMINI_WORKER HOME="$GH/.gemini-accounts/sub" "$AW" list) > /dev/null 2>&1
t "...and only under a Gemini worker" test -d "$GH/.gemini-accounts/sub/.agents"
t "gemini worker: a subscription home with nothing above it is refused" sh -c 'out=$(cd / && env -u AGENTS_DIR HOME=/.gemini-accounts/sub GEMINI_WORKER=1 "$0" list 2>&1)
  [ $? = 1 ] && [ "$out" = "agent-worktree: HOME is a Gemini subscription home with nothing above it: /.gemini-accounts/sub" ]' "$AW"

echo ""
if [ "$FAIL" = 0 ]; then echo "ALL SMOKE TESTS PASSED"; else echo "SMOKE FAILURES PRESENT"; exit 1; fi
