# shellcheck shell=bash disable=SC2034 # the AW_* results are read by bin/agent-worktree, which sources this file
# The deletion rule and pre-removal checks of agent-worktree's `done`. Bash 3.2 and BSD tools: CI runs it on stock macOS.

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
  p=${p%.git}
  case "$p" in */*) ;; *) return 1 ;; esac
  o=${p%%/*} r=${p#*/}
  [[ $o =~ $AW_NAME ]] && [[ $r =~ $AW_NAME ]] || return 1
  printf '%s/%s\n' "$o" "$r"
}

# aw_url <root> [--push]: origin's effective URL (insteadOf, pushInsteadOf and pushurl applied); fails unless there is
# exactly one and it is not empty. The trailing `.` keeps an empty last URL from vanishing in the substitution.
aw_url() {
  local u
  u=$(git -C "$1" remote get-url ${2:+"$2"} --all origin 2>/dev/null && echo .) || return 1
  u=${u%.}; u=${u%$'\n'}
  case "$u" in "" | *$'\n'*) return 1 ;; esac
  printf '%s\n' "$u"
}

# aw_origin <root>: AW_REPO=<owner>/<repo> when origin fetches from and pushes to one github.com repository.
# AW_REMOTE_OK=1 when, besides, its fetch refspecs map each branch to refs/remotes/origin/<same name>: a push that
# deletes a branch also deletes the local ref the refspec maps it to. AW_REMOTE_WHY says why not.
aw_origin() {
  local f p fr pr r src fs
  AW_FETCH_URL="" AW_PUSH_URL="" AW_REMOTE_OK=0 AW_REPO="" AW_REMOTE_WHY=""
  { f=$(aw_url "$1") && p=$(aw_url "$1" --push); } || { AW_REMOTE_WHY="origin needs exactly one fetch and one push URL"; return 0; }
  AW_FETCH_URL=$f AW_PUSH_URL=$p
  fr=$(aw_github "$f") || fr=""
  pr=$(aw_github "$p") || pr=""
  [ -n "$fr" ] && [ -n "$pr" ] || { AW_REMOTE_WHY="origin is not a github.com repository"; return 0; }
  [ "$(aw_lower "$fr")" = "$(aw_lower "$pr")" ] || { AW_REMOTE_WHY="origin fetches from $f but pushes to $p"; return 0; }
  AW_REPO=$fr
  fs=$(git -C "$1" config --get-all remote.origin.fetch 2>/dev/null) \
    || { [ $? = 1 ] && fs=""; } || { AW_REMOTE_WHY="can't read origin's fetch refspecs"; return 0; }
  while read -r r; do
    r=${r#+} src=${r%%:*}
    case "$r" in "" | ^* | "$src") continue ;; esac
    case "$src" in refs/heads/*) [ "${r#*:}" != "refs/remotes/origin/${src#refs/heads/}" ] || continue ;; esac
    AW_REMOTE_WHY="origin's fetch refspec $r maps a branch outside refs/remotes/origin/"; return 0
  done <<< "$fs"
  AW_REMOTE_OK=1
}

# aw_origin_same <root>: origin still resolves to the URLs aw_origin read. Run right before each network call, since
# every call goes through the name `origin` (a literal URL would be rewritten again by pushInsteadOf).
aw_origin_same() {
  [ -n "$AW_FETCH_URL" ] && [ "$(aw_url "$1")" = "$AW_FETCH_URL" ] && [ "$(aw_url "$1" --push)" = "$AW_PUSH_URL" ]
}

# aw_trunk <root> [<name>]: AW_DEFAULT is origin's default branch, read now (a cached origin/HEAD can be stale);
# AW_TRUNK the branch proven against (<name>, else the default); AW_TRUNK_SHA its tip, fetched now and pinned. Only
# that tracking ref is written, and only forward: `--refmap=` switches off the configured refspecs, which could move
# local branches, and a rewritten trunk refuses rather than drop the old tip's last ref here.
aw_trunk() {
  local root="$1" g out
  AW_WHY="can't read the clone's git dir"
  g=$(git -C "$root" rev-parse --path-format=absolute --git-common-dir) || return 1
  [ ! -e "$g/info/grafts" ] || { AW_WHY="the clone has info/grafts, which can fake ancestry"; return 1; }
  out=$(GIT_TERMINAL_PROMPT=0 git -C "$root" ls-remote --symref origin HEAD 2>/dev/null) \
    || { AW_WHY="can't read origin's default branch (offline?)"; return 1; }
  AW_DEFAULT=$(awk -F'\t' '$2 == "HEAD" && $1 ~ /^ref: refs\/heads\// { sub(/^ref: refs\/heads\//, "", $1); print $1; exit }' <<< "$out")
  [ -n "$AW_DEFAULT" ] || { AW_WHY="origin names no default branch"; return 1; }
  AW_TRUNK=${2:-$AW_DEFAULT}
  { [ "$AW_TRUNK" != HEAD ] && git check-ref-format --branch "$AW_TRUNK" >/dev/null 2>&1; } \
    || { AW_WHY="--trunk needs an exact branch name: $AW_TRUNK"; return 1; }
  GIT_TERMINAL_PROMPT=0 git -C "$root" fetch --quiet --refmap= --no-prune --no-prune-tags --no-tags --no-recurse-submodules \
    --no-write-fetch-head origin "refs/heads/$AW_TRUNK:refs/remotes/origin/$AW_TRUNK" 2>/dev/null \
    && AW_TRUNK_SHA=$(git -C "$root" rev-parse --verify --quiet "refs/remotes/origin/$AW_TRUNK^{commit}") \
    || { AW_WHY="can't fetch origin/$AW_TRUNK (offline, or it no longer fast-forwards from the copy here)"; return 1; }
}

# aw_walk <worktree> <checked-out branch, or empty when detached>: reads the worktree's HEAD reflog newest first and
# prints `W <branch> <oid>` once per branch this worktree changed (oid: the newest commit it left there), `w <branch>
# <oid>` for the last commit of each older stretch on that branch, `O <oid>` for each commit HEAD held while
# detached, and `G <branch> <old> <new>` where an amend, a reset or a finished rebase replaced that branch's tip
# (after the entry's own write, so it never covers the tip it kept). An
# entry that left HEAD where it was writes nothing. A checkout entry ("moving from A to B") puts HEAD back on A for the
# older entries. Whole rebase spans are skipped, detached entries included: a finished rebase leaves its result on the
# branch, an aborted one discards on purpose. A rebase start, or the `rebase: checkout <b>` of one that found <b> up to
# date, logs what HEAD held, which was on <b> only if it was <b>'s own tip (the finish line in <b>'s reflog, or the
# abort's return, names that); otherwise it is a loss candidate and the older entries read as detached. An expired
# reflog yields less.
aw_walk() {
  local log common
  [ "$(git -C "$1" config --get extensions.refStorage 2>/dev/null)" != reftable ] || return 1   # no logs/HEAD to read
  log=$(git -C "$1" rev-parse --path-format=absolute --git-path logs/HEAD) || return 1
  common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir) || return 1
  [ -f "$log" ] || return 0
  # A rebase's prefix is GIT_REFLOG_ACTION's (`rebase`, `pull --rebase`, ...): `pull` logs the start and a later
  # `rebase --continue` the finish, so both ends match any prefix. An unclosed span fails rather than hide what is older.
  awk '{ l[NR] = $0 } END { for (i = NR; i > 0; i--) print l[i] }' "$log" | awk -v cur="$2" -v logs="$common/logs" '
    function hex(s) { return (length(s) == 40 || length(s) == 64) && s ~ /^[0-9a-f]+$/ }
    function held(b, s, n,   p, l, ok) {
      p = logs "/refs/heads/" b; ok = 0
      while ((getline l < p) > 0) if (index(l, s " " n " ") == 1 && index(l, "(finish): refs/heads/" b " onto ")) ok = 1
      close(p); return ok
    }
    function orphan(s) { if (s !~ /^0+$/ && !(s in sup) && !(s in seen)) { seen[s] = 1; print "O " s } }
    function wrote(b, s) {
      if (!(b in w)) { w[b] = 1; fresh = 0; print "W " b " " s }
      else if (fresh) { fresh = 0; print "w " b " " s }
    }
    {
      t = index($0, "\t"); msg = t ? substr($0, t + 1) : ""
      split(t ? substr($0, 1, t - 1) : $0, f, " "); old = f[1]; new = f[2]
      if (msg ~ /^[^:]* \((finish|abort)\): returning to refs\/heads\//) {
        fin = msg ~ /^[^:]* \(finish\)/; rbend = new; rbto = cur
        sub(/^[^:]* \((finish|abort)\): returning to refs\/heads\//, "", msg)
        rb = msg; inrb = 1; cur = ""
      } else if (inrb && msg ~ /^[^:]* \(start\): checkout /) {
        inrb = 0
        if (fin && rbend != old && rbto != "") wrote(rbto, rbend)
        if (old == rbend || (fin && held(rb, old, rbend))) {
          if (fin && rbend != old) print "G " rb " " old " " rbend
          cur = rb; fresh = 1
        } else { orphan(old); cur = "" }
      } else if (inrb) {
      } else if (msg ~ /^rebase[^:(]*: checkout / && old != new) {
        if (cur == "") orphan(new)
        orphan(old); cur = ""
      } else if (msg ~ /^checkout: moving from /) {
        rest = substr(msg, 23); from = substr(rest, 1, index(rest, " to ") - 1)
        if (cur == "") orphan(new)
        if (hex(from)) { orphan(old); cur = "" } else cur = from
        fresh = 1
      } else if (msg == "" || msg == "reset: moving to HEAD") {
        if (cur == "") orphan(new)
      } else if (cur == "") {
        if (msg ~ /^commit \(amend\)/ && old != new) sup[old] = 1
        else if (msg ~ /^reset:/) orphan(old)
        orphan(new)
      } else if (old != new) {
        wrote(cur, new)
        if (msg ~ /^commit \(amend\)/ || msg ~ /^reset:/) print "G " cur " " old " " new
      }
    }
    END { if (inrb) exit 1 }'
}

# aw_busy <worktree>: prints the operation in progress there (a rebase, merge, cherry-pick, revert or bisect), if any.
# `sequencer` outlives CHERRY_PICK_HEAD when a multi-commit pick stops and the user commits the resolution.
aw_busy() {
  local g f
  g=$(git -C "$1" rev-parse --path-format=absolute --git-dir 2>/dev/null) || { echo "an unreadable git dir"; return 0; }
  for f in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD sequencer BISECT_LOG; do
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
# look: the /proc listing, else lsof's, must show this shell.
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
  out=""
  if [ -n "$(readlink "$proc/$$/cwd" 2>/dev/null)" ]; then
    # One ls for every process: a readlink per pid costs a fork each while the manifest lock is held. ls fails on
    # every process it may not read (another user's), so its status says nothing; a listing without this shell in it
    # was not parsed (QUOTING_STYLE and the like change the format) and is not trusted.
    out=$(QUOTING_STYLE=literal LC_ALL=C ls -l "$proc"/[0-9]*/cwd 2>/dev/null \
      | sed -n 's#^[^/]* [^ ]*/\([0-9][0-9]*\)/cwd -> #\1	#p') || true
    grep -q "^$$"$'\t' <<< "$out" || out=""
  fi
  if [ -z "$out" ]; then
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
      elif ! aw_pull_head "$root" "$n" "$oid"; then why=$AW_PULL_WHY
      elif ! git -C "$root" merge-base --is-ancestor "$tip" "$oid" 2>/dev/null; then
        why="PR #$n's head ${oid:0:9} does not hold ${tip:0:9}"
      else
        AW_KIND=pr AW_PR=$n AW_H=$oid AW_HEADS="$AW_HEADS$n $oid"$'\n'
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
# must be the one row and exactly that name), and the commit is here, fetched from that ref when missing; else
# AW_PULL_WHY says why. The fetch writes no ref, prunes nothing and takes no tags, whatever fetch.* config says.
aw_pull_head() {
  local root="$1" ref="refs/pull/$2/head" row
  AW_PULL_WHY="origin's URL changed during the run"
  aw_origin_same "$root" || return 1
  AW_PULL_WHY="can't read origin's $ref"
  row=$(GIT_TERMINAL_PROMPT=0 git -C "$root" ls-remote origin "$ref" 2>/dev/null) || return 1
  AW_PULL_WHY="origin's $ref is not ${3:0:9}"
  [ "$row" = "$3	$ref" ] || return 1
  git -C "$root" cat-file -e "$3^{commit}" 2>/dev/null && return 0
  AW_PULL_WHY="PR #$2's head ${3:0:9} could not be fetched from origin"
  GIT_TERMINAL_PROMPT=0 git -C "$root" fetch --quiet --no-tags --no-prune --no-prune-tags --no-recurse-submodules \
    --no-write-fetch-head --refmap= origin "$ref" 2>/dev/null && git -C "$root" cat-file -e "$3^{commit}" 2>/dev/null
}

# aw_covered <root> <oid>: the commit is on the pinned trunk or inside a PR head proven in this run.
aw_covered() {
  local n h
  git -C "$1" merge-base --is-ancestor "$2" "$AW_TRUNK_SHA" 2>/dev/null && return 0
  while read -r n h; do
    [ -n "$h" ] && git -C "$1" merge-base --is-ancestor "$2" "$h" 2>/dev/null && return 0
  done <<< "${AW_HEADS:-}"
  return 1
}

# aw_lost <root> <worktree> <doomed branch>...: prints the commits removing the worktree would leave on no ref: those
# its reflog alone may reach (AW_ORPHANS: held detached, or written to a branch that no longer holds them; and
# AW_DETACHED, a detached HEAD itself) and the tips of its private refs
# (refs/worktree, refs/bisect and refs/rewritten die with it), minus what the trunk, a proven PR head, a surviving
# branch, a remote-tracking ref (a remote delete drops one only when the proofs cover it), a stash entry or a tag reaches.
# Fails when it cannot tell.
aw_lost() {
  local root="$1" wt="$2" o list="" priv
  shift 2
  priv=$(git -C "$wt" for-each-ref --format='%(objectname)' refs/worktree refs/bisect refs/rewritten 2>/dev/null) || return 1
  for o in $AW_ORPHANS $priv ${AW_DETACHED:-}; do
    git -C "$root" cat-file -e "$o^{commit}" 2>/dev/null && list="$list $o"
  done
  [ -n "$list" ] || return 0
  local ex=() b stash
  for b in "$@"; do ex+=("--exclude=$b"); done
  stash=$(git -C "$root" log -g --format=%H refs/stash 2>/dev/null) || stash=""
  # shellcheck disable=SC2046,SC2086  # oids: one word each
  git -C "$root" rev-list $list --not "$AW_TRUNK_SHA" $(printf '%s' "${AW_HEADS:-}" | cut -s -d' ' -f2) $stash \
    ${ex[@]+"${ex[@]}"} --branches --remotes --tags
}
