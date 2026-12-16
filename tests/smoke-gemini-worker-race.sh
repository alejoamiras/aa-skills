#!/usr/bin/env bash
# Smoke test for the races of skills/gemini/scripts/worker-gemini.sh, on the fixture in tests/fixtures/gemini-worker.sh:
# two starts of one name or one worktree at once, and another worker taking a name between a send, wait or stop's
# owner check and its use.
# shellcheck disable=SC2016 # literal $… in sh -c bodies
# shellcheck source=fixtures/gemini-worker.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/gemini-worker.sh"

# --- races: two starts at once, and another worker taking the name between a check and its use ----------------------
# A tmux that holds a call at the moment a race needs: new-session waits up to 4 s for a second list-sessions, another
# start past its checks; once $S/rz/hold exists, the first read of an owner tag holds, after reading, until $S/rz/go.
{ mkdir -p "$S/rz-bin" && cat > "$S/rz-bin/tmux" << EOF && chmod +x "$S/rz-bin/tmux"; } || echo "FAIL  fixture: the holding tmux"
#!/bin/sh
r="$S/rz"
case " \$* " in
  *" list-sessions "*) : > "\$r/ls.\$\$" ;;
  *" new-session "*)
    i=0
    while [ "\$(ls "\$r" | grep -c '^ls\.')" -lt 2 ] && [ "\$i" -lt 40 ]; do sleep 0.1; i=\$((i + 1)); done ;;
esac
"$(command -v tmux)" "\$@"
rc=\$?
case " \$* " in
  *@gemini_owner*)
    if [ -e "\$r/hold" ] && mkdir "\$r/held" 2> /dev/null; then
      i=0
      while [ ! -e "\$r/go" ] && [ "\$i" -lt 300 ]; do sleep 0.1; i=\$((i + 1)); done
    fi ;;
esac
exit \$rc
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

# Director X's worker rq runs in WT4; director Y serves commands. gws_swap <send|wait|stop> <X's command...>: X's command
# holds after reading rq's owner; rq is then killed, and once nothing of it is left Y starts another rq in WT5 (for wait,
# Y also sends it m1 and waits for that turn); then X goes on. Sets RX, X's exit, with its stdout in $S/zx.out.
(cd "$S" && FD_QUEUE="$S/q-zy" fd_run claude "$S/zy" "$FLAG" -- true) || echo "FAIL  fixture: director Y"
DIRS+=("$(cat "$S/zy.pid")")
gws_swap() {
  local mode=$1 px py r
  shift
  (cd "$S" && FD_QUEUE="$S/q-zx$mode" fd_run claude "$S/zx$mode" "$FLAG" -- "$CLI" start "$WT4" --name rq) ||
    echo "FAIL  fixture: X's worker rq for $mode"
  DIRS+=("$(cat "$S/zx$mode.pid")")
  r="$HOME/stub/$(jq -rR 'fromjson? | select(.type == "spawned") | .pid' "$SR/rq/log.ndjson").json"
  rm -rf "$S/rz" && mkdir -p "$S/rz" && : > "$S/rz/hold"
  fd_as "$S/q-zx$mode" "$S/zx.out" "$S/zx.err" env PATH="$S/rz-bin:$PATH" "$@" & px=$!
  for _ in $(seq 100); do [ -d "$S/rz/held" ] && break; sleep 0.1; done
  tmux -L "$SOCK" kill-session -t =gemini-rq
  sh -c "$EMPTY" "$r"
  fd_as "$S/q-zy" /dev/null "$S/zy.err" "$CLI" start "$WT5" --name rq & py=$!
  if [ "$mode" = wait ]; then
    wait "$py"
    fd_as "$S/q-zy" /dev/null /dev/null "$CLI" send rq "$S/m1" && fd_as "$S/q-zy" /dev/null /dev/null "$CLI" wait rq 0 --timeout 30
  else
    for _ in $(seq 40); do kill -0 "$py" 2> /dev/null || break; sleep 0.1; done
  fi
  : > "$S/rz/go"
  wait "$px"; RX=$?
  wait "$py"
  : > "$S/q-zx$mode/quit"
}
gws_swap send "$CLI" send rq "$S/mx"
gws_t "race: a send holding after its owner check reaches neither the worker that took the name nor anything of it" sh -c '[ "$0" = 1 ] &&
  tmux -L "$1" has-session -t =gemini-rq && ! grep -rqF "for X only" "$2/rq"' "$RX" "$SOCK" "$SR"
fd_as "$S/q-zy" /dev/null /dev/null "$CLI" stop rq
gws_swap stop "$CLI" stop rq
gws_t "race: a stop holding after its owner check leaves the worker that took the name running" sh -c '[ "$0" = 0 ] &&
  tmux -L "$1" has-session -t =gemini-rq && [ "$(tmux -L "$1" show-options -qv -t =gemini-rq: @gemini_owner)" = "$2" ]' "$RX" "$SOCK" "$(cat "$S/zy.pid")"
fd_as "$S/q-zy" /dev/null /dev/null "$CLI" stop rq
gws_swap wait "$CLI" wait rq 0 --timeout 30
gws_t "race: a wait holding after its owner check reads only its own worker, gone, never the turns of the one that took the name" \
  sh -c '[ "$0" = 1 ] && grep -qx GEMINI_WORKER_STATE=gone "$1" && ! grep -q "^turn " "$1"' "$RX" "$S/zx.out"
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
: > "$S/q-zy/quit"

gws_tn "no worker session is left on either server" sh -c 'tmux -L "$0" list-sessions -F "#{session_name}" 2> /dev/null | grep -q "^gemini-" ||
  tmux -L "$1" list-sessions -F "#{session_name}" 2> /dev/null | grep -q "^gemini-"' "$SOCK" "$SOCK3"

exit "$FAIL"
