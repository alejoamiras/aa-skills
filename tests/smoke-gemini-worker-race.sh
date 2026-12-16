#!/usr/bin/env bash
# Smoke test for the races of skills/gemini/scripts/worker-gemini.sh, on the fixture in tests/fixtures/gemini-worker.sh:
# two starts of one name or one worktree at once, and another worker taking a name between a send, wait or stop's
# owner check and its use.
# shellcheck disable=SC2016 # literal $… in sh -c bodies
# shellcheck source=fixtures/gemini-worker.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/gemini-worker.sh"

# --- races: two starts at once, and another worker taking the name between a check and its use ----------------------
# A tmux that holds a call at the moment a race needs: new-session waits up to 4 s for a second finished list-sessions,
# another start past its checks, or with $S/rz/squat first makes the session that file names, as a launcher without the
# lock would. Until $S/rz/go: with $S/rz/hold, the first read of an owner tag outside a pane listing holds after
# reading; with $S/rz/prehold, wait's first look for the pump's pane holds before it reads; with $S/rz/stophold, a stop's
# first look at the session holds, after a has-session or before reading its name and tags; with $S/rz/killhold, a
# failed start's removal holds before it runs.
{ mkdir -p "$S/rz-bin" && cat > "$S/rz-bin/tmux" << EOF && chmod +x "$S/rz-bin/tmux"; } || echo "FAIL  fixture: the holding tmux"
#!/bin/sh
r="$S/rz"
held() {
  [ -e "\$r/\$1" ] && mkdir "\$r/held" 2> /dev/null || return 0
  i=0
  while [ ! -e "\$r/go" ] && [ "\$i" -lt 300 ]; do sleep 0.1; i=\$((i + 1)); done
}
case " \$* " in
  *" new-session "*)
    if [ -e "\$r/squat" ]; then "$(command -v tmux)" "\$1" "\$2" -f /dev/null new-session -d -s "\$(cat "\$r/squat")" sleep 600; fi
    i=0
    while [ ! -e "\$r/squat" ] && [ "\$(ls "\$r" | grep -c '^ls\.')" -lt 2 ] && [ "\$i" -lt 40 ]; do sleep 0.1; i=\$((i + 1)); done ;;
  *"#{pane_id},#{pane_pid}"*) held prehold ;;
  *"#{session_name},#{session_id},"*) held stophold ;;
  *kill-session*) held killhold ;;
esac
"$(command -v tmux)" "\$@"
rc=\$?
case " \$* " in
  *" list-sessions "*) : > "\$r/ls.\$\$" ;;
  *" new-session "*) ;;
  *" has-session "*) held stophold ;;
  *" list-panes "*) ;;
  *@gemini_owner*) held hold ;;
esac
exit \$rc
EOF
# And a sleep that, with $S/rz/sweephold, holds its first call until $S/rz/go: in a stop, the sweep's first pause.
{ cat > "$S/rz-bin/sleep" << EOF && chmod +x "$S/rz-bin/sleep"; } || echo "FAIL  fixture: the holding sleep"
#!/bin/sh
r="$S/rz"
if [ -e "\$r/sweephold" ] && mkdir "\$r/held" 2> /dev/null; then
  i=0
  while [ ! -e "\$r/go" ] && [ "\$i" -lt 300 ]; do "$(command -v sleep)" 0.1; i=\$((i + 1)); done
fi
exec "$(command -v sleep)" "\$@"
EOF
echo '{}' > "$HOME/stub.json"
RZ=(env GEMINI_WORKER_TMUX_SOCKET="$SOCK3" PATH="$S/rz-bin:$PATH")
# gws_race <name a> <worktree a> <name b> <worktree b>: directors za<a> and zb<a> start them at once on a fresh server,
# through the holding tmux, so each start's checks see no other worker; sets R1 and R2, their exits.
gws_race() {
  local p1 p2
  rm -rf "$S/rz" && mkdir -p "$S/rz"
  (cd "$S" && FD_QUEUE="$S/q-za$1" fd_run claude "$S/za$1" "$FLAG" -- "${RZ[@]}" "$CLI" start "$2" --name "$1") & p1=$!
  (cd "$S" && FD_QUEUE="$S/q-zb$1" fd_run claude "$S/zb$1" "$FLAG" -- "${RZ[@]}" "$CLI" start "$4" --name "$3") & p2=$!
  wait "$p1"; R1=$?
  wait "$p2"; R2=$?
  DIRS+=("$(cat "$S/za$1.pid")" "$(cat "$S/zb$1.pid")")
}
# The other start's refusal ($0, $1 the exits; $2, $3 their stderr) says $4, or that the lock stayed busy.
RACED='[ "$(printf "%s\n" "$0" "$1" | sort | tr "\n" " ")" = "0 2 " ] && cat "$2" "$3" | grep -qE "$4|busy: another start"'
gws_race rz "$WT4" rz "$WT5"
W=zarz && [ "$R1" = 0 ] || W=zbrz
gws_t "race: two starts of one name at once: one starts, the other exits 2, and the state dir is the one worker's" sh -c "$RACED"' &&
  [ "$(tmux -L "$5" list-sessions -F "#{session_name}" | grep -cx gemini-rz)" = 1 ] && [ -z "$(ls -d "$6"/rz.* 2> /dev/null)" ] &&
  jq -eR "fromjson? | select(.type == \"ready\")" "$6/rz/log.ndjson"' "$R1" "$R2" "$S/zarz.err" "$S/zbrz.err" "already exists" "$SOCK3" "$SR"
fd_as "$S/q-$W" /dev/null "$S/e" env GEMINI_WORKER_TMUX_SOCKET="$SOCK3" "$CLI" send rz "$S/m1"; rc=$?
gws_t "race: its director's send then takes the name lock at once: the tmux server the start began holds no lock" sh -c '[ "$0" = 0 ]' "$rc"
fd_as "$S/q-$W" /dev/null /dev/null env GEMINI_WORKER_TMUX_SOCKET="$SOCK3" "$CLI" stop rz
mkdir -p "$S/q-zarz" "$S/q-zbrz" && : > "$S/q-zarz/quit" && : > "$S/q-zbrz/quit"
gws_race ra "$WT4" rb "$WT4"
W=zara N=ra && [ "$R1" = 0 ] || W=zbra N=rb
gws_t "race: two starts in one worktree at once: one starts, the other exits 2, and one worker runs there" sh -c "$RACED"' &&
  [ "$(tmux -L "$5" list-sessions -F "#{@gemini_dir}" | grep -cxF "$6")" = 1 ]' "$R1" "$R2" "$S/zara.err" "$S/zbra.err" "already runs in" "$SOCK3" "$WT4"
fd_as "$S/q-$W" /dev/null /dev/null env GEMINI_WORKER_TMUX_SOCKET="$SOCK3" "$CLI" stop "$N"
mkdir -p "$S/q-zara" "$S/q-zbra" && : > "$S/q-zara/quit" && : > "$S/q-zbra/quit"

# Director X's worker rq runs in WT4; director Y serves commands. gws_swap <send|stop|wait|bind> <X's command...>: X's
# command holds after reading rq's owner (bind: before wait's first look for the session); rq is then killed, and once
# nothing of it is left Y starts another rq in WT5 (for wait, Y also sends it m1 and waits for that turn); then X goes
# on. Sets RX, X's exit, with its stdout in $S/zx.out, and RY, Y's start's and turn's exits.
(cd "$S" && FD_QUEUE="$S/q-zy" fd_run claude "$S/zy" "$FLAG" -- true) || echo "FAIL  fixture: director Y"
DIRS+=("$(cat "$S/zy.pid")")
gws_swap() {
  local mode=$1 px py r
  shift
  (cd "$S" && FD_QUEUE="$S/q-zx$mode" fd_run claude "$S/zx$mode" "$FLAG" -- "$CLI" start "$WT4" --name rq) ||
    echo "FAIL  fixture: X's worker rq for $mode"
  DIRS+=("$(cat "$S/zx$mode.pid")")
  r="$HOME/stub/$(jq -rR 'fromjson? | select(.type == "spawned") | .pid' "$SR/rq/log.ndjson").json"
  rm -rf "$S/rz" && mkdir -p "$S/rz"
  if [ "$mode" = bind ]; then : > "$S/rz/prehold"; else : > "$S/rz/hold"; fi
  fd_as "$S/q-zx$mode" "$S/zx.out" "$S/zx.err" env PATH="$S/rz-bin:$PATH" "$@" & px=$!
  for _ in $(seq 100); do [ -d "$S/rz/held" ] && break; sleep 0.1; done
  tmux -L "$SOCK" kill-session -t =gemini-rq
  sh -c "$EMPTY" "$r"
  fd_as "$S/q-zy" /dev/null "$S/zy.err" "$CLI" start "$WT5" --name rq & py=$!
  if [ "$mode" = wait ]; then
    wait "$py"; RY=$?
    fd_as "$S/q-zy" /dev/null /dev/null "$CLI" send rq "$S/m1" && fd_as "$S/q-zy" /dev/null /dev/null "$CLI" wait rq 0 --timeout 30
    RY+="$?"
  else
    for _ in $(seq 40); do kill -0 "$py" 2> /dev/null || break; sleep 0.1; done
  fi
  : > "$S/rz/go"
  wait "$px"; RX=$?
  [ "$mode" = wait ] || { wait "$py"; RY=$?; }
  : > "$S/q-zx$mode/quit"
}
gws_swap send "$CLI" send rq "$S/mx"
gws_t "race: a send holding after its owner check reaches neither the worker that took the name nor anything of it" sh -c '[ "$0$3" = 10 ] &&
  tmux -L "$1" has-session -t =gemini-rq && ! grep -rqF "for X only" "$2/rq"' "$RX" "$SOCK" "$SR" "$RY"
fd_as "$S/q-zy" /dev/null /dev/null "$CLI" stop rq
gws_swap stop "$CLI" stop rq
gws_t "race: a stop holding after its owner check leaves the worker that took the name running" sh -c '[ "$0$3" = 00 ] &&
  tmux -L "$1" has-session -t =gemini-rq && [ "$(tmux -L "$1" show-options -qv -t =gemini-rq: @gemini_owner)" = "$2" ]' "$RX" "$SOCK" "$(cat "$S/zy.pid")" "$RY"
fd_as "$S/q-zy" /dev/null /dev/null "$CLI" stop rq
gws_swap wait "$CLI" wait rq 0 --timeout 30
gws_t "race: a wait holding after its owner check reads only its own worker, gone, never the turns of the one that took the name" \
  sh -c '[ "$0$2" = 100 ] && grep -qx GEMINI_WORKER_STATE=gone "$1" && ! grep -q "^turn " "$1"' "$RX" "$S/zx.out" "$RY"
fd_as "$S/q-zy" /dev/null /dev/null "$CLI" stop rq
gws_swap bind "$CLI" wait rq 0 --timeout 30
gws_t "race: a wait that finds its worker gone while binding to it waits on that one, never on the one that took the name" \
  sh -c '[ "$0$2" = 10 ] && grep -qx GEMINI_WORKER_STATE=gone "$1"' "$RX" "$S/zx.out" "$RY"
fd_as "$S/q-zy" /dev/null /dev/null "$CLI" stop rq
# A ready line naming Y's pid with another start: the same pid, but another process.
{ mkdir -p "$SR/ru" && jq -cn --argjson p "$(cat "$S/zy.pid")" '{src: "gw", type: "ready", director: {pid: $p, start: "1"}, pid: 999999, sid: 999999, start: 1, marker: "ru.x"}' > "$SR/ru/log.ndjson"; } ||
  echo "FAIL  fixture: a worker whose director's pid was reused"
fd_as "$S/q-zy" /dev/null "$S/e" "$CLI" send ru "$S/m1"; rc=$?
fd_as "$S/q-zy" /dev/null "$S/e2" "$CLI" wait ru 0 --timeout 5; rc2=$?
fd_as "$S/q-zy" /dev/null "$S/e3" "$CLI" stop ru; rc3=$?
gws_t "pid reuse: send, wait and stop refuse a worker recorded with the caller's pid but another start time" sh -c '[ "$0$1$2" = 222 ] &&
  grep -q "another director" "$3" && grep -q "another director" "$4" && grep -q "another director" "$5"' "$rc" "$rc2" "$rc3" "$S/e" "$S/e2" "$S/e3"
rm -rf -- "$SR/ru"
# A live session tagged with Y's pid and another start time.
# Its first window is gone, so no pane 0.0 is left to read the tags from.
{ mkdir -p "$SR/rv/inbox" && tmux -L "$SOCK" new-session -d -s gemini-rv sleep 600 \; set-option @gemini_owner "$(cat "$S/zy.pid")" \; \
  set-option @gemini_owner_start 1 \; new-window -d sleep 600 \; kill-window -t =gemini-rv:0; } ||
  echo "FAIL  fixture: a session whose director's pid was reused"
fd_as "$S/q-zy" /dev/null "$S/e" "$CLI" send rv "$S/m1"; rc=$?
fd_as "$S/q-zy" /dev/null "$S/e2" "$CLI" wait rv 0 --timeout 5; rc2=$?
fd_as "$S/q-zy" /dev/null "$S/e3" "$CLI" stop rv; rc3=$?
gws_t "pid reuse: send, wait and stop refuse a live session tagged with the caller's pid but another start time, which lives on" \
  sh -c '[ "$0$1$2" = 222 ] && grep -q "another director" "$3" && grep -q "another director" "$4" && grep -q "another director" "$5" &&
  tmux -L "$6" has-session -t =gemini-rv && [ -z "$(ls -A "$7/inbox")" ]' "$rc" "$rc2" "$rc3" "$S/e" "$S/e2" "$S/e3" "$SOCK" "$SR/rv"
tmux -L "$SOCK" kill-session -t =gemini-rv
rm -rf -- "$SR/rv"
# A worker tagged before the start tag existed: its pid tag and its ready line, which names that pid and its start.
fd_as "$S/q-zy" /dev/null /dev/null "$CLI" start "$WT5" --name rp && tmux -L "$SOCK" set-option -u -t =gemini-rp: @gemini_owner_start ||
  echo "FAIL  fixture: a worker with no start tag"
fd_as "$S/q-zy" /dev/null "$S/e" "$CLI" send rp "$S/m1"; rc=$?
fd_as "$S/q-zy" /dev/null "$S/e2" "$CLI" stop rp; rc2=$?
gws_t "upgrade: a worker tagged with its director's pid alone is still its director's to send to and stop" sh -c '[ "$0$1" = 00 ] &&
  ! tmux -L "$2" has-session -t =gemini-rp' "$rc" "$rc2" "$SOCK"
# The owner opens a window of their own and swaps it to the front, so the first pane and the active one are no longer the
# pump's. Once wait has bound to its unanswered turn, the pump ends while that window keeps the session open: wait sees it gone
# at once.
echo '{"mode":"mute"}' > "$HOME/stub.json"
fd_as "$S/q-zy" /dev/null /dev/null "$CLI" start "$WT5" --name rw &&
  tmux -L "$SOCK" new-window -t =gemini-rw: sleep 600 \; swap-window -s =gemini-rw:0 -t =gemini-rw:1 \; select-window -t =gemini-rw:0 &&
  fd_as "$S/q-zy" /dev/null /dev/null "$CLI" send rw "$S/m1" || echo "FAIL  fixture: a busy worker whose pump is not in the first or the active pane"
echo '{}' > "$HOME/stub.json"
t0=$SECONDS
fd_as "$S/q-zy" "$S/o" "$S/e" "$CLI" wait rw 0 --timeout 30 & pw=$!
sleep 2
kill "$(tmux -L "$SOCK" display -p -t =gemini-rw:1.0 '#{pane_pid}')"
wait "$pw"; rc=$?
gws_t "pane: wait follows the pump's own pane wherever the owner moved it, and sees it end at once" sh -c '[ "$0" = 1 ] && [ "$1" -lt 15 ] &&
  grep -qx GEMINI_WORKER_STATE=gone "$2" && tmux -L "$3" has-session -t =gemini-rw' "$rc" "$((SECONDS - t0))" "$S/o" "$SOCK"
tmux -L "$SOCK" kill-session -t =gemini-rw
# A name equal to the worktree lock's file name under the old scheme, wt-<its hash>: one start, both locks.
H="wt-$(printf '%s' "$WT5" | sha256sum | head -c 32)"
fd_as "$S/q-zy" /dev/null "$S/e" "$CLI" start "$WT5" --name "$H"; rc=$?
gws_t "locks: a name that looks like a worktree lock still starts: the two kinds of lock never share a file" sh -c '[ "$0" = 0 ]' "$rc"
fd_as "$S/q-zy" /dev/null /dev/null "$CLI" stop "$H"
# A start whose stdin is a pane of another session on the same server, as a nested worker's launcher can be: tmux then
# takes that session as the one a command names when it names none. Every tag still lands on the new worker only.
tmux -L "$SOCK" new-session -d -s hostx sleep 600 && TTY=$(tmux -L "$SOCK" display -p -t =hostx: '#{pane_tty}') && [ -c "$TTY" ] ||
  echo "FAIL  fixture: a session whose pane's tty a start reads"
fd_as "$S/q-zy" /dev/null /dev/null sh -c 'exec "$@" < "$0"' "$TTY" "$CLI" start "$WT5" --name rh || echo "FAIL  fixture: a start on that tty"
gws_t "start: launched from a pane of another session on its server, its tags land on its own session and pane only" sh -c '
  [ "$(tmux -L "$0" show-options -qv -t =gemini-rh: @gemini_owner)" = "$1" ] && [ -n "$(tmux -L "$0" show-options -qv -t =gemini-rh: @gemini_launch)" ] &&
  [ "$(tmux -L "$0" display -p -t =gemini-rh: "#{@gemini_pump}")" = 1 ] &&
  [ "$(tmux -L "$0" show-options -qv -t =gemini-rh: @gemini_owner_start)" = "$(sed "s/.*) //" "/proc/$1/stat" | cut -d" " -f20)" ] &&
  [ "$(tmux -L "$0" show-options -qv -t =gemini-rh: @gemini_dir)" = "$(cd -P "$2" && pwd -P)" ] &&
  [ -z "$(tmux -L "$0" show-options -qv -t =hostx: @gemini_owner)$(tmux -L "$0" show-options -qv -t =hostx: @gemini_launch)" ] &&
  [ -z "$(tmux -L "$0" show-options -qv -t =hostx: @gemini_owner_start)$(tmux -L "$0" show-options -qv -t =hostx: @gemini_dir)" ] &&
  [ -z "$(tmux -L "$0" show-options -pqv -t =hostx: @gemini_pump)" ]' "$SOCK" "$(cat "$S/zy.pid")" "$WT5"
fd_as "$S/q-zy" /dev/null /dev/null "$CLI" stop rh
# The pump told another live director than start checked, as when that pid ends and is reused before the pump reads it.
# Before the removal a second pane joins its session, so only the removal itself, not the sweep, can end the session; the
# start's stdin is that same pane of another session.
cat "$S/zy.pid" > "$HOME/director-swap"
rm -rf "$S/rz" && mkdir -p "$S/rz" && : > "$S/rz/killhold"
(cd "$S" && fd_run claude "$S/zs" "$FLAG" -- sh -c 'exec "$@" < "$0"' "$TTY" env PATH="$S/rz-bin:$PATH" "$CLI" start "$WT5" --name rs) & px=$!
for _ in $(seq 150); do [ -d "$S/rz/held" ] && break; sleep 0.1; done
SPLIT=0 && tmux -L "$SOCK" split-window -d -t =gemini-rs: sleep 600 && SPLIT=1
: > "$S/rz/go"
wait "$px"; rc=$?
rm -f "$HOME/director-swap"
gws_t "start: a pump that recorded another director than start checked is removed, exit 4" sh -c '[ "$0$7" = 41 ] && [ -d "$6" ] &&
  tmux -L "$2" has-session -t =hostx &&
  grep -q "recorded director $3:[0-9]*, not $4:[0-9]* that start checked" "$1" && ! tmux -L "$2" has-session -t =gemini-rs &&
  jq -eR --argjson p "$3" "fromjson? | select(.type == \"ready\") | .director.pid == \$p" "$5"' "$rc" "$S/zs.err" "$SOCK" "$(cat "$S/zy.pid")" \
  "$(cat "$S/zs.pid")" "$SR/rs/log.ndjson" "$S/rz/held" "$SPLIT"
tmux -L "$SOCK" kill-session -t =hostx
# The owner splits the pump's window and the pump then ends: the owner's pane is now the first, and a wait that binds
# after that finds no pump. A session with neither the start tag nor the pane tag has its pump in its first pane.
fd_as "$S/q-zy" /dev/null /dev/null "$CLI" start "$WT5" --name rx && tmux -L "$SOCK" split-window -d -t =gemini-rx:0 sleep 600 &&
  kill "$(tmux -L "$SOCK" list-panes -t =gemini-rx:0 -F '#{@gemini_pump},#{pane_pid}' | sed -n 's/^1,//p')" ||
  echo "FAIL  fixture: a worker whose pump ended beside the owner's pane"
for _ in $(seq 50); do [ "$(tmux -L "$SOCK" list-panes -t =gemini-rx:0 | wc -l)" = 1 ] && break; sleep 0.1; done
t0=$SECONDS
fd_as "$S/q-zy" "$S/o" /dev/null "$CLI" wait rx 0 --timeout 30; rc=$?
gws_t "pane: a wait that binds once the pump's pane is gone, the owner's left first, reports it gone at once" sh -c '[ "$0" = 1 ] &&
  [ "$1" -lt 15 ] && grep -qx GEMINI_WORKER_STATE=gone "$2"' "$rc" "$((SECONDS - t0))" "$S/o"
fd_as "$S/q-zy" /dev/null /dev/null "$CLI" stop rx
fd_as "$S/q-zy" /dev/null /dev/null "$CLI" start "$WT5" --name ry &&
  tmux -L "$SOCK" set-option -u -t =gemini-ry: @gemini_owner_start \; set-option -p -u -t =gemini-ry:0.0 @gemini_pump &&
  fd_as "$S/q-zy" /dev/null /dev/null "$CLI" send ry "$S/m1" || echo "FAIL  fixture: a worker with neither the start tag nor the pane tag"
fd_as "$S/q-zy" "$S/o" /dev/null "$CLI" wait ry 0 --timeout 30; rc=$?
gws_t "upgrade: a worker with neither the start tag nor the pane tag is waited on at its first pane" sh -c '[ "$0" = 0 ] &&
  grep -q "^turn 1:" "$1"' "$rc" "$S/o"
fd_as "$S/q-zy" /dev/null /dev/null "$CLI" stop ry
# A launcher that takes no lock makes the name between start's check and its new-session.
rm -rf "$S/rz" && mkdir -p "$S/rz" && echo gemini-rk > "$S/rz/squat"
fd_as "$S/q-zy" /dev/null "$S/e" env PATH="$S/rz-bin:$PATH" "$CLI" start "$WT5" --name rk; rc=$?
gws_t "start: a name taken in between by a launcher without the lock ends start with exit 4, that session left running" sh -c '[ "$0" = 4 ] &&
  tmux -L "$1" has-session -t =gemini-rk && grep -q "nothing was removed" "$2"' "$rc" "$SOCK" "$S/e"
tmux -L "$SOCK" kill-session -t =gemini-rk
rm -f "$S/rz/squat"
# gws_stoplock <queue> <socket> <name>: that director's stop of worker <name> in WT5, whose child ignores TERM, holds at
# its sweep's first pause while another director starts in WT5. Sets WAITED, 1 when a second after reaching the worktree
# lock that start still waited on it with no session made, and RX and RS, the stop's and the start's exits.
LIVE='{ sub(/.*\) /, ""); exit ($1 == "Z") }'
gws_stoplock() {
  local px py cli=""
  echo '{"child":true}' > "$HOME/stub.json"
  fd_as "$1" /dev/null /dev/null env GEMINI_WORKER_TMUX_SOCKET="$2" "$CLI" start "$WT5" --name "$3" || echo "FAIL  fixture: $3 and its child"
  echo '{}' > "$HOME/stub.json"
  rm -rf "$S/rz" && mkdir -p "$S/rz" && : > "$S/rz/sweephold"
  fd_as "$1" /dev/null /dev/null env GEMINI_WORKER_TMUX_SOCKET="$2" PATH="$S/rz-bin:$PATH" "$CLI" stop "$3" & px=$!
  for _ in $(seq 100); do [ -d "$S/rz/held" ] && break; sleep 0.1; done
  rm -f "$S/zt$3.pid"
  (cd "$S" && fd_run claude "$S/zt$3" "$FLAG" -- env GEMINI_WORKER_TMUX_SOCKET="$2" "$CLI" start "$WT5" --name "${3}b") & py=$!
  for _ in $(seq 30); do
    [ -s "$S/zt$3.pid" ] && cli=$(pgrep -P "$(cat "$S/zt$3.pid")") && pgrep -P "$cli" -fx "flock -w 10 9" > /dev/null && break
    sleep 0.1
  done
  sleep 1
  WAITED=0 && [ -d "$S/rz/held" ] && [ -n "$cli" ] && pgrep -P "$cli" -fx "flock -w 10 9" > /dev/null &&
    ! tmux -L "$2" has-session -t "=gemini-${3}b" 2> /dev/null && WAITED=1
  : > "$S/rz/go"
  wait "$px"; RX=$?
  wait "$py"; RS=$?
  env GEMINI_WORKER_TMUX_SOCKET="$2" "$CLI" stop "${3}b" --force > /dev/null 2>&1
}
gws_stoplock "$S/q-zy" "$SOCK" rl
gws_t "stop: a start in the stopped worker's worktree waits on its lock through the sweep, then starts" \
  sh -c '[ "$0$1$2" = 100 ]' "$WAITED" "$RX" "$RS"
# The owner's stop holds the worktree lock when it reads the owner, so no wait for it falls between that check and the
# kill; and when a client without the lock swaps in a session of that name meanwhile, even one with the same owner tags,
# the kill leaves it.
fd_as "$S/q-zy" /dev/null /dev/null "$CLI" start "$WT5" --name rn || echo "FAIL  fixture: rn"
rm -rf "$S/rz" && mkdir -p "$S/rz" && : > "$S/rz/hold"
fd_as "$S/q-zy" /dev/null /dev/null env PATH="$S/rz-bin:$PATH" "$CLI" stop rn & px=$!
for _ in $(seq 100); do [ -d "$S/rz/held" ] && break; sleep 0.1; done
L=0 && flock -n "$SR/.locks/wt.$(printf '%s' "$WT5" | sha256sum | head -c 32)" true || L=1
YS=$(sed 's/.*) //' "/proc/$(cat "$S/zy.pid")/stat" | cut -d' ' -f20)
tmux -L "$SOCK" kill-session -t =gemini-rn && tmux -L "$SOCK" new-session -d -s gemini-rn sleep 600 \; \
  set-option @gemini_owner "$(cat "$S/zy.pid")" \; set-option @gemini_owner_start "$YS" \; set-option @swapped 1 ||
  echo "FAIL  fixture: a session swapped in under rn's name"
: > "$S/rz/go"
wait "$px"; rc=$?
gws_t "stop: the worktree lock is held when the owner is read, and the kill leaves a session swapped in since" sh -c '[ "$0$1" = 01 ] &&
  [ "$(tmux -L "$2" show-options -qv -t =gemini-rn: @swapped)" = 1 ]' "$rc" "$L" "$SOCK"
tmux -L "$SOCK" kill-session -t =gemini-rn
# Owner tags that are not digits, which tmux would read as format code, leave a forced stop to the session's id alone.
{ mkdir -p "$SR/ri" && tmux -L "$SOCK" new-session -d -s gemini-ri sleep 600 \; set-option @gemini_owner "#(touch $S/ran)" \; \
  set-option @gemini_owner_start 1; } || echo "FAIL  fixture: a session with an owner tag that is format code"
"$CLI" stop ri --force > /dev/null 2>&1; rc=$?
gws_t "stop: --force ends a session whose owner tag is not digits, by its id, and runs nothing of it" sh -c '[ "$0" = 0 ] &&
  ! tmux -L "$1" has-session -t =gemini-ri && sleep 1 && [ ! -e "$2" ]' "$rc" "$SOCK" "$S/ran"
rm -rf -- "$SR/ri"
# A start whose pump dies at once, alone on a fresh server: before its removal the server empties and exits, and a
# launcher without the lock makes the name on a new one, which reuses the id. The removal leaves that session alone.
echo '{"mode":"exit"}' > "$HOME/stub.json"
rm -rf "$S/rz" && mkdir -p "$S/rz" && : > "$S/rz/killhold"
fd_as "$S/q-zy" /dev/null /dev/null env GEMINI_WORKER_TMUX_SOCKET="$SOCK5" PATH="$S/rz-bin:$PATH" "$CLI" start "$WT5" --name rj & px=$!
for _ in $(seq 150); do [ -d "$S/rz/held" ] && break; sleep 0.1; done
for _ in $(seq 50); do tmux -L "$SOCK5" list-sessions > /dev/null 2>&1 || break; sleep 0.1; done
tmux -L "$SOCK5" -f /dev/null new-session -d -s gemini-rj sleep 600
: > "$S/rz/go"
wait "$px"; rc=$?
echo '{}' > "$HOME/stub.json"
gws_t "start: a failed launch removes only its own session, never one that took its name and id" sh -c '[ "$0" = 4 ] && [ -d "$2" ] &&
  [ "$(tmux -L "$1" display -p -t =gemini-rj: "#{session_id}")" = "\$0" ]' "$rc" "$SOCK5" "$S/rz/held"
tmux -L "$SOCK5" kill-server
: > "$S/q-zy/quit"

# --- a server that emptied and restarted reuses session ids ---------------------------------------------------------
# On a fresh server the worker is $0; once it is killed the server exits, and the next session anyone makes is $0 too.
R4=(env GEMINI_WORKER_TMUX_SOCKET="$SOCK4" PATH="$S/rz-bin:$PATH")
# gws_reuse <director prefix> <name> <owner> <start> <its command...>: the director's command, through the holding tmux,
# holds after reading the worker's owner; the worker is killed, then session gemini-other, tagged <owner>:<start>, takes
# its id. Sets RX and REUSED (1 when the id was reused).
gws_reuse() {
  local q=$1 n=$2 own=$3 st=$4 px id r
  shift 4
  id=$(tmux -L "$SOCK4" display -p -t "=gemini-$n:" '#{session_id}')
  r="$HOME/stub/$(jq -rR 'fromjson? | select(.type == "spawned") | .pid' "$SR/$n/log.ndjson").json"
  rm -rf "$S/rz" && mkdir -p "$S/rz" && : > "$S/rz/hold"
  fd_as "$q" "$S/zx.out" "$S/zx.err" "${R4[@]}" "$@" & px=$!
  for _ in $(seq 100); do [ -d "$S/rz/held" ] && break; sleep 0.1; done
  tmux -L "$SOCK4" kill-session -t "=gemini-$n"
  sh -c "$EMPTY" "$r"
  tmux -L "$SOCK4" -f /dev/null new-session -d -s gemini-other sleep 600 \; set-option @gemini_owner "$own" \; set-option @gemini_owner_start "$st"
  REUSED=0 && [ "$(tmux -L "$SOCK4" display -p -t =gemini-other: '#{session_id}')" = "$id" ] && REUSED=1
  : > "$S/rz/go"
  wait "$px"; RX=$?
}
(cd "$S" && FD_QUEUE="$S/q-x4" fd_run claude "$S/x4" "$FLAG" -- env GEMINI_WORKER_TMUX_SOCKET="$SOCK4" "$CLI" start "$WT4" --name r4) ||
  echo "FAIL  fixture: a worker alone on a fresh server"
DIRS+=("$(cat "$S/x4.pid")")
gws_reuse "$S/q-x4" r4 1 1 "$CLI" wait r4 0 --timeout 30
gws_t "reuse: a wait whose worker's session id now names another director's session reports its own gone" \
  sh -c '[ "$0$1" = 11 ] && grep -qx GEMINI_WORKER_STATE=gone "$2"' "$RX" "$REUSED" "$S/zx.out"
: > "$S/q-x4/quit"
tmux -L "$SOCK4" kill-server
(cd "$S" && CREW_WORKER=1 AGENT_MAY_START=gemini FD_QUEUE="$S/q-w4" fd_run claude "$S/w4" "$FLAG" -- env GEMINI_WORKER_TMUX_SOCKET="$SOCK4" \
  "$CLI" start "$WT4" --name r5) || echo "FAIL  fixture: a sub-worker alone on a fresh server"
W4=$(cat "$S/w4.pid") && DIRS+=("$W4")
gws_reuse "$S/q-w4" r5 "$W4" "$(sed 's/.*) //' "/proc/$W4/stat" | cut -d' ' -f20)" "$CLI" stop r5
gws_t "reuse: a worker's stop of its own child leaves the session that took the child's id, its owner's too" \
  sh -c '[ "$0$1" = 01 ] && tmux -L "$2" has-session -t =gemini-other' "$RX" "$REUSED" "$SOCK4"
# Its child tagged with the pid alone, with a second pane that outlives the pump: only the kill ends the session.
fd_as "$S/q-w4" /dev/null /dev/null env GEMINI_WORKER_TMUX_SOCKET="$SOCK4" "$CLI" start "$WT5" --name r7 &&
  tmux -L "$SOCK4" set-option -u -t =gemini-r7: @gemini_owner_start \; split-window -d -t =gemini-r7: sleep 600 ||
  echo "FAIL  fixture: a sub-worker's child tagged with the pid alone"
fd_as "$S/q-w4" /dev/null /dev/null env GEMINI_WORKER_TMUX_SOCKET="$SOCK4" "$CLI" stop r7; rc=$?
gws_t "upgrade: a worker's stop of its own child tagged with the pid alone kills its session, every pane" sh -c '[ "$0" = 0 ] &&
  ! tmux -L "$1" has-session -t =gemini-r7' "$rc" "$SOCK4"
# The child's session ends between its stop's look at it and its read of the tags: that stop still sweeps what agy left.
echo '{"child":true}' > "$HOME/stub.json"
fd_as "$S/q-w4" /dev/null /dev/null env GEMINI_WORKER_TMUX_SOCKET="$SOCK4" "$CLI" start "$WT5" --name r8 || echo "FAIL  fixture: a sub-worker's child r8"
echo '{}' > "$HOME/stub.json"
C=$(jq -r .child "$HOME/stub/$(jq -rR 'fromjson? | select(.type == "spawned") | .pid' "$SR/r8/log.ndjson").json")
rm -rf "$S/rz" && mkdir -p "$S/rz" && : > "$S/rz/stophold"
fd_as "$S/q-w4" /dev/null "$S/e" "${R4[@]}" "$CLI" stop r8 & px=$!
for _ in $(seq 100); do [ -d "$S/rz/held" ] && break; sleep 0.1; done
tmux -L "$SOCK4" kill-session -t =gemini-r8
: > "$S/rz/go"
wait "$px"; rc=$?
gws_t "stop: a worker's child whose session ends while its stop reads it is swept, not refused as another's" sh -c '[ "$0" = 0 ] &&
  ! awk "$1" "/proc/$2/stat" 2> /dev/null' "$rc" "$LIVE" "$C"
gws_stoplock "$S/q-w4" "$SOCK4" r9
gws_t "stop: under a worker too, a start in the stopped child's worktree waits on its lock through the sweep" \
  sh -c '[ "$0$1$2" = 100 ]' "$WAITED" "$RX" "$RS"
: > "$S/q-w4/quit"
tmux -L "$SOCK4" kill-server

gws_tn "no worker session is left on any server" sh -c 'for k; do tmux -L "$k" list-sessions -F "#{session_name}" 2> /dev/null; done |
  grep -q "^gemini-"' _ "$SOCK" "$SOCK3" "$SOCK4"

exit "$FAIL"
