# shellcheck shell=bash disable=SC2034 # the AW_* results are read by bin/agent-worktree, which sources this file
# The deletion rule and the pre-removal checks of bin/agent-worktree's `done`, which sources this file through its own
# physical path. Bash 3.2 syntax and BSD tools: the smoke runs on stock macOS too. A branch tip may go only when it is
# on origin's trunk, or inside the head of a PR from origin's own GitHub repository merged into that trunk.

AW_OID='^[0-9a-f]{40}([0-9a-f]{24})?$'
AW_NAME='^[A-Za-z0-9_-][A-Za-z0-9._-]*$'

aw_lower() { printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]'; }

# aw_github <url>: prints <owner>/<repo> for the git@, ssh:// and https:// github.com forms, else fails.
aw_github() {
  local p o r
  case "$1" in
    git@github.com:*) p=${1#git@github.com:} ;;
    ssh://git@github.com/*) p=${1#ssh://git@github.com/} ;;
    https://github.com/*) p=${1#https://github.com/} ;;
    *) return 1 ;;
  esac
  p=${p%.git} o=${p%%/*} r=${p#*/}
  [[ $o =~ $AW_NAME ]] && [[ $r =~ $AW_NAME ]] || return 1
  printf '%s/%s\n' "$o" "$r"
}

# aw_origin <root>: AW_FETCH_URL and AW_PUSH_URL are origin's one effective URL each, as fetch and push resolve them
# (insteadOf, pushInsteadOf and pushurl applied). AW_REMOTE_OK=1 when both name one repository: the same github.com
# repository, or the same string. AW_REPO=<owner>/<repo> when that repository is on github.com. AW_REMOTE_WHY says why not.
aw_origin() {
  local f p fr pr
  AW_FETCH_URL="" AW_PUSH_URL="" AW_REMOTE_OK=0 AW_REPO="" AW_REMOTE_WHY=""
  { f=$(git -C "$1" remote get-url --all origin 2>/dev/null) && p=$(git -C "$1" remote get-url --push --all origin 2>/dev/null); } \
    || { AW_REMOTE_WHY="origin has no URL"; return 0; }
  case "$f$p" in *$'\n'*) AW_REMOTE_WHY="origin has more than one URL"; return 0 ;; esac
  AW_FETCH_URL=$f AW_PUSH_URL=$p
  fr=$(aw_github "$f") || fr=""
  pr=$(aw_github "$p") || pr=""
  if [ -n "$fr" ] && [ "$(aw_lower "$fr")" = "$(aw_lower "$pr")" ]; then
    AW_REMOTE_OK=1 AW_REPO=$fr
  elif [ -z "$fr" ] && [ -z "$pr" ] && [ "$f" = "$p" ]; then
    AW_REMOTE_OK=1 AW_REMOTE_WHY="origin is not a github.com repository"
  else
    AW_REMOTE_WHY="origin fetches from $f but pushes to $p"
  fi
}

# aw_origin_same <root>: origin still resolves to the URLs aw_origin read. Run right before each network call, since
# every call goes through the name `origin` (a literal URL would be rewritten again by pushInsteadOf).
aw_origin_same() {
  local f p
  f=$(git -C "$1" remote get-url --all origin 2>/dev/null) && p=$(git -C "$1" remote get-url --push --all origin 2>/dev/null) \
    && [ "$f" = "$AW_FETCH_URL" ] && [ "$p" = "$AW_PUSH_URL" ]
}

# aw_trunk <root> [<name>]: AW_DEFAULT is origin's default branch, read now (a cached origin/HEAD can be stale);
# AW_TRUNK the branch proven against (<name>, else the default); AW_TRUNK_SHA its tip, fetched now and pinned. Only
# that tracking ref is written: `--refmap=` switches off the configured refspecs, which could move local branches.
aw_trunk() {
  local root="$1" g
  g=$(git -C "$root" rev-parse --path-format=absolute --git-common-dir) || return 1
  [ ! -e "$g/info/grafts" ] || { AW_WHY="the clone has info/grafts, which can fake ancestry"; return 1; }
  AW_DEFAULT=$(GIT_TERMINAL_PROMPT=0 git -C "$root" ls-remote --symref origin HEAD 2>/dev/null \
    | awk -F'\t' '$2 == "HEAD" && $1 ~ /^ref: refs\/heads\// { sub(/^ref: refs\/heads\//, "", $1); print $1; exit }') || true
  [ -n "$AW_DEFAULT" ] || { AW_WHY="can't read origin's default branch (offline, or pass --trunk <branch>)"; return 1; }
  AW_TRUNK=${2:-$AW_DEFAULT}
  { [ "$AW_TRUNK" != HEAD ] && git check-ref-format --branch "$AW_TRUNK" >/dev/null 2>&1; } \
    || { AW_WHY="--trunk needs an exact branch name: $AW_TRUNK"; return 1; }
  GIT_TERMINAL_PROMPT=0 git -C "$root" fetch --quiet --refmap= --no-prune --no-prune-tags --no-tags --no-recurse-submodules \
    origin "+refs/heads/$AW_TRUNK:refs/remotes/origin/$AW_TRUNK" 2>/dev/null \
    && AW_TRUNK_SHA=$(git -C "$root" rev-parse --verify --quiet "refs/remotes/origin/$AW_TRUNK^{commit}") \
    || { AW_WHY="can't fetch origin/$AW_TRUNK"; return 1; }
}

# aw_walk <worktree> <checked-out branch, or empty when detached>: reads the worktree's HEAD reflog newest first and
# prints `W <branch> <oid>` once per branch this worktree changed (oid: the newest commit it left there), and
# `O <oid>` for each commit HEAD held while detached. A checkout entry ("moving from A to B") puts HEAD back on A for
# the older entries. Inside a finished rebase, HEAD is detached but every commit ends on the rebased branch, so those
# entries are skipped; an amend's old commit was replaced on purpose. An expired or disabled reflog yields less.
aw_walk() {
  local log
  log=$(git -C "$1" rev-parse --path-format=absolute --git-path logs/HEAD) || return 1
  [ -f "$log" ] || return 0
  awk '{ l[NR] = $0 } END { for (i = NR; i > 0; i--) print l[i] }' "$log" | awk -v cur="$2" '
    function hex(s) { return (length(s) == 40 || length(s) == 64) && s ~ /^[0-9a-f]+$/ }
    function orphan(s) { if (s !~ /^0+$/ && !(s in sup) && !(s in seen)) { seen[s] = 1; print "O " s } }
    function wrote(b, s) { if (!(b in w)) { w[b] = 1; print "W " b " " s } }
    {
      t = index($0, "\t"); msg = t ? substr($0, t + 1) : ""
      split(t ? substr($0, 1, t - 1) : $0, f, " "); old = f[1]; new = f[2]
      if (msg ~ /^rebase( -i)? \((finish|abort)\): returning to refs\/heads\//) {
        sub(/^rebase( -i)? \((finish|abort)\): returning to refs\/heads\//, "", msg)
        if (cur != "") wrote(cur, new)
        rb = msg; inrb = 1; cur = ""
      } else if (inrb && msg ~ /^rebase( -i)? \(start\)/) {
        inrb = 0; cur = rb
      } else if (inrb) {
      } else if (msg ~ /^checkout: moving from /) {
        rest = substr(msg, 23); from = substr(rest, 1, index(rest, " to ") - 1)
        if (cur == "") orphan(new)
        if (hex(from)) { orphan(old); cur = "" } else cur = from
      } else if (msg == "" || msg == "reset: moving to HEAD") {
        if (cur == "") orphan(new)
      } else if (cur == "") {
        if (msg ~ /^commit \(amend\)/) sup[old] = 1
        else if (msg ~ /^reset:/) orphan(old)
        orphan(new)
      } else wrote(cur, new)
    }'
}

# aw_busy <worktree>: prints the operation in progress there (a rebase, merge, cherry-pick, revert or bisect), if any.
aw_busy() {
  local g f
  g=$(git -C "$1" rev-parse --path-format=absolute --git-dir 2>/dev/null) || { echo "an unreadable git dir"; return 0; }
  for f in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG; do
    [ ! -e "$g/$f" ] || { echo "$f"; return 0; }
  done
}

# aw_hidden <worktree>: fails when index tags hide edits from status: assume-unchanged (a lowercase tag) anywhere, or
# skip-worktree (S) outside a sparse checkout.
aw_hidden() {
  local tags
  tags=$(git -C "$1" ls-files -v 2>/dev/null | cut -c1 | LC_ALL=C sort -u | tr -d '\n') || return 1
  case "$tags" in *[abcdefghijklmnopqrstuvwxyz]*) return 1 ;; esac
  case "$tags" in *S*) [ "$(git -C "$1" config --bool core.sparseCheckout 2>/dev/null)" = true ] || return 1 ;; esac
}

# aw_live <worktree> <1|0>: prints the pid of each process whose cwd is the worktree or below it; with 1, the caller's
# own ancestors are spared, so a session resumed inside its worktree can run its own teardown. Fails when it cannot
# look: /proc must show this shell's own cwd, else lsof must succeed and list this shell.
aw_live() {
  local w spare=" " a out proc="${AW_PROC:-/proc}"   # AW_PROC: tests point it elsewhere to take the lsof path
  w=$(cd -P -- "$1" 2>/dev/null && pwd -P) || return 1
  if [ "$2" = 1 ]; then
    a=$(ps -o ppid= -p $$ 2>/dev/null | tr -d ' ') || a=""
    while [ -n "$a" ] && [ "$a" -gt 1 ] 2>/dev/null; do
      spare="$spare$a "
      a=$(ps -o ppid= -p "$a" 2>/dev/null | tr -d ' ') || a=""
    done
  fi
  if [ -n "$(readlink "$proc/$$/cwd" 2>/dev/null)" ]; then
    # One ls for every process: a readlink per pid costs a fork each while the manifest lock is held.
    # ls fails on every process it may not read (another user's), so its status says nothing.
    out=$(LC_ALL=C ls -l "$proc"/[0-9]*/cwd 2>/dev/null | sed -n 's#^[^/]* /proc/\([0-9][0-9]*\)/cwd -> #\1	#p') || true
  else
    out=$(lsof -nP -a -u "$(id -u)" -d cwd -Fpn 2>/dev/null) || return 1
    grep -qx "p$$" <<< "$out" || return 1
    out=$(printf '%s\n' "$out" | awk '/^p/ { p = substr($0, 2) } /^n/ { print p "\t" substr($0, 2) }')
  fi
  printf '%s\n' "$out" | while IFS="$(printf '\t')" read -r a c; do
    [ -n "$a" ] || continue
    case "$spare" in *" $a "*) continue ;; esac
    if [ "$c" = "$w" ] || [ "${c#"$w"/}" != "$c" ]; then echo "$a"; fi
  done
}

# aw_proof <root> <branch> <tip>: sets AW_KIND to `ancestry` (the tip is on the pinned trunk), `pr` (inside the head
# of the branch's own merged PR) or `via` (inside a PR head proven earlier in this run: a lower stack layer), with
# AW_PR and AW_H; else AW_KIND is empty and AW_WHY says why. Each proven head joins AW_HEADS ("<n> <oid>" lines).
aw_proof() {
  local root="$1" b="$2" tip="$3" out n st url base head oid cross mc why="" h
  AW_KIND="" AW_PR="" AW_H="" AW_WHY=""
  if git -C "$root" merge-base --is-ancestor "$tip" "$AW_TRUNK_SHA" 2>/dev/null; then AW_KIND=ancestry; return 0; fi
  if [ -z "$AW_REPO" ]; then
    why="not on origin/$AW_TRUNK, and no GitHub proof: $AW_REMOTE_WHY"
  elif ! command -v gh >/dev/null 2>&1; then
    why="not on origin/$AW_TRUNK, and no GitHub proof: gh not found"
  elif ! aw_origin_same "$root"; then
    why="origin's URL changed during the run"
  elif ! out=$(GH_PROMPT_DISABLED=1 gh pr list --repo="github.com/$AW_REPO" --head="$b" --base="$AW_TRUNK" --state=merged \
      --limit=100 --json number,state,url,baseRefName,headRefName,headRefOid,isCrossRepository,mergeCommit \
      --jq '.[] | [(.number | tostring), .state, .url, .baseRefName, .headRefName, .headRefOid,
        (.isCrossRepository | tostring), (.mergeCommit.oid // "")] | join("\u001f")' 2>/dev/null); then
    why="not on origin/$AW_TRUNK, and GitHub proof unavailable (gh failed)"
  else
    while IFS=$'\x1f' read -r n st url base head oid cross mc; do
      [ -n "$n$st" ] || continue
      if ! [[ $n =~ ^[0-9]+$ ]]; then why="PR number '$n' is not a number"
      elif [ "$st" != MERGED ] || [ "$base" != "$AW_TRUNK" ] || [ "$head" != "$b" ]; then
        why="PR #$n is $st from $head into $base, not MERGED from $b into $AW_TRUNK"
      elif [ "$cross" != false ]; then why="PR #$n comes from a fork"
      elif [ "$(aw_lower "$url")" != "$(aw_lower "https://github.com/$AW_REPO/pull/$n")" ]; then
        why="PR #$n belongs to another repository ($url)"
      elif ! [[ $oid =~ $AW_OID ]] || ! [[ $mc =~ $AW_OID ]]; then why="PR #$n has no head or merge commit"
      elif ! git -C "$root" merge-base --is-ancestor "$mc" "$AW_TRUNK_SHA" 2>/dev/null; then
        why="PR #$n's merge commit ${mc:0:9} is not on origin/$AW_TRUNK"
      elif ! aw_pull_head "$root" "$n" "$oid"; then why="origin's refs/pull/$n/head is not ${oid:0:9}"
      elif ! git -C "$root" merge-base --is-ancestor "$tip" "$oid" 2>/dev/null; then
        why="PR #$n's head ${oid:0:9} does not hold ${tip:0:9}"
      else
        AW_KIND=pr AW_PR=$n AW_H=$oid AW_HEADS="${AW_HEADS:+$AW_HEADS$'\n'}$n $oid"
        return 0
      fi
    done <<< "$out"
    [ -n "$why" ] || why="not on origin/$AW_TRUNK, and no merged PR from $b into $AW_TRUNK"
  fi
  while read -r n h; do
    [ -n "$h" ] && git -C "$root" merge-base --is-ancestor "$tip" "$h" 2>/dev/null || continue
    AW_KIND=via AW_PR=$n AW_H=$h
    return 0
  done <<< "${AW_HEADS:-}"
  AW_WHY=$why
}

# aw_pull_head <root> <n> <oid>: origin's refs/pull/<n>/head is exactly <oid> (ls-remote matches suffixes, so the ref
# must be the one row and exactly that name), and the commit is here, fetched from that ref when missing.
aw_pull_head() {
  local root="$1" ref="refs/pull/$2/head" row
  aw_origin_same "$root" || return 1
  row=$(GIT_TERMINAL_PROMPT=0 git -C "$root" ls-remote origin "$ref" 2>/dev/null) || return 1
  [ "$row" = "$3	$ref" ] || return 1
  git -C "$root" cat-file -e "$3^{commit}" 2>/dev/null && return 0
  GIT_TERMINAL_PROMPT=0 git -C "$root" fetch --quiet --no-tags --no-recurse-submodules --no-write-fetch-head --refmap= \
    origin "$ref" 2>/dev/null && git -C "$root" cat-file -e "$3^{commit}" 2>/dev/null
}

# aw_lost <root> <worktree> <doomed branch>...: prints the commits removing the worktree would leave on no ref: those
# HEAD held while detached (AW_ORPHANS, and AW_DETACHED, a detached HEAD itself) and the tips of its private refs
# (refs/worktree, refs/bisect and refs/rewritten die with it), minus what the trunk, a proven PR head, a surviving
# branch, a remote-tracking ref or a tag reaches. Fails when it cannot tell.
aw_lost() {
  local root="$1" wt="$2" o list="" priv
  shift 2
  priv=$(git -C "$wt" for-each-ref --format='%(objectname)' refs/worktree refs/bisect refs/rewritten 2>/dev/null) || return 1
  for o in $AW_ORPHANS $priv ${AW_DETACHED:-}; do
    git -C "$root" cat-file -e "$o^{commit}" 2>/dev/null && list="$list $o"
  done
  [ -n "$list" ] || return 0
  local ex=() exr=() b
  for b in "$@"; do ex+=("--exclude=$b"); exr+=("--exclude=origin/$b"); done
  # shellcheck disable=SC2046,SC2086  # oids: one word each
  git -C "$root" rev-list $list --not "$AW_TRUNK_SHA" $(printf '%s\n' "${AW_HEADS:-}" | cut -s -d' ' -f2) \
    ${ex[@]+"${ex[@]}"} --branches ${exr[@]+"${exr[@]}"} --remotes --tags
}
