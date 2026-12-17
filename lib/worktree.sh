# shellcheck shell=bash disable=SC2034 # the AW_* results are read by bin/agent-worktree, which sources this file
# The deletion rule and pre-removal checks of agent-worktree's `done`. Bash 3.2 and BSD tools: CI runs it on stock macOS.

AW_OID='^[0-9a-f]{40}([0-9a-f]{24})?$'
AW_NAME='^[A-Za-z0-9_-][A-Za-z0-9._-]*$'

aw_lower() { printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]'; }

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

# aw_grafted <root>: fails unless the clone has no info/grafts; GIT_NO_REPLACE_OBJECTS leaves grafts in force, and one
# can make any commit read as reachable.
aw_grafted() {
  local g
  AW_WHY="can't read the clone's git dir"
  g=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir) || return 1
  [ ! -e "$g/info/grafts" ] || { AW_WHY="the clone has info/grafts, which can fake ancestry"; return 1; }
}
# aw_symtrk <root> <branch>: refs/remotes/origin/<branch> is a symbolic ref, or one git can't read (a chain past its
# depth limit); only exit 1 means a plain or absent ref. A fetch into a symbolic one, or a push's cleanup of it, writes
# through to the ref it names, which can be any local branch.
aw_symtrk() { local s=0; git -C "$1" symbolic-ref -q "refs/remotes/origin/$2" >/dev/null 2>&1 || s=$?; [ "$s" != 1 ]; }
# aw_trunk <root> [<name>]: AW_DEFAULT is origin's default branch, read now (a cached origin/HEAD can be stale; empty
# when origin's HEAD names no branch, allowed only with <name>);
# AW_TRUNK the branch proven against (<name>, else the default); AW_TRUNK_SHA its tip, fetched now and pinned. Only
# that tracking ref is written, and only forward: `--refmap=` switches off the configured refspecs, which could move
# local branches, and a rewritten trunk refuses rather than drop the old tip's last ref here (`--show-forced-updates`:
# fetch.showForcedUpdates=false would skip that ancestry check).
aw_trunk() {
  local root="$1" out
  aw_grafted "$root" || return 1
  out=$(GIT_TERMINAL_PROMPT=0 git -C "$root" ls-remote --symref origin HEAD 2>/dev/null) \
    || { AW_WHY="can't read origin's default branch (offline?)"; return 1; }
  AW_DEFAULT=$(awk -F'\t' '$2 == "HEAD" && $1 ~ /^ref: refs\/heads\// { sub(/^ref: refs\/heads\//, "", $1); print $1; exit }' <<< "$out")
  [ -n "$AW_DEFAULT" ] || [ -n "${2:-}" ] || { AW_WHY="origin names no default branch (pass --trunk)"; return 1; }
  AW_TRUNK=${2:-$AW_DEFAULT}
  { [ "$AW_TRUNK" != HEAD ] && git check-ref-format --branch "$AW_TRUNK" >/dev/null 2>&1; } \
    || { AW_WHY="--trunk needs an exact branch name: $AW_TRUNK"; return 1; }
  ! aw_symtrk "$root" "$AW_TRUNK" || { AW_WHY="refs/remotes/origin/$AW_TRUNK here is a symbolic or unreadable ref"; return 1; }
  GIT_TERMINAL_PROMPT=0 git -C "$root" fetch --quiet --refmap= --no-prune --no-prune-tags --no-tags --no-recurse-submodules \
    --show-forced-updates --no-write-fetch-head origin "refs/heads/$AW_TRUNK:refs/remotes/origin/$AW_TRUNK" 2>/dev/null \
    && AW_TRUNK_SHA=$(git -C "$root" rev-parse --verify --quiet "refs/remotes/origin/$AW_TRUNK^{commit}") \
    || { AW_WHY="can't fetch origin/$AW_TRUNK (offline, or it no longer fast-forwards from the copy here)"; return 1; }
}

# load reads a branch reflog into kept (every oid it names), tw (the twin index, by current branch name), lastk (its
# newest tip-changing row) and ffw (fast-forward finishes). The walk's other state:
# ck, a rebase start whose branch (cn) and old tip (cand) await proof that HEAD was on that branch; in a detached
# stretch, pv, the commits HEAD moved to without making them, settled as visits at the checkout that detached it, and
# ad, the commits HEAD made back from a branch started where HEAD stood, which that branch took over; dm, commits HEAD
# made detached (no visit excuses them, no rebase gives them up); mh, commits made on a branch whose reflog lost them
# (no visit excuses them, a rebase of that branch gives them up); uf and ufn, a finished rebase missing from its
# branch reflog and its new tip, settled at the span start. cur, cn and uf hold names as the row being read logged
# them (a rename row carries them back to the old name), so cur can differ from the reflog now holding a twin.
aw_walk_fns() {
  printf '%s\n' '
    function hex(s) { return (length(s) == 40 || length(s) == 64) && s ~ /^[0-9a-f]+$/ }
    function orphan(s) { if (s !~ /^0+$/ && !(s in kept) && !(s in sup) && !(s in seen)) { seen[s] = 1; ord[++no] = s } }
    function wrote(b, s, mk, k) { if (!(b in last)) { last[b] = s; wk[b] = k; wb[++nw] = b }; if (mk) own[b] = 1 }
    # left b: HEAD was surely on b and the row is not in a reflog of that name: recreated since (R, which needs b to
    # keep a reflog) or gone (D, for its merged PRs).
    function left(b) { if (!(b in has)) { if (!(b in dn)) { dn[b] = 1; print "D " b } } else if ((b in logged) && !(b in r)) { r[b] = 1; print "R " b } }
    function note(k, b) { if (!(k in tw)) tw[k] = b; else if (tw[k] != b) tw[k] = "" }
    function prove() { gl[++ng] = cand; if (!(cn in has) && !(cn in dn)) { dn[cn] = 1; print "D " cn }; ck = 0 }
    function makes(m) { return m !~ /^cherry-pick: fast-forward$/ && (m ~ /^(commit( \([a-z-]+\))?|cherry-pick|revert|am): / \
      || m ~ /^(merge|pull)( .*)?: Merge made by /) }
    function picks(m) { return m ~ /^(rebase|pull)( .*)? \((pick|reword|edit|squash|fixup|continue)\): / }
    function after(l) { return substr(l, index(l, " ") + 1, index(l, "\t") - index(l, " ") - 1) }   # new, ident, time
    # A write to the checked-out branch is logged as the same row in the HEAD reflog and the branch reflog, so that
    # twin (tw) names the branch; a row in two reflogs names none. Rows a branch inherited from a copy (branch -c)
    # show an oid was logged (kept) but prove no ownership, so they never enter tw.
    function load(b,   p, l, f, m, n, i, k, cp) {
      p = ENVIRON["AW_LOGS"] "/refs/heads/" b; has[b] = 1; n = cp = 0
      while ((getline l < p) > 0) { row[++n] = l; if (index(l, "\tBranch: copied ")) cp = n }
      close(p)   # else each branch holds a descriptor open: thousands of them hit EMFILE
      if (n) logged[b] = 1
      for (i = 1; i <= n; i++) {
        l = row[i]; if (!index(l, "\t")) continue
        split(l, f, " "); kept[f[1]] = 1; kept[f[2]] = 1; k = l
        # A finish logs its HEAD row and its branch row with different olds and messages, but one process writes
        # both with one timestamp: the new oid, ident and time pair them, under the name the branch had then.
        if (match(l, /\t.*\(finish\): refs\/heads\/[^ ]+ onto /)) {
          m = substr(l, RSTART, RLENGTH); sub(/^.*\(finish\): refs\/heads\//, "", m); sub(/ onto $/, "", m)
          k = m "\t" after(l); ffw[k] = substr(l, RSTART + RLENGTH, length(f[2])) == f[2]   # fast-forward: no commit
        }
        if (f[1] != f[2] || index(l, "\tBranch: renamed ")) lastk[b] = k   # a rename is a move too
        if (i >= cp) { note(l, b); if (k != l) note(k, b) }
      }
    }'
}

# aw_walk <worktree> <checked-out branch, or empty when detached> <branch the worktree was created on>: reads the
# worktree's HEAD reflog and prints `W <branch> <oid>` for each branch it made a commit on (oid: its last write there,
# of any kind), `O <oid>` for a commit HEAD held detached, or on a branch deleted or recreated since, that no branch's
# reflog names (`O <oid> made` when HEAD made it detached and no branch was started on it there), `V <oid> <tip>...`
# for one of those HEAD only moved to (never one it made), detached each time from a branch then at <tip>, `G <tip>`
# for the old tip of a rebase run on its own branch, `R <branch>` for a branch to leave alone (recreated, renamed, or
# moved since the worktree's last write) and `D <branch>` for a deleted one it wrote to. Every G precedes every O and
# V. Fails on a reftable repository.
aw_walk() {
  local log common branches
  [ "$(git -C "$1" config --get extensions.refStorage 2>/dev/null)" != reftable ] || return 1
  log=$(git -C "$1" rev-parse --path-format=absolute --git-path logs/HEAD) || return 1
  common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir) || return 1
  [ -f "$log" ] || return 0
  branches=$(git -C "$1" for-each-ref --format='%(refname:lstrip=2)' refs/heads/) || return 1
  # Branch names travel on stdin, then a blank line, then HEAD's rows newest first: a few thousand names overflow an
  # environment variable or argv (ARG_MAX). A path passed with -v would lose its backslashes, hence ENVIRON.
  { [ -z "$branches" ] || printf '%s\n' "$branches"; echo; awk '{ l[NR] = $0 } END { for (i = NR; i > 0; i--) print l[i] }' "$log"; } \
    | AW_LOGS="$common/logs" awk -v cur="$2" -v init="${3:-}" "$(aw_walk_fns)"'
    # Rows are read newest first. cur: the branch HEAD was on just after the row being read ("" detached); sure: a
    # checkout source or a twin named it, not a rebase, which switches branches without naming where HEAD was.
    BEGIN { sure = cur != ""; crk = -1 }
    !body { if ($0 == "") body = 1; else load($0); next }
    $0 == "" { next }
    {
      rows++; t = index($0, "\t"); msg = t ? substr($0, t + 1) : ""
      split(t ? substr($0, 1, t - 1) : $0, f, " "); old = f[1]; new = f[2]
      if (msg ~ / \((finish|abort)\): returning to refs\/heads\//) {
        b = msg; sub(/^.* \((finish|abort)\): returning to refs\/heads\//, "", b)
        k = b "\t" after($0); np = 0; ad = ""; uf = ""
        if (ck && b == cn) prove()
        if (msg !~ / \(finish\): /) {} else if ((k in tw) && tw[k] != "") { if (tw[k] != b) left(b); wrote(tw[k], new, !ffw[k], k) }
        else { if (!(k in tw)) { uf = b; ufn = new }; orphan(new) }
        inrb = 1; fin = msg ~ / \(finish\): /; cur = b; sure = 0; ck = 0
      } else if (inrb && msg ~ / \(start\): checkout /) {
        # old != ufn: the rebase moved uf, which would log a twin, so uf lacking one was recreated or deleted (a no-op
        # logs none and leaves HEAD where it was); ufn != new: its tip is not the onto, so it made commits.
        inrb = 0; if (uf != "") { if (old != ufn) { left(uf); if (ufn != new) mh[ufn] = 1 } else sure = 1 }; uf = ""
        if (fin && old != new) { ck = 1; cand = old; cn = cur }
      } else if (inrb && msg !~ /^checkout: moving from /) {
      } else if (msg ~ /^checkout: moving from /) {
        inrb = 0; uf = ""; rest = substr(msg, 23); from = substr(rest, 1, index(rest, " to ") - 1)
        fx = hex(from)
        if (ck && substr(rest, index(rest, " to ") + 4) == cn) prove(); else ck = 0
        if (cur == "") { orphan(new); pv[++np] = new }
        if (cur == "" && !fx) { for (i = 1; i <= np; i++) vis[pv[i]] = vis[pv[i]] " " old; np = 0 }
        if (!fx) { cur = from; sure = 1 } else { orphan(old); if (cur != "") { np = 0; ad = old == new ? old : "" }; cur = "" }
      } else if (msg ~ /^rebase[^:(]*: checkout /) {
        if (cur == "") orphan(new)
        cur = substr(msg, index(msg, ": checkout ") + 11); sure = 0; np = 0; ad = ""; if (ck && cur == cn) prove(); else ck = 0
      } else if (msg == "" || old == new || old ~ /^0+$/ || new ~ /^0+$/) {
        if (cur == "") orphan(new)
        # git creates a worktree on a branch with an empty row and then this reset; a detached one with the row alone.
        if (msg == "reset: moving to HEAD" && old == new) crk = rows
        else if (msg == "" && old ~ /^0+$/ && crk == rows - 1 && ck && cn == init) prove()
        # Renaming the checked-out branch logs two such rows. Older rows name it on; one naming rn there is another
        # branch, since two refs can have distinct histories before one takes the former name of the other.
        if (match(msg, /^Branch: renamed refs\/heads\/.* to refs\/heads\//) && new ~ /^0+$/) {
          rn = substr(msg, RLENGTH + 1); on = substr(msg, 28, RLENGTH - 27 - 15)
          cur = on; sure = 1; if (ck) { if (cn == rn) cn = on; else ck = 0 }; if (!(on in has)) left(on); if (!(rn in has)) left(rn)
        }
      } else if (($0 in tw) && tw[$0] != "") {
        if (sure && cur != "" && cur != tw[$0]) left(cur); else cur = tw[$0]
        sure = 1; if (ck) { if (cur == cn) prove(); else ck = 0 }
        wrote(tw[$0], new, makes(msg), $0)
      } else if (($0 in tw) || ((cur in has) && !(cur in logged))) {
        # HEAD was on some branch: one of two that logged the same row, or one that keeps no reflog. Nothing to check.
      } else {
        if (cur != "" && sure) left(cur)
        if (ck && (cn in logged) && !(cn in r)) ck = 0   # cn kept this row unless it was recreated since
        if (cur != "") { if (makes(msg)) mh[new] = 1 }
        else {
          if (!makes(msg) && !picks(msg)) pv[++np] = new
          else if (new == ad) ad = old
          else { dm[new] = 1; ad = "" }
        }
        if (msg ~ /^commit \(amend\)/) sup[old] = 1
        else if (msg ~ /^reset:/) orphan(old)
        orphan(new)
      }
    }
    END {
      for (i = 1; i <= nw; i++) if (!(wb[i] in own)) {} else if (wk[wb[i]] == lastk[wb[i]]) print "W " wb[i] " " last[wb[i]]
      else if (!(wb[i] in r)) print "R " wb[i]
      for (i = 1; i <= ng; i++) print "G " gl[i]
      for (i = 1; i <= no; i++) print (ord[i] in dm ? "O " ord[i] " made" : (ord[i] in vis) && !(ord[i] in mh) ? "V " ord[i] vis[ord[i]] : "O " ord[i])
    }'
}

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
    # One ls, not a fork per pid under the lock. Its status means nothing (other users' entries fail), and only a
    # listing that shows this shell was parsed (QUOTING_STYLE and the like change the format).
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

# aw_proof <root> <branch> [<tip>]: sets AW_KIND to `ancestry` (the tip is on the pinned trunk, and nothing is looked
# up) or `pr` (inside the head of the branch's own merged PR), with AW_PR and AW_H; else AW_KIND is empty and AW_WHY
# says why. Once it looks the name up, every verified merged PR of it joins AW_HEADS ("<n> <oid>" lines) whether or
# not it holds the tip, for aw_via and the loss check: a lower layer or a commit inside any of them is on origin.
aw_proof() {
  local root="$1" b="$2" tip="$3" out n st url base head oid cross mc why=""
  AW_KIND="" AW_PR="" AW_H="" AW_WHY=""
  if [ -n "$tip" ] && git -C "$root" merge-base --is-ancestor "$tip" "$AW_TRUNK_SHA" 2>/dev/null; then AW_KIND=ancestry; return 0; fi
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
      else
        AW_HEADS="$AW_HEADS$n $oid"$'\n'
        if [ -n "$tip" ] && ! git -C "$root" merge-base --is-ancestor "$tip" "$oid" 2>/dev/null; then
          why="PR #$n's head ${oid:0:9} does not hold ${tip:0:9}"
        elif [ -n "$tip" ] && [ -z "$AW_KIND" ]; then AW_KIND=pr AW_PR=$n AW_H=$oid
        fi
      fi
    done <<< "$out"
    [ -n "$why" ] || why="not on origin/$AW_TRUNK, and no merged PR from $b into $AW_TRUNK"
  fi
  [ -n "$AW_KIND" ] || AW_WHY=$why
}

# aw_via <root> <tip>: sets AW_KIND to `via`, with AW_PR and AW_H, when a PR head in AW_HEADS holds <tip> (a lower
# stack layer inside its upper's head); else fails.
aw_via() {
  local n h
  while read -r n h; do
    [ -n "$h" ] && git -C "$1" merge-base --is-ancestor "$2" "$h" 2>/dev/null || continue
    AW_KIND=via AW_PR=$n AW_H=$h
    return 0
  done <<< "${AW_HEADS:-}"
  return 1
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

aw_covered() {
  local n h
  git -C "$1" merge-base --is-ancestor "$2" "$AW_TRUNK_SHA" 2>/dev/null && return 0
  while read -r n h; do
    [ -n "$h" ] && git -C "$1" merge-base --is-ancestor "$2" "$h" 2>/dev/null && return 0
  done <<< "${AW_HEADS:-}"
  return 1
}

# aw_lost <root> <worktree> <doomed branch>...: of AW_ORPHANS, AW_DETACHED and the tips of the worktree's private refs
# (refs/worktree, refs/bisect, refs/rewritten), prints the commits that the trunk, AW_HEADS, a surviving branch, a
# tracking ref, a stash entry or a tag do not reach. Fails when it cannot tell.
aw_lost() {
  local root="$1" wt="$2" o list="" priv
  shift 2
  priv=$(git -C "$wt" for-each-ref --format='%(objectname)' refs/worktree refs/bisect refs/rewritten 2>/dev/null) || return 1
  for o in ${AW_ORPHANS:-} $priv ${AW_DETACHED:-}; do
    git -C "$root" cat-file -e "$o^{commit}" 2>/dev/null && list="$list $o"
  done
  [ -n "$list" ] || return 0
  local ex=() b stash
  for b in "$@"; do ex+=("--exclude=$b"); done
  stash=$(git -C "$root" log -g --format=%H refs/stash 2>/dev/null) || stash=""
  # --exclude applies only to the next --branches, so it must stay right before it.
  # shellcheck disable=SC2046,SC2086  # oids: one word each
  git -C "$root" rev-list $list --not ${AW_TRUNK_SHA:+"$AW_TRUNK_SHA"} $(printf '%s' "${AW_HEADS:-}" | cut -s -d' ' -f2) $stash \
    ${ex[@]+"${ex[@]}"} --branches --remotes --tags
}
