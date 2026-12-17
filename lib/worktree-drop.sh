# shellcheck shell=bash disable=SC2034,SC2154 # sourced by bin/agent-worktree: these done_* steps run in cmd_done's scope
# agent-worktree's `done` beyond the --merged proof. Bash 3.2 and BSD tools.

AW_UNREG=0 AW_TRUNK="" AW_TRUNK_SHA="" AW_DEFAULT="" AW_HEADS=""
AW_LOCK_RE='^claude (session|agent) [^ ]+ \(pid ([0-9]+) start ([0-9]+)\)$'

# done_target <slug | repo/slug | path>: the manifest row; else an absolute path, holding no newline, must be a linked
# worktree in its clone's native layout that git lists (AW_UNREG=1). Only the clone prefix is resolved, as git records
# it (macOS's /var is a link); `.claude/worktrees/<name>` stays as given, for verify_layout to refuse a link there.
done_target() {
  local a="$1" n p l r
  AW_UNREG=0
  case "$a" in /*) ;; *) resolve_row "$a"; return ;; esac
  [[ $a != *$'\n'* ]] || die "refusing: the path holds a newline"
  while [[ $a == */ ]]; do a=${a%/}; done
  ! resolve_row "$a" soft || return 0
  n=${a##*/}
  case "/$a/" in */./* | */../*) die "refusing: $1 is not a native worktree path (a . or .. component)" ;; esac
  { [[ $n =~ $AW_NAME ]] && [[ $a == */.claude/worktrees/"$n" ]]; } || die "refusing: $1 is not a native worktree path (<clone>/.claude/worktrees/<name>)"
  r=$(cd -P -- "${a%/.claude/worktrees/"$n"}" && pwd -P && echo .) || die "refusing: can't enter the clone $1 names"
  r=${r%$'\n.'}
  [[ $r != *$'\n'* ]] || die "refusing: the clone $1 names resolves to a path holding a newline"
  a=$r/.claude/worktrees/$n
  ! resolve_row "$a" soft || return 0
  verify_layout "$a" "$n"
  p=$(cd -P -- "$a" && pwd -P) && l=$(git -C "$WT_ROOT" worktree list --porcelain) || die "refusing: can't list $WT_ROOT's worktrees"
  while read -r l; do
    [[ $l == "worktree "* ]] && [ "$(cd -P -- "${l#worktree }" 2>/dev/null && pwd -P)" = "$p" ] && break
  done <<< "$l"
  [[ $l == "worktree "* ]] || die "refusing: git in $WT_ROOT does not list $a as a worktree"
  RESOLVED_ROW="" RESOLVED_SLUG=$n RESOLVED_REPO=$(basename "$WT_ROOT") RESOLVED_PATH=$a AW_UNREG=1
}

# Checks a removal runs under the lock on $path; done_quiet's argument spares the caller's ancestors (1). The status flags
# override status.showUntrackedFiles and diff.ignoreSubmodules, which can hide work.
done_clean() {
  local st
  st="$(git --no-optional-locks -C "$path" status --porcelain --untracked-files=all --ignore-submodules=none)" \
    || die "refusing: can't read the status of $path"
  [ -z "$st" ] || die "refusing: $path has uncommitted or untracked files — commit or delete them and rerun (only --drop discards work, after a preview)"
}
done_quiet() {
  local busy pids
  aw_hidden "$path" || die "refusing: index flags (assume-unchanged or skip-worktree) can hide edits in $path — clear them and rerun"
  busy="$(aw_busy "$path")"; [ -z "$busy" ] || die "refusing: $path has a $busy in progress — finish or abort it, then rerun"
  pids="$(aw_live "$path" "$1")" || die "refusing: can't check for processes inside $path (no /proc, and lsof failed)"
  [ -z "$pids" ] || die "refusing: process(es) $(echo $pids) run inside $path — stop them and rerun"
}
# done_keeps [<doomed branch>...]: the commits only this worktree's reflog, HEAD or private refs hold must survive it.
# shellcheck disable=SC2120  # done_remove_merged passes the doomed branches
done_keeps() {
  local walk lost
  aw_grafted "$root" || die "refusing: $AW_WHY — remove it or tear $path down by hand. Nothing was removed"
  walk="$(done_walk "$path")" || die "refusing: can't read $path's reflog"
  AW_WALK=$walk AW_ORPHANS="$(awk '$1 == "O" { print $2 }' <<< "$walk")" AW_DETACHED=""
  [ -n "$pin_branch" ] || AW_DETACHED="$pin_head"
  lost="$(aw_lost "$root" "$path" "$@")" || die "refusing: can't tell whether removing $path loses commits"
  [ -z "$lost" ] || die "refusing: removing $path would drop the last ref to $(grep -c . <<< "$lost") commit(s) no proof covers, e.g. ${lost:0:9} — put them on a branch or push them, then rerun"
}

done_remove_own() {
  local b
  [ "$live_branch" = "$expected_branch" ] \
    || die "refusing: $path is on branch '${live_branch:-detached}', expected '$expected_branch' — not ours to remove; clean up manually"
  pin_head=$(git -C "$path" rev-parse --verify --quiet HEAD) || die "refusing: $path's HEAD has no commit (an unborn branch) — remove it by hand"
  fetched_root=$root pin_branch=$live_branch
  done_clean; done_quiet "$((1 - AW_UNREG))"; done_keeps
  git -C "$root" worktree remove "$path" \
    || die "git would not remove $path (reason above: changed since the check, locked, or it holds submodules). No branch was touched"
  echo "removed worktree: $path"
  { echo "$expected_branch"; awk '($1 == "W" || $1 == "R") && $2 != b { print $2 }' b="$expected_branch" <<< "$AW_WALK"; } \
    | while read -r b; do echo "branch kept: $b"; done
}

# The network answers come first, outside the manifest lock; the confirm recomputes the id under it.
done_drop() {
  local path root id unreg tgt
  done_target "$arg"; path=$RESOLVED_PATH unreg=$AW_UNREG
  verify_layout "$path" "$RESOLVED_SLUG"; root=$WT_ROOT fetched_root=$WT_ROOT
  cd "$root" || die "refusing: can't enter $root. Nothing was removed"   # out of the worktree, as the liveness check needs
  drop_origin; drop_local; drop_net
  if [ -z "$confirm" ]; then
    drop_rem; drop_checks
    id=$(drop_id) || die "refusing: can't read all of $path (a path holding a newline, or an unreadable file). Nothing was removed"
    drop_preview; printf 'confirm: agent-worktree done %q --drop --confirm %s\n' "$arg" "$id"
    return 0
  fi
  lock; ensure_manifest
  tgt=$RESOLVED_PATH; done_target "$arg"
  { [ "$RESOLVED_PATH" = "$tgt" ] && [ "$AW_UNREG" = "$unreg" ]; } || die "refusing: the row for '$arg' changed since the preview. Nothing was removed"
  verify_layout "$path" "$RESOLVED_SLUG"
  drop_local; drop_rem; drop_checks
  id=$(drop_id) || die "refusing: can't read all of $path. Nothing was removed"
  [ "$id" = "$confirm" ] || die "refusing: $path changed since the preview (or the id is not its preview's) — run --drop again. Nothing was removed"
  git -C "$root" worktree remove --force "$path" || die "git would not remove $path (reason above). No branch was touched"
  echo "removed worktree: $path"
  drop_branches
  rewrite_manifest '$8 == " " ENVIRON["AW_P"] " " { next } { print }' AW_P="$path"
  unlock
  [ "$unreg" = 1 ] || echo "manifest row removed: $RESOLVED_REPO/$RESOLVED_SLUG"
  drop_remotes
}

# A drop on a clone whose origin or trunk can't be read stays local.
drop_origin() {
  AW_REPO="" AW_REMOTE_OK=0 AW_REMOTE_WHY="origin has no URL" AW_FETCH_URL="" AW_PUSH_URL="" DROP_TRUNK_WHY="origin has no URL"
  git -C "$root" remote get-url origin >/dev/null 2>&1 || return 0
  aw_origin "$root"
  aw_trunk "$root" "" || { DROP_TRUNK_WHY=$AW_WHY AW_TRUNK_SHA="" AW_REMOTE_OK=0 AW_REMOTE_WHY=$AW_WHY; }   # names kept: never candidates
}

# DROP_CANDS ("<branch> <tip>"): the branches this worktree wrote, at its last write there, and worktree-<slug> (with no
# row, only while checked out); never the trunk or the default branch, and nothing else while the default is unknown.
drop_local() {
  local walk b tip own="worktree-$RESOLVED_SLUG" ws rs list seen=" "
  local -a doomed=()
  pin_head=$(git -C "$path" rev-parse --verify --quiet HEAD) || die "refusing: $path's HEAD has no commit (an unborn branch). Nothing was removed"
  pin_branch=$(git -C "$path" branch --show-current)
  aw_grafted "$root" || die "refusing: $AW_WHY — remove it or tear $path down by hand. Nothing was removed"
  walk="$(done_walk "$path")" || die "refusing: can't read $path's reflog"
  [ "$AW_UNREG" = 0 ] || [ "$own" = "$pin_branch" ] || own=""
  ws=" $(awk '$1 == "W" { printf "%s ", $2 }' <<< "$walk")$own " rs=" $(awk '$1 == "R" { printf "%s ", $2 }' <<< "$walk")"
  list=$(printf '%s\n' "$pin_branch"; awk '$1 == "W" || $1 == "R" { print $2 }' <<< "$walk"; echo "$own")
  DROP_CANDS="" DROP_KEPT=""
  while read -r b; do
    [ -n "$b" ] || continue
    case "$seen" in (*" $b "*) continue ;; esac
    seen="$seen$b "
    tip=$(git -C "$root" rev-parse --verify --quiet "refs/heads/$b") || continue
    if [[ $rs == *" $b "* ]]; then DROP_KEPT="${DROP_KEPT}branch kept (it moved or was recreated after this worktree wrote to it): $b"$'\n'
    elif [ "$b" = "$AW_TRUNK" ] || [ "$b" = "$AW_DEFAULT" ]; then DROP_KEPT="${DROP_KEPT}branch kept (the trunk): $b"$'\n'
    elif [[ $ws != *" $b "* ]]; then DROP_KEPT="${DROP_KEPT}branch kept (this worktree made no commit on it): $b"$'\n'
    elif [ -z "$AW_DEFAULT" ] && [ "$b" != "$own" ]; then
      DROP_KEPT="${DROP_KEPT}branch kept (origin's default branch is unknown${own:+, so only $own goes}): $b"$'\n'
    else DROP_CANDS="$DROP_CANDS$b $tip"$'\n'; doomed+=("$b"); fi
  done <<< "$list"
  AW_ORPHANS="$(awk '$1 == "O" { print $2 }' <<< "$walk")" AW_DETACHED=""
  [ -n "$pin_branch" ] || AW_DETACHED="$pin_head"
  DROP_LOST="$(aw_lost "$root" "$path" ${doomed[@]+"${doomed[@]}"})" || die "refusing: can't tell which commits removing $path loses"
  DROP_ST="$(git --no-optional-locks -C "$path" status --porcelain=v1 --untracked-files=all --ignore-submodules=none --no-renames)" \
    && DROP_IGN="$(git --no-optional-locks -C "$path" status --porcelain=v1 --ignored=traditional --untracked-files=normal)" \
    || die "refusing: can't read the status of $path"
  DROP_IGN="$(sed -n 's/^!! //p' <<< "$DROP_IGN")"
}

# drop_prs <--head=b | --base=b>: the open PRs of origin's repository with that head or base, as "#<n>" words.
drop_prs() {
  local out n r=""
  out=$(GH_PROMPT_DISABLED=1 gh pr list --repo="github.com/$AW_REPO" "$1" --state=open --limit=100 --json number \
    --jq '.[].number' 2>/dev/null) || return 1
  while read -r n; do [ -z "$n" ] || { [[ $n =~ ^[0-9]+$ ]] && r="$r #$n"; } || return 1; done <<< "$out"
  printf '%s' "${r# }"
}

# drop_net: DROP_NET ("<branch> <origin's tip> <open PRs>") for each candidate origin also has. Deleting a PR's head
# or base closes it, and a fork's PRs into its parent are not listed here: any doubt keeps the remote.
drop_net() {
  local heads fork b tip rtip h bs prs
  DROP_NET=""
  [ "$AW_REMOTE_OK" = 1 ] || return 0
  if ! aw_origin_same "$root" || ! heads=$(GIT_TERMINAL_PROMPT=0 git -C "$root" ls-remote --heads origin 2>/dev/null); then
    AW_REMOTE_OK=0 AW_REMOTE_WHY="can't list origin's branches"; return 0
  fi
  fork=$(GH_PROMPT_DISABLED=1 gh repo view "github.com/$AW_REPO" --json isFork --jq .isFork 2>/dev/null) || fork=""
  while read -r b tip; do
    [ -n "$b" ] || continue
    rtip=$(awk -v r="refs/heads/$b" '$2 == r { print $1 }' <<< "$heads")
    [ -n "$rtip" ] || continue
    if [ "$fork" = true ]; then prs="open PRs unknown (origin is a fork, whose PRs into its parent use its branches)"
    elif [ "$fork" != false ] || ! h=$(drop_prs --head="$b") || ! bs=$(drop_prs --base="$b"); then prs="open PRs unknown (gh failed)"
    elif [ -n "$h$bs" ]; then prs="open PR${h:+ $h}${bs:+ $bs}"
    else prs=none; fi
    DROP_NET="$DROP_NET$b $rtip $prs"$'\n'
  done <<< "$DROP_CANDS"
}

# drop_rem: DROP_REM ("<branch> <origin's tip> <tracking tip> goes|kept: <why>"). A remote goes only at the local tip,
# with no open PR, and when refs/remotes/origin/<b>, which the delete removes here, holds nothing the preview omits.
drop_rem() {
  local b tip rtip prs trk why
  DROP_REM=""
  while read -r b tip; do
    [ -n "$b" ] || continue
    rtip=$(awk -v b="$b" '$1 == b { print $2 }' <<< "$DROP_NET")
    [ -n "$rtip" ] || continue
    prs=$(awk -v b="$b" '$1 == b { $1 = ""; $2 = ""; sub(/^ +/, ""); print }' <<< "$DROP_NET")
    trk=$(git -C "$root" rev-parse --verify --quiet "refs/remotes/origin/$b") || trk=-
    if [ "$rtip" != "$tip" ]; then why="kept: its tip is not the local one"
    elif [ "$prs" != none ]; then why="kept: $prs"
    elif aw_symtrk "$root" "$b"; then why="kept: origin/$b here is a symbolic or unreadable ref"
    elif [ "$trk" != - ] && [ "$trk" != "$rtip" ] && ! git -C "$root" merge-base --is-ancestor "$trk" "$tip" 2>/dev/null \
        && ! aw_covered "$root" "$trk"; then why="kept: origin/$b here holds commits this preview does not show"
    else why=goes; fi
    DROP_REM="$DROP_REM$b $rtip $trk $why"$'\n'
  done <<< "$DROP_CANDS"
}

# `remove --force` skips git's refusals for changes and initialized submodules (a lock still stops it), so drop refuses
# submodule repositories and nested ones itself: status shows those as `?? <dir>/`, or file by file when bare. Each
# listing must end in the record \001, never a whole record of git's, printed only after git succeeds.
drop_checks() {
  local e p d g ok
  done_quiet "$((1 - AW_UNREG))"
  g=$(git -C "$path" rev-parse --absolute-git-dir) || die "refusing: can't read $path's git dir"
  [ ! -e "$g/modules" ] || die "refusing: $path holds initialized submodules, whose repositories a forced removal deletes — remove it by hand. Nothing was removed"
  ok=0
  while IFS= read -r -d '' e; do
    [ "$e" != $'\001' ] || { ok=1; continue; }
    [[ $e != 160000\ * ]] || [ ! -e "$path/${e#*$'\t'}/.git" ] \
      || die "refusing: $path holds initialized submodules, whose repositories a forced removal deletes — remove it by hand. Nothing was removed"
  done < <(git -C "$path" ls-files -s -z && printf '\001\0')
  [ "$ok" = 1 ] || die "refusing: can't read the index of $path. Nothing was removed"
  ok=0
  while IFS= read -r -d '' e; do
    [ "$e" != $'\001' ] || { ok=1; continue; }
    [[ $e == '?? '* ]] || continue
    p=${e:3}
    [[ $p != */ ]] || die "refusing: $path holds a nested repository ($p) — move it out or delete it, then rerun. Nothing was removed"
    d=$p
    while [[ $d == */* ]]; do
      d=${d%/*}
      if [ -f "$path/$d/HEAD" ] && [ -d "$path/$d/objects" ] && [ -d "$path/$d/refs" ]; then
        die "refusing: $path holds a nested repository ($d/) — move it out or delete it, then rerun. Nothing was removed"
      fi
    done
  done < <(git --no-optional-locks -C "$path" status --porcelain=v1 -z --untracked-files=all --ignore-submodules=none --no-renames \
    && printf '\001\0')
  [ "$ok" = 1 ] || die "refusing: can't read the status of $path. Nothing was removed"
}

# The id binds the exact lists the preview printed, besides what git and the files hold now.
drop_id() { drop_stream | git hash-object --stdin; }
drop_stream() {
  local phys
  phys=$(cd -P -- "$path" && pwd -P) || return 1
  printf 'agent-worktree drop 1\nrepo %s %s\npath %s\nhead %s %s\n' "$AW_REPO" "$AW_PUSH_URL" "$phys" "$pin_head" "$pin_branch"
  printf 'branches\n%skept\n%sremotes\n%snet\n%slost\n%s\nshown\n%s\n%s\nindex\n' "$DROP_CANDS" "$DROP_KEPT" "$DROP_REM" "$DROP_NET" \
    "$DROP_LOST" "$DROP_ST" "$DROP_IGN"
  git -C "$path" ls-files -s -z || return 1
  printf '\nstatus\n'
  git --no-optional-locks -C "$path" status --porcelain=v1 -z --untracked-files=all --ignore-submodules=none --no-renames || return 1
  printf '\nignored\n'
  git --no-optional-locks -C "$path" status --porcelain=v1 -z --ignored=traditional --untracked-files=normal || return 1
  printf '\nfiles\n'
  drop_paths | drop_records
}
# Tracked files whose stat differs from the index (diff-files does not refresh: it lists what status settles by content)
# and every path status lists.
drop_paths() {
  local e
  git -C "$path" diff-files --name-only -z || return 1
  git --no-optional-locks -C "$path" status --porcelain=v1 -z --untracked-files=all --ignore-submodules=none --no-renames \
    | while IFS= read -r -d '' e; do printf '%s\0' "${e:3}"; done
}
# One record per path (type, executable bit, a link's target), then one hash per regular file, in order.
drop_records() {
  local p l x
  local -a reg=()
  while IFS= read -r -d '' p; do
    [[ $p != *$'\n'* ]] || return 1
    # -n and the sentinel keep a trailing newline of the target.
    if [ -L "$path/$p" ]; then l=$(readlink -n "$path/$p" && echo .) || return 1; printf 'l %s\0%s\0' "$p" "${l%.}"
    elif [ -f "$path/$p" ]; then x=-; [ ! -x "$path/$p" ] || x=x; printf 'f%s %s\0' "$x" "$p"; reg+=("$p")
    elif [ -e "$path/$p" ]; then printf 'o %s\0' "$p"
    else printf -- '- %s\0' "$p"; fi
  done
  [ ${#reg[@]} = 0 ] || printf './%s\n' "${reg[@]}" | git -C "$path" hash-object --no-filters --stdin-paths   # a leading " would unquote
}

drop_preview() {
  local b tip rtip trk why n o
  echo "drop preview for $path (nothing is removed until the confirm line runs):"
  if [ -n "$DROP_ST" ]; then echo "  uncommitted work that goes:"; sed 's/^/    /' <<< "$DROP_ST"; else echo "  no uncommitted work"; fi
  [ -z "$DROP_IGN" ] || echo "  ignored paths that go too (contents not checked): $(tr '\n' ' ' <<< "$DROP_IGN")"
  while read -r b tip; do
    [ -n "$b" ] || continue
    if [ -z "$AW_TRUNK_SHA" ]; then echo "  branch $b at ${tip:0:9} goes (${DROP_TRUNK_WHY:-no trunk to compare})"
    else n=$(git -C "$root" rev-list --count "$tip" --not "$AW_TRUNK_SHA") || n="?"; echo "  branch $b at ${tip:0:9} goes: $n commit(s) not on origin/$AW_TRUNK"; fi
  done <<< "$DROP_CANDS"
  [ -z "$DROP_KEPT" ] || printf '%s' "$DROP_KEPT" | sed 's/^/  /'
  while read -r o; do [ -z "$o" ] || echo "  commit on no branch goes: $(git -C "$root" log -1 --abbrev=9 --format='%h %s' "$o")"; done <<< "$DROP_LOST"
  [ "$AW_REMOTE_OK" = 1 ] || echo "  remote branches left alone: $AW_REMOTE_WHY"
  while read -r b rtip trk why; do [ -z "$b" ] || echo "  remote origin/$b at ${rtip:0:9}: $why"; done <<< "$DROP_REM"
}

# DROP_GONE: the branches deleted, whose remotes alone may go.
drop_branches() {
  local b tip
  DROP_GONE=""
  while read -r b tip; do
    [ -n "$b" ] || continue
    if [ "$(git -C "$root" rev-parse --verify --quiet "refs/heads/$b")" != "$tip" ]; then echo "branch kept (moved since the check): $b"
    elif git -C "$root" branch -D -- "$b" >/dev/null 2>&1; then echo "deleted branch: $b (was ${tip:0:9})"; DROP_GONE="$DROP_GONE$b"$'\n'
    else echo "branch kept (checked out in another worktree?): $b"; fi
  done <<< "$DROP_CANDS"
}

# Outside the lock: a remote the preview said goes, whose local branch went, still at the pinned tip.
drop_remotes() {
  local heads b rtip trk why now
  [ -n "$DROP_REM" ] || return 0
  aw_origin_same "$root" && heads=$(GIT_TERMINAL_PROMPT=0 git -C "$root" ls-remote --heads origin 2>/dev/null) \
    || { echo "remote branches left alone: origin changed or can't be listed"; return 0; }
  while read -r b rtip trk why; do
    [ -n "$b" ] || continue
    if [ "$why" != goes ]; then echo "remote branch kept (${why#kept: }): origin/$b"; continue; fi
    grep -qxF -- "$b" <<< "$DROP_GONE" || { echo "remote branch kept (its local branch was kept): origin/$b"; continue; }
    now=$(awk -v r="refs/heads/$b" '$2 == r { print $1 }' <<< "$heads")
    if [ "$now" != "$rtip" ]; then echo "remote branch kept (moved since the preview): origin/$b"
    elif [ "$(git -C "$root" rev-parse --verify --quiet "refs/remotes/origin/$b" || echo -)" != "$trk" ]; then
      echo "remote branch kept (origin/$b here moved since the preview): origin/$b"
    elif aw_symtrk "$root" "$b"; then echo "remote branch kept (origin/$b here is a symbolic or unreadable ref): origin/$b"
    elif aw_origin_same "$root" && GIT_TERMINAL_PROMPT=0 git -C "$root" push --quiet --no-recurse-submodules \
        --force-with-lease="refs/heads/$b:$rtip" origin ":refs/heads/$b" 2>/dev/null; then echo "deleted remote branch: origin/$b"
    else echo "remote branch kept (delete rejected — moved, protected, or no push access): origin/$b"; fi
  done <<< "$DROP_REM"
}

# --- the reap: linked worktrees no manifest row names, in the clones this machine knows -----------------------------

# reap_root <dir>: the physical root of the clone <dir> is the top of, else fails.
reap_root() {
  local p c
  p=$(cd -P -- "$1" 2>/dev/null && pwd -P && echo .) || return 1
  p=${p%$'\n.'}
  [[ $p != *$'\n'* ]] || return 1   # one line per clone: a newline would name another
  c=$(git -C "$p" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && [ "$c" = "$p/.git" ] && printf '%s\n' "$p"
}

# reap_clones: the known clones, once each: the roots of manifest rows, then clones.md rows (`- <name> → <path>`: the
# whole text when it is a directory, else the text up to ` (` or `; `); a `-` line for each row that names no clone.
reap_clones() {
  local row p seen=$'\n'
  {
    [ ! -f "$MANIFEST" ] || while IFS= read -r row; do
      is_data_row "$row" || continue
      p=$(field_of "$row" 7); if [[ $p == */.claude/worktrees/* ]]; then echo "${p%/.claude/worktrees/*}"; fi
    done < "$MANIFEST"
    [ ! -f "$AGENTS_DIR/clones.md" ] || while IFS= read -r row; do
      [[ $row == "- "*" → "* ]] || continue
      p=${row#*" → "}
      [ -d "$p" ] || { p=${p%%" ("*}; p=${p%%"; "*}; }
      echo "clones.md:$p"
    done < "$AGENTS_DIR/clones.md"
  } | while IFS= read -r p; do
    case "$p" in clones.md:*) p=${p#clones.md:}; reap_root "$p" >/dev/null || { echo "-"; continue; } ;; esac
    p=$(reap_root "$p") || continue
    [[ $seen == *$'\n'"$p"$'\n'* ]] || { seen="$seen$p"$'\n'; echo "$p"; }
  done
}

# reap_scan <clone>: "<path>\t<branch or ->\t<native|outside layout>\t<lock state>" for each linked worktree of the
# clone that no manifest row names, from git's own list (`-z`: git 2.36).
reap_scan() {
  local root="$1" l wt="" br="" lk="" n=0 p
  while IFS= read -r -d '' l; do
    case "$l" in
      $'\001') return 0 ;;
      "worktree "*) wt=${l#worktree } br=- lk="" ;;
      "branch refs/heads/"*) br=${l#branch refs/heads/} ;;
      locked) lk="(no reason given)" ;;
      "locked "*) lk=${l#locked } ;;
      "")
        n=$((n + 1))
        [ "$n" -gt 1 ] && [ -d "$wt" ] || continue
        p=$(cd -P -- "$wt" && pwd -P) || continue
        [[ $wt$p != *[$'\t\n']* ]] || continue   # one would let the path forge another record, which names what goes
        ! reap_registered "$p" || continue
        if [[ $p == "$root"/.claude/worktrees/* ]] && [[ ${p#"$root"/.claude/worktrees/} =~ $AW_NAME ]]; then
          printf '%s\t%s\tnative\t%s\n' "$p" "$br" "$(printf '%s' "$lk" | tr '\n\t' '  ')"
        else printf '%s\t%s\toutside layout\t\n' "$p" "$br"; fi ;;
    esac
  done < <(git -C "$root" worktree list --porcelain -z 2>/dev/null && printf '\001\0')
  return 1
}
reap_registered() {
  local row f
  [ -f "$MANIFEST" ] || return 1
  while IFS= read -r row; do
    is_data_row "$row" || continue
    f=$(field_of "$row" 7)
    [ "$f" = "$1" ] || [ "$(cd -P -- "$f" 2>/dev/null && pwd -P)" = "$1" ] && return 0
  done < "$MANIFEST"
  return 1
}

# reap_idle <worktree>: none of its admin HEAD, logs/HEAD, index or locked changed in the last 3600 s (exact mtimes:
# BSD find -mmin rounds up). A missing file is no activity; one whose mtime cannot be read is.
reap_idle() {
  local g f m now
  g=$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null) || return 1
  now=$(date +%s)
  for f in HEAD logs/HEAD index locked; do
    [ -e "$g/$f" ] || continue
    m=$(stat -c %Y "$g/$f" 2>/dev/null || stat -f %m "$g/$f" 2>/dev/null) || return 1
    [[ $m =~ ^[0-9]+$ ]] && [ $((now - m)) -ge 3600 ] || return 1
  done
}

# reap_lock <reason>: `stale` for a Claude Code lock whose pid is gone or, on Linux, started at another time (field 22
# of /proc/<pid>/stat, after the last `)`); `live` when that cannot be shown (macOS has only ps, and an error is no
# answer); `manual` for any other lock.
reap_lock() {
  local pid st out cur rc
  [[ $1 =~ $AW_LOCK_RE ]] || { echo manual; return; }
  pid=${BASH_REMATCH[2]} st=${BASH_REMATCH[3]}
  [[ $pid =~ ^[1-9][0-9]{0,6}$ ]] && [ "$pid" -le 4194304 ] || { echo manual; return; }   # ps reads a bad pid as absent
  if [ -r "/proc/$$/stat" ]; then
    [ -e "/proc/$pid" ] || { echo stale; return; }
    cur=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{ print $20 }') || cur=""
    if [[ $cur =~ ^[0-9]+$ ]] && [ "$cur" != "$st" ]; then echo stale; else echo live; fi
    return
  fi
  out=$(ps -p "$pid" -o pid= 2>&1) && rc=0 || rc=$?
  if [ "$rc" = 1 ] && [ -z "$out" ]; then echo stale; else echo live; fi
}

# Run by a reap's child under the lock, right before the unforced removal: still no row, still idle, and a lock only
# when it is a stale Claude Code one, which goes first (git refuses to remove a locked worktree).
reap_gate() {
  local g
  [ "$AW_UNREG" = 1 ] || die "refusing: $path has a manifest row now"
  reap_idle "$path" || die "refusing: $path was active in the last 60 minutes"
  g=$(git -C "$path" rev-parse --absolute-git-dir) || die "refusing: can't read $path's git dir"
  [ -e "$g/locked" ] || return 0
  [ "$(reap_lock "$(cat "$g/locked")")" = stale ] || die "refusing: $path is locked: $(head -c 120 "$g/locked")"
  git -C "$root" worktree unlock "$path" || die "refusing: can't unlock $path"
}

# Each target runs as its own `done --merged` process: fresh pins and proof heads, and a refusal stays with its item.
reap_all() {
  local here clones clone wt br kind lk why out res n
  here=$(pwd -P)
  clones=$(reap_clones)
  while IFS= read -r clone; do
    [ -n "$clone" ] && [ "$clone" != - ] || continue
    if ! out=$(reap_scan "$clone"); then echo "kept: every worktree of $clone (git can't list them with -z: git 2.36 or later)"; continue; fi
    while IFS=$'\t' read -r wt br kind lk; do
      [ -n "$wt" ] && [ "$kind" = native ] || continue
      why=""
      if [ "$here" = "$wt" ] || [[ $here == "$wt"/* ]]; then why="it holds this shell's working directory"
      elif ! reap_idle "$wt"; then why="used in the last hour"
      elif [ -n "$lk" ]; then
        case "$(reap_lock "$lk")" in live) why="locked by a live Claude Code session" ;; manual) why="locked: $lk" ;; esac
      fi
      if [ -n "$why" ]; then echo "kept: $wt ($why)"; continue; fi
      if res=$(AW_REAPING=1 "$0" 'done' "$wt" --merged 2>&1 < /dev/null); then echo "removed: $wt"; sed 's/^/  /' <<< "$res"
      else res=${res##*$'\n'}; res=${res#agent-worktree: }; echo "kept: $wt (${res#refusing: })"; fi
    done <<< "$out"
  done <<< "$clones"
  n=$(grep -cx -- - <<< "$clones" || true)
  [ "$n" = 0 ] || echo "clones.md: $n row(s) name no clone root"
}

reap_list() {
  local clone wt br kind lk
  echo ""
  echo "unregistered worktrees (done <path> removes one; done --merged --unregistered reaps the idle, merged ones):"
  reap_clones | while IFS= read -r clone; do
    [ "$clone" != - ] || continue
    reap_scan "$clone" | while IFS=$'\t' read -r wt br kind lk; do
      printf '%s  %s  %s  %s\n' "$wt" "$br" "$(git -C "$wt" log -1 --format=%cs 2>/dev/null || echo -)" "$kind"
    done || echo "$clone: git can't list its worktrees with -z (git 2.36 or later)"
  done
}
