# shellcheck shell=bash disable=SC2154  # MR, GB, GHB, AW, GC, S and the helpers come from the smoke that sources this
# Sourced by tests/smoke-agent-worktree.sh after its --merged fixture. The open-PR and fork questions get their own
# answers; every other gh call goes to the smoke's stub.
mkdir -p "$S/ghdrop" && cat > "$S/ghdrop/gh" <<'STUB'
#!/bin/sh
case " $* " in
  *" repo view "*) printf '%s\n' "${GH_FORK:-false}"; exit 0 ;;
  *" --state=open "*) case " $* " in *" --head="*) printf '%s' "${GH_OPEN_HEAD:-}" ;; *) printf '%s' "${GH_OPEN_BASE:-}" ;; esac
    [ -z "$GH_OPEN_FAIL" ]; exit ;;
esac
exec "$GHB/gh" "$@"
STUB
chmod +x "$S/ghdrop/gh"
export GHB PATH="$S/ghdrop:$PATH"
did() { "$AW" 'done' "$1" --drop 2>/dev/null | sed -n 's/^confirm: .* --confirm \([0-9a-f]*\)$/\1/p'; }   # the preview's id
gone() { [ ! -d "$1" ] && ! git -C "$MR" show-ref -q --verify "refs/heads/$2" && ! on_origin "$2"; }
# Committed here and edited far below: an edit in the same second as the add would leave even its ctime unchanged.
env -C "$MR" "$AW" new yk --no-start >/dev/null 2>&1 && echo k1 > "$(wt yk)/yk.txt" && touch -t 200001010000 "$(wt yk)/yk.txt"
git -C "$(wt yk)" add yk.txt && "${GC[@]}" -C "$(wt yk)" commit -qm yk

env -C "$MR" "$AW" new xw --no-start >/dev/null 2>&1 && work xw xw.txt && git -C "$(wt xw)" push -q origin worktree-xw
git -C "$(wt xw)" checkout -q --detach && work xw xw-loose.txt && DWL=$(git -C "$(wt xw)" rev-parse HEAD)
git -C "$(wt xw)" checkout -q worktree-xw && echo edit >> "$(wt xw)/README.md" && echo new > "$(wt xw)/xw-new.txt"
"$AW" 'done' xw --drop > "$S/xw.out" 2>&1
t "drop: the preview lists the edit, the new file, the loose commit, the unmerged branch and its remote" sh -c 'grep -q "^ *M README.md" "$0" &&
  grep -q "?? xw-new.txt" "$0" && grep -q "$1" "$0" && grep -q "worktree-xw .*1 commit" "$0" && grep -q "origin/worktree-xw" "$0"' "$S/xw.out" "${DWL:0:9}"
t "...and removes nothing" test -d "$(wt xw)"
DWI=$(did xw)
t "drop: the confirm removes the worktree, its branch, its remote and its row" sh -c '"$0" done xw --drop --confirm "$1" && [ ! -d "$2" ] &&
  ! grep -q "^| xw |" "$3"' "$AW" "$DWI" "$(wt xw)" "$AGENTS_DIR/workspaces.md"
t "...the branch locally and on origin" gone "$(wt xw)" worktree-xw

env -C "$MR" "$AW" new xc --no-start >/dev/null 2>&1 && work xc xc.txt
git -C "$MR" config filter.hide.clean 'tr -d X' && echo aX > "$(wt xc)/xf.txt" && echo 'xf.txt filter=hide' > "$(wt xc)/.gitattributes"
echo m1 > "$(wt xc)/xm.txt" && touch -t 200001010000 "$(wt xc)/xm.txt" && git -C "$(wt xc)" add xm.txt
git -C "$(wt xc)" add xf.txt .gitattributes && "${GC[@]}" -C "$(wt xc)" commit -qm xf && git -C "$(wt xc)" push -q origin worktree-xc
echo edit >> "$(wt xc)/README.md" && git -C "$MR" config core.autocrlf true
echo 1 > "$(wt xc)/q" && echo 1 > "$(wt xc)/\"q\"" && ln -s t "$(wt xc)/sl"
changed() { local id; id=$(did xc); eval "$2"; refused "drop: $1 after the preview, the confirm removes nothing" "changed since the preview" \
  env ${3:+"$3"} "$AW" 'done' xc --drop --confirm "$id"; }
changed "a second edit to an edited file" 'echo more >> "$(wt xc)/README.md"'
changed "a new staged version, the working copy unchanged" 'cp "$(wt xc)/README.md" "$S/rd" && echo s > "$(wt xc)/README.md" &&
  git -C "$(wt xc)" add README.md && cp "$S/rd" "$(wt xc)/README.md"'
changed "a line-ending-only edit under core.autocrlf" 'printf "xc.txt\r\n" > "$(wt xc)/xc.txt"'
changed "an executable bit on the edited file" 'chmod +x "$(wt xc)/README.md"'
changed "a same-size edit a clean filter hides from status" 'echo Xa > "$(wt xc)/xf.txt" && touch -t 200001010000 "$(wt xc)/xf.txt"'
changed "a same-size edit that keeps the mtime under core.trustctime=false" 'git -C "$MR" config core.trustctime false &&
  echo m2 > "$(wt xc)/xm.txt" && touch -t 200001010000 "$(wt xc)/xm.txt"'
changed "an edit to a file named with quotes" 'echo 2 > "$(wt xc)/\"q\""'
changed "a newline added to a link target" 'ln -sfn "t
" "$(wt xc)/sl"'
changed "a new ignored top-level path" 'mkdir -p "$(wt xc)/node_modules" && : > "$(wt xc)/node_modules/x"'
changed "a PR opened" : GH_OPEN_HEAD=9
changed "a new commit" 'work xc xc2.txt'
changed "origin repointed to another repository" 'git -C "$MR" remote set-url origin git@github.com:o/other.git'
git -C "$MR" remote set-url origin git@github.com:o/r.git && git -C "$MR" config --unset core.autocrlf && git -C "$MR" config --unset filter.hide.clean
git -C "$MR" config --unset core.trustctime
t "drop: a session inside its worktree can preview its drop" env -C "$(wt xc)" "$AW" 'done' xc --drop
t "...and the worktree is still there" test -e "$(wt xc)/.git"

env -C "$MR" "$AW" new xo --no-start >/dev/null 2>&1 && work xo xo.txt && git -C "$(wt xo)" push -q origin worktree-xo
t "drop: an open PR at the preview keeps the remote" sh -c 'o=$(GH_OPEN_HEAD=12 "$0" done xo --drop) && printf "%s" "$o" | grep -q "origin/worktree-xo.*open PR #12"' "$AW"
DOI=$(GH_OPEN_HEAD=12 did xo)
t "...the confirm deletes the local branch and keeps the remote" sh -c 'GH_OPEN_HEAD=12 "$0" done xo --drop --confirm "$1" &&
  ! git -C "$2" show-ref -q --verify refs/heads/worktree-xo && git -C "$3" show-ref -q --verify refs/heads/worktree-xo' "$AW" "$DOI" "$MR" "$GB"
env -C "$MR" "$AW" new xg --no-start >/dev/null 2>&1 && work xg xg.txt && git -C "$(wt xg)" push -q origin worktree-xg
for k in xg:GH_FORK=true xe:GH_OPEN_BASE=7 xd:GH_OPEN_FAIL=1; do
  s=${k%%:*}; env -C "$MR" "$AW" new "$s" --no-start >/dev/null 2>&1 && work "$s" "$s.txt" && git -C "$(wt "$s")" push -q origin "worktree-$s"
  t "drop: with ${k#*:} the confirm keeps the remote" sh -c 'id=$(env "$1" "$0" done "$2" --drop | sed -n "s/.* --confirm //p") &&
    env "$1" "$0" done "$2" --drop --confirm "$id" && git -C "$3" show-ref -q --verify "refs/heads/worktree-$2"' "$AW" "${k#*:}" "$s" "$GB"
done
env -C "$MR" "$AW" new xt --no-start >/dev/null 2>&1 && work xt xt.txt && git -C "$(wt xt)" push -q origin worktree-xt
DTX=$("${GC[@]}" -C "$MR" commit-tree -p worktree-xt -m stale "$(git -C "$MR" rev-parse 'worktree-xt^{tree}')")
git -C "$MR" update-ref refs/remotes/origin/worktree-xt "$DTX"
DTI=$(did xt)
t "drop: a tracking ref holding a commit the preview did not show keeps the remote" sh -c '"$0" done xt --drop --confirm "$1" &&
  git -C "$2" show-ref -q --verify refs/heads/worktree-xt && [ "$(git -C "$3" rev-parse refs/remotes/origin/worktree-xt)" = "$4" ]' \
  "$AW" "$DTI" "$GB" "$MR" "$DTX"
git -C "$MR" branch -q xs-shared main && git -C "$MR" push -q origin xs-shared
env -C "$MR" "$AW" new xs --no-start >/dev/null 2>&1 && git -C "$(wt xs)" checkout -q xs-shared
DSI=$(did xs)
t "drop: a checked-out branch this worktree made no commit on survives" sh -c '"$0" done xs --drop --confirm "$1" && [ ! -d "$2" ] &&
  git -C "$3" show-ref -q --verify refs/heads/xs-shared && git -C "$4" show-ref -q --verify refs/heads/xs-shared' "$AW" "$DSI" "$(wt xs)" "$MR" "$GB"
env -C "$MR" "$AW" new ys --no-start >/dev/null 2>&1 && work ys ys.txt && git -C "$(wt ys)" push -q origin worktree-ys
git -C "$MR" branch -q ys-keep worktree-ys && git -C "$MR" symbolic-ref refs/remotes/origin/worktree-ys refs/heads/ys-keep
DYI=$(did ys)
t "drop: a symbolic origin/<b> here keeps the remote and the branch it names" sh -c '"$0" done ys --drop --confirm "$1" &&
  git -C "$2" show-ref -q --verify refs/heads/worktree-ys && git -C "$3" show-ref -q --verify refs/heads/ys-keep' "$AW" "$DYI" "$GB" "$MR"
env -C "$MR" "$AW" new yd --no-start >/dev/null 2>&1 && work yd yd.txt && git -C "$(wt yd)" push -q origin worktree-yd
git -C "$MR" branch -q yd-keep worktree-yd && git -C "$MR" update-ref -d refs/remotes/origin/worktree-yd
for i in "" 1 2 3 4; do git -C "$MR" symbolic-ref "refs/remotes/origin/worktree-yd$i" "refs/remotes/origin/worktree-yd$((${i:-0} + 1))"; done
git -C "$MR" symbolic-ref refs/remotes/origin/worktree-yd5 refs/heads/yd-keep   # six links: past git's read depth
DYD=$(did yd)
t "drop: a symbolic origin/<b> chain too deep to read keeps the remote and the branch at its end" sh -c '"$0" done yd --drop --confirm "$1" &&
  git -C "$2" show-ref -q --verify refs/heads/worktree-yd && git -C "$3" show-ref -q --verify refs/heads/yd-keep' "$AW" "$DYD" "$GB" "$MR"
for i in "" 1 2 3 4 5; do git -C "$MR" update-ref -d --no-deref "refs/remotes/origin/worktree-yd$i"; done
env -C "$MR" "$AW" new yq --no-start >/dev/null 2>&1 && work yq yq.txt && git -C "$(wt yq)" push -q origin worktree-yq
git -C "$MR" merge -q --ff-only worktree-yq && git -C "$MR" push -q origin main
git -C "$MR" branch -q yq-keep worktree-yq && git -C "$MR" symbolic-ref refs/remotes/origin/worktree-yq refs/heads/yq-keep
YQT=$(git -C "$MR" rev-parse refs/remotes/origin/main) && git -C "$MR" branch -q yq-trunk "$YQT"
git -C "$MR" symbolic-ref refs/remotes/origin/main refs/heads/yq-trunk
refused "merged: a symbolic origin/<trunk> here refuses before any fetch" "symbolic or unreadable ref" "$AW" 'done' yq --merged
git -C "$MR" update-ref --no-deref refs/remotes/origin/main "$YQT" && git -C "$MR" branch -q -D yq-trunk
t "merged: a symbolic origin/<b> here keeps the remote and the branch it names" sh -c '"$0" done yq --merged &&
  git -C "$1" show-ref -q --verify refs/heads/worktree-yq && git -C "$2" show-ref -q --verify refs/heads/yq-keep' "$AW" "$GB" "$MR"
env -C "$MR" "$AW" new yr --no-start >/dev/null 2>&1 && git -C "$(wt yr)" checkout -q -b yr-topic && work yr yr.txt
git -C "$(wt yr)" checkout -q worktree-yr && git -C "$MR" branch -q -f yr-topic main
t "drop: the preview names a branch this worktree wrote that moved since" sh -c '"$0" done yr --drop | grep -q "branch kept (it moved.*: yr-topic$"' "$AW"
t "...and plain done names it kept" sh -c '"$0" done yr | grep -qx "branch kept: yr-topic"' "$AW"
env -C "$MR" "$AW" new ye --no-start >/dev/null 2>&1 && git -C "$(wt ye)" update-ref refs/heads/-e main && git -C "$(wt ye)" symbolic-ref HEAD refs/heads/-e
t "merged: a landed worktree on a branch named -e goes" "$AW" 'done' ye --merged
git -C "$MR" update-ref -d refs/heads/-e
refused "drop: an initialized submodule refuses" "submodule" "$AW" 'done' subm --drop
for k in xn:inner xb:inner.git; do
  env -C "$MR" "$AW" new "${k%:*}" --no-start >/dev/null 2>&1
  if [ "${k#*:}" = inner ]; then git init -q "$(wt "${k%:*}")/inner"; else git init -q --bare "$(wt "${k%:*}")/inner.git"; fi
  refused "drop: a nested repository ($k) refuses" "nested repository" "$AW" 'done' "${k%:*}" --drop
done
refused "done: --force is retired, naming --drop" "--drop" "$AW" 'done' xn --force

echo k2 > "$(wt yk)/yk.txt" && touch -t 200001010000 "$(wt yk)/yk.txt"
refused "done: a same-size edit that keeps the mtime refuses under an inherited git -c core.trustctime=false" "uncommitted" \
  env "GIT_CONFIG_PARAMETERS='core.trustctime=false'" "$AW" 'done' yk

# Plain done keeps every branch, and refuses to lose a commit only the worktree's reflog holds.
env -C "$MR" "$AW" new xp --no-start >/dev/null 2>&1 && git -C "$(wt xp)" checkout -q --detach && work xp xp.txt && XPO=$(git -C "$(wt xp)" rev-parse HEAD)
git -C "$(wt xp)" checkout -q worktree-xp
refused "done: a detached commit only the reflog holds refuses" "would drop the last ref" "$AW" 'done' xp
git -C "$(wt xp)" update-ref refs/worktree/keep "$("${GC[@]}" -C "$MR" commit-tree -m private "$(git -C "$MR" rev-parse 'main^{tree}')")"
git -C "$(wt xp)" branch -q xp-keep "$XPO"
printf '%s %s %s\n' "$(git -C "$MR" rev-parse main)" "$(git -C "$MR" rev-parse main~1)" "$(git -C "$(wt xp)" rev-parse refs/worktree/keep)" > "$MR/.git/info/grafts"
refused "done: a graft that fakes ancestry refuses plain done" "fake ancestry" "$AW" 'done' xp
refused "...and a drop preview" "fake ancestry" "$AW" 'done' xp --drop
rm -f "$MR/.git/info/grafts"
git -C "$MR" worktree add -q "$MR/.claude/worktrees/agent-p" -b worktree-agent-p main
t "done: an unregistered path (trailing slash) is removed, its branch kept" sh -c '"$0" done "$1/" && [ ! -d "$1" ] &&
  git -C "$2" show-ref -q --verify refs/heads/worktree-agent-p' "$AW" "$MR/.claude/worktrees/agent-p" "$MR"
git -C "$MR" worktree add -q "$MR/.claude/worktrees/agent-q" -b worktree-agent-q main
refused "done: a path with a .. component refuses" "native worktree path" "$AW" 'done' "$MR/.claude/worktrees/../worktrees/agent-q"
ln -s "$MR" "$S/mr-link"
t "drop: an unregistered path whose clone root is a link previews" "$AW" 'done' "$S/mr-link/.claude/worktrees/agent-q" --drop
for r in repo "repo"$'\n'; do git init -q -b main "$S/nlc/$r" && "${GC[@]}" -C "$S/nlc/$r" commit -q --allow-empty -m i &&
  git -C "$S/nlc/$r" worktree add -q "$S/nlc/$r/.claude/worktrees/task" -b worktree-task; done
refused "done: a path whose clone name ends in a newline refuses" "newline" "$AW" 'done' "$S/nlc/repo"$'\n'"/.claude/worktrees/task"
t "...and both worktrees stay" sh -c '[ -d "$0/repo/.claude/worktrees/task" ] && [ -d "$0/repo
/.claude/worktrees/task" ]' "$S/nlc"
git init -q --bare -b main "$S/fr.git" && git init -q -b main "$S/fr" && "${GC[@]}" -C "$S/fr" commit -q --allow-empty -m i
git -C "$S/fr" remote add origin "$S/fr.git" && git -C "$S/fr" push -q -u origin main
git -C "$S/fr" worktree add -q "$S/fr/.claude/worktrees/agent-r" -b worktree-agent-r main && FRO=$(git -C "$S/fr" rev-parse refs/remotes/origin/main)
git -C "$S/fr.git" update-ref refs/heads/main "$("${GC[@]}" -C "$S/fr.git" commit-tree -m rewritten 'main^{tree}')"
git -C "$S/fr" config fetch.showForcedUpdates false
refused "merged: a rewritten trunk refuses under fetch.showForcedUpdates=false" "no longer fast-forwards" "$AW" 'done' "$S/fr/.claude/worktrees/agent-r" --merged
t "...and the drop preview says so and leaves origin/main where it was" sh -c 'o=$("$0" done "$1" --drop) && printf "%s" "$o" | grep -q "no longer fast-forwards" &&
  [ "$(git -C "$2" rev-parse refs/remotes/origin/main)" = "$3" ]' "$AW" "$S/fr/.claude/worktrees/agent-r" "$S/fr" "$FRO"
mkrepo "$S/symc" && mkdir -p "$S/symc-real" && ln -s "$S/symc-real" "$S/symc/.claude"
git -C "$S/symc" worktree add -q "$S/symc/.claude/worktrees/agent-s" -b worktree-agent-s 2>/dev/null
refused "done: a path under a symlinked .claude refuses" "symlink" "$AW" 'done' "$S/symc/.claude/worktrees/agent-s"

# The reap: unregistered native worktrees of the known clones, idle past the floor and proven merged, go.
OLD=$(( $(date +%s) - 7200 )); STAMP=$(date -d "@$OLD" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$OLD" +%Y%m%d%H%M.%S)
age() { local g f; g=$(git -C "$1" rev-parse --absolute-git-dir) && for f in HEAD logs/HEAD index locked; do [ ! -e "$g/$f" ] || touch -t "$STAMP" "$g/$f"; done; }
agent() { git -C "${3:-$MR}" worktree add -q "${3:-$MR}/.claude/worktrees/$1" -b "worktree-$1" "${2:-main}" && echo "${3:-$MR}/.claude/worktrees/$1"; }
landed() { local p; p=$(agent "$1") && echo "$1" > "$p/$1.txt" && git -C "$p" add "$1.txt" && "${GC[@]}" -C "$p" commit -qm "$1" &&
  git -C "$p" push -q origin "worktree-$1" && merge_pr "$2" "worktree-$1"; }
landed agent-a 120 && landed agent-c 121 && landed agent-s 122 && landed agent-l 123 && landed agent-m 124 && landed agent-f 125
landed agent-z 126 && echo "claude agent agent-z (pid 0 start 1)" > "$MR/.git/worktrees/agent-z/locked"
AU=$(agent agent-u) && echo u > "$AU/u.txt" && git -C "$AU" add u.txt && "${GC[@]}" -C "$AU" commit -qm u
git -C "$MR" worktree add -q --detach "$MR/.claude/worktrees/agent-x" main && git -C "$MR" branch -q worktree-agent-x main~1
t "drop: a detached path with no row does not list worktree-<name>" sh -c 'o=$("$0" done "$1" --drop) && ! printf "%s" "$o" | grep -q worktree-agent-x' \
  "$AW" "$MR/.claude/worktrees/agent-x"
git -C "$MR" worktree add -q "$S/outside" -b outside-br main
sh -c : & DEAD=$!; wait "$DEAD"
sleep 300 & LIVE=$!
LSTART=$(sed 's/.*) //' "/proc/$LIVE/stat" 2>/dev/null | awk '{ print $20 }'); LSTART=${LSTART:-1}
echo "claude agent agent-s (pid $DEAD start 1)" > "$MR/.git/worktrees/agent-s/locked"
echo "claude agent agent-l (pid $LIVE start $LSTART)" > "$MR/.git/worktrees/agent-l/locked"
git -C "$MR" worktree lock --reason "keep me" "$MR/.claude/worktrees/agent-m"
git clone -q git@github.com:o/r.git "$S/c clone" && AK=$(agent agent-k origin/main "$S/c clone")
git clone -q git@github.com:o/r.git "$S/h clone" && AH=$(agent agent-h origin/main "$S/h clone")
git clone -q git@github.com:o/r.git "$S/k (copy)" && AY=$(agent agent-y origin/main "$S/k (copy)")
git -C "$MR" worktree add -q "$MR/.claude/worktrees/agent-n"$'\n'"$AH"$'\tx\tnative\t\nz' -b worktree-agent-n main
git clone -q git@github.com:o/r.git "$S/evil"$'\n'"$S/h clone" && ln -s "$S/evil"$'\n'"$S/h clone" "$S/evil-link"
mkdir -p "$S/psbin" && printf '#!/bin/sh\ncase " $* " in *" $PS_FAIL "*) echo "ps: fault" >&2; exit 1 ;; esac\nexec %s "$@"\n' "$(command -v ps)" > "$S/psbin/ps"
chmod +x "$S/psbin/ps"
mkdir -p "$S/fakehome/.agents" && echo "- hclone → $S/h clone" > "$S/fakehome/.agents/clones.md"
printf -- '- cclone → %s\n- ccopy → %s (copy)\n- kcopy → %s\n- nothing → %s/none (gone)\n- evil → %s\n' "$S/c clone" "$S/c clone" \
  "$S/k (copy)" "$S" "$S/evil-link" > "$AGENTS_DIR/clones.md"
refused "reap: the floor is checked again under the lock" "active in the last 60 minutes" \
  env AW_REAPING=1 "$AW" 'done' "$MR/.claude/worktrees/agent-f" --merged
"$AW" list --all 2>&1 | sed -n '/^unregistered worktrees/,$p' > "$S/la.out"
t "list --all: unregistered worktrees, native or outside the layout, and no registered one" sh -c 'grep -q "agent-a .*native" "$0" &&
  grep -q "$1 .*outside layout" "$0" && grep -q "agent-k" "$0" && ! grep -qF "$2" "$0"' "$S/la.out" "$(cd -P "$S/outside" && pwd -P)" "$(cd -P "$(wt xc)" && pwd -P)"
for a in agent-a agent-c agent-s agent-l agent-m agent-u agent-x agent-z; do age "$MR/.claude/worktrees/$a"; done; age "$AK"; age "$AH"; age "$AY"
(cd "$MR/.claude/worktrees/agent-c" && HOME="$S/fakehome" PATH="$S/psbin:$PATH" PS_FAIL="$LIVE" "$AW" 'done' --merged --unregistered) > "$S/reap.out" 2>&1
kill "$LIVE" 2>/dev/null; wait "$LIVE" 2>/dev/null
reaped() { grep -q "^removed: .*/$1\$" "$S/reap.out" && [ ! -d "$2" ]; }
kept() { grep -q "^kept: .*/$1 (.*$2" "$S/reap.out" && [ -d "$3" ]; }
t "reap: a landed, idle worktree goes with its branch" sh -c 'grep -q "^removed: .*/agent-a$" "$0" && ! git -C "$1" show-ref -q --verify refs/heads/worktree-agent-a' "$S/reap.out" "$MR"
t "reap: a stale Claude Code lock (dead pid) goes" reaped agent-s "$MR/.claude/worktrees/agent-s"
t "reap: one in a clones.md clone whose path holds a space goes" reaped agent-k "$AK"
t "reap: a live Claude Code lock is kept, also when ps fails on its pid" kept agent-l "live" "$MR/.claude/worktrees/agent-l"
t "reap: a manual lock is kept" kept agent-m "keep me" "$MR/.claude/worktrees/agent-m"
t "reap: a Claude Code lock naming pid 0 is kept" kept agent-z "locked" "$MR/.claude/worktrees/agent-z"
t "reap: a clones.md path whose whole text is a directory holding ' (' goes" reaped agent-y "$AY"
t "reap: unmerged commits are kept" kept agent-u "not proven merged" "$AU"
t "reap: one used in the last hour is kept" kept agent-f "used in the last hour" "$MR/.claude/worktrees/agent-f"
t "reap: the caller's working directory is kept" kept agent-c "working directory" "$MR/.claude/worktrees/agent-c"
t "reap: a detached one goes, and a same-named branch it never wrote survives" sh -c 'grep -q "^removed: .*/agent-x$" "$0" &&
  git -C "$1" show-ref -q --verify refs/heads/worktree-agent-x' "$S/reap.out" "$MR"
t "reap: clones.md is read from AGENTS_DIR only, paths forging a record or a clone name nothing, outside the layout nothing goes" \
  sh -c '[ -d "$0" ] && [ -d "$1" ]' "$AH" "$S/outside"
t "reap: registered worktrees are not touched" test -d "$(wt xc)"
refused "reap: --trunk is refused" "--trunk" "$AW" 'done' --merged --unregistered --trunk main
refused "reap: --confirm is not a reap flag" "--unregistered takes --merged alone" "$AW" 'done' --merged --unregistered --confirm "$(printf '%040d' 0)"
mkdir -p "$S/noclones"
t "reap: with no known clone, nothing is scanned" sh -c 'o=$(cd / && AGENTS_DIR="$0" "$1" done --merged --unregistered 2>&1) && [ -z "$o" ]' "$S/noclones" "$AW"
