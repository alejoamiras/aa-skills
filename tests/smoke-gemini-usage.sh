#!/usr/bin/env bash
# Smoke test for bin/gemini-usage: a copy of the tool and lib/usage.sh in a staged tree, beside the real
# worker-gemini.sh and its libs and a canned engine that answers from files next to it and records each call; a temp
# HOME and cache. One case runs the real launcher and engine instead, staged by tests/fixtures/agy-leg.sh over a
# compiled stand-in agy. No real agy, login or network. Off Linux only the cases that read the cache run.
# shellcheck disable=SC2016 # literal $… in sh -c bodies
set -uo pipefail
export LC_ALL=C
# So the cache dir staged below is mode 755, as one made before the tool set its own umask, on any caller's umask.
umask 022

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
BASE="${XDG_CACHE_HOME:-$HOME/.cache}"
{ mkdir -p "$BASE" && S="$(mktemp -d "$BASE/smoke-gemini-usage.XXXXXX")" && S="$(cd "$S" && pwd -P)"; } ||
  { echo "FAIL  fixture setup: a dir"; exit 1; }
T="$S/tree" E="$S/tree/skills/gemini/engines" GU="$S/home/.local/bin/gemini-usage"
SNAP="$S/home/.cache/gemini-usage/snapshot.tsv" LOCK="$S/home/.cache/gemini-usage/refresh.lock" FAIL=0 HOLD=""

gus_t() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
# Until no live process holds the tool's lock.
gus_settle() {
  local i=0 p
  while [ "$i" -lt 300 ]; do
    p=$(cat "$LOCK/pid" 2> /dev/null) && kill -0 "$p" 2> /dev/null || return 0
    sleep 0.1
    i=$((i + 1))
  done
}
gus_cleanup() {
  [ -n "$HOLD" ] && kill "$HOLD" 2> /dev/null
  touch "$E/go" 2> /dev/null
  gus_settle
  if [ -n "${KEEP:-}" ]; then echo "kept $S"; else rm -rf "$S"; fi
}
trap gus_cleanup EXIT
export HOME="$S/home" TMPDIR="$S/tmp" GUS_PLANTED=1
unset CLAUDECODE CLAUDE_PID GEMINI_WORKER CREW_WORKER CODEX_THREAD_ID XDG_CACHE_HOME

{ mkdir -p "$HOME/.local/bin" "$TMPDIR" "$T/bin" "$T/lib" "$E" "$T/skills/gemini/scripts" "${SNAP%/*}" "$S/darwin" &&
  cp "$ROOT/bin/gemini-usage" "$T/bin/" && cp "$ROOT/lib/usage.sh" "$ROOT/lib/director.sh" "$ROOT/lib/agy-repo.sh" "$ROOT/lib/sweep.sh" "$T/lib/" &&
  cp "$ROOT/skills/gemini/scripts/worker-gemini.sh" "$T/skills/gemini/scripts/" && ln -s "$T/bin/gemini-usage" "$GU" &&
  printf '#!/bin/sh\n[ "$1" = -s ] && echo Darwin || exec /usr/bin/uname "$@"\n' > "$S/darwin/uname" && chmod +x "$S/darwin/uname"; } ||
  { echo "FAIL  fixture setup: the staged tree"; exit 1; }
cat > "$E/agy" << 'EOF' || { echo "FAIL  fixture setup: the canned engine"; exit 1; }
#!/bin/bash
# Records "<pid> <args>" in calls and its environment as env.<pid>, waits while hold exists and go does not, sleeps
# for the seconds in sleep, then answers usage from out (@+<s> is <s> seconds after its start) and exits with rc;
# signin writes a login at the path in login.
d="${BASH_SOURCE[0]%/*}"
/usr/bin/env > "$d/env.$$"
export PATH=/usr/bin:/bin
start=$(date +%s)
printf '%s %s\n' "$$" "$*" >> "$d/calls"
i=0
while [ -f "$d/hold" ] && [ ! -f "$d/go" ] && [ "$i" -lt 600 ]; do sleep 0.1; i=$((i + 1)); done
[ -f "$d/sleep" ] && sleep "$(cat "$d/sleep")"
case $1 in
  usage)
    awk -v t="$start" '{ for (i = 1; i <= NF; i++) if ($i ~ /^@\+[0-9]+$/) $i = t + substr($i, 3) } 1' "$d/out"
    exit "$(cat "$d/rc")" ;;
  signin) l=$(cat "$d/login") && mkdir -p "${l%/*}" && echo x > "$l" && chmod 600 "$l" ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$E/agy"

gus_calls() { if [ -f "$E/calls" ]; then wc -l < "$E/calls" | tr -d ' '; else echo 0; fi; }
gus_fresh() { rm -f "$E/calls" "$E"/env.* "$E/sleep" "$E/hold" "$E/go" "$SNAP"; }
gus_answer() { printf '%s\n' "$1" > "$E/out" && echo "$2" > "$E/rc"; }
gus_at() { if [ "$1" = - ]; then printf -- -; else printf '%s' "$(($2 + $1))"; fi; }
# A snapshot row: week left and reset, session left and reset, observed at, note; each time "-" or seconds from now.
gus_snap() {
  local now
  now=$(date +%s)
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$(gus_at "$2" "$now")" "$3" "$(gus_at "$4" "$now")" "$(gus_at "$5" "$now")" "$6"
}
# Runs a tool call as <name>: $S/<name>.out, .err and .rc.
gus_run() { local n="$1"; shift; "$@" < /dev/null > "$S/$n.out" 2> "$S/$n.err"; echo "$?" > "$S/$n.rc"; }
# Call <name> exited <rc> with a stdout line matching the ERE <pattern> whole.
gus_is() { [ "$(cat "$S/$1.rc")" = "$2" ] && grep -Eqx -- "$3" "$S/$1.out"; }
gus_darwin() { env PATH="$S/darwin:$PATH" "$@"; }
NOW=$(date +%s)

# --- the cache only, on every platform ------------------------------------------------------------------------------
gus_run help "$GU" -h
gus_t "-h: the leading comment block, through the link install.sh makes" sh -c '[ "$(cat "$1.rc")" = 0 ] &&
  head -n 1 "$1.out" | grep -q "^gemini-usage — " && grep -q "gemini-usage gate" "$1.out" && ! grep -q "^#" "$1.out"' _ "$S/help"
gus_run c1 "$GU" --json --cached
gus_t "--json --cached: exit 1 with no snapshot, and no probe" sh -c '[ "$(cat "$1.rc")" = 1 ] && [ "$0" = 0 ]' "$(gus_calls)" "$S/c1"
gus_run c2 gus_darwin "$GU" statusline
sleep 1
gus_t "statusline: nothing with no snapshot, and no probe" sh -c '[ "$(cat "$1.rc")" = 0 ] && [ ! -s "$1.out" ] && [ "$0" = 0 ] &&
  [ ! -e "$2" ]' "$(gus_calls)" "$S/c2" "$SNAP"
gus_snap 87 +259000 99 +7980 -60 - > "$SNAP"
gus_run c3 "$GU" --json --cached
gus_t "--json --cached: the snapshot's row, parsed strictly" sh -c '[ "$(cat "$1.rc")" = 0 ] &&
  python3 -c "import json,sys; json.load(sys.stdin)" < "$1.out" && python3 -c "import json,sys
r = json.load(open(sys.argv[1]))
assert len(r) == 1 and r[0] == {\"account\": \"sub\", \"week_left_pct\": 87, \"week_resets_at\": int(sys.argv[2]) + 259000,
  \"session_left_pct\": 99, \"session_resets_at\": int(sys.argv[2]) + 7980, \"observed_at\": int(sys.argv[2]) - 60, \"note\": \"\"}, r" "$1.out" "$2"' _ "$S/c3" "$(cut -f5 "$SNAP" | awk '{ print $1 + 60 }')"
gus_run c4 "$GU" statusline
gus_t "statusline: one segment from a fresh snapshot, and no probe" sh -c '[ "$(cat "$1.rc")" = 0 ] && [ "$0" = 0 ] &&
  grep -Eqx "gemini 5h 99% 2h1[23]m · wk 87% 2d23h" "$1.out"' "$(gus_calls)" "$S/c4"
gus_run c5 "$GU" statusline --exact
gus_t "statusline --exact: a reset as its date and time" grep -Eqx \
  "gemini 5h 99% ([A-Z][a-z]{2} [0-9]{1,2} )?[0-9]{1,2}(:[0-9]{2})?(am|pm) · wk 87% [A-Z][a-z]{2} [0-9]{1,2} [0-9]{1,2}(:[0-9]{2})?(am|pm)" "$S/c5.out"
gus_snap 87 +259000 99 +7980 -4000 timeout > "$SNAP"
gus_run c6 gus_darwin "$GU" statusline
sleep 1
gus_t "statusline: an hour-old reading reads stale, and no probe" sh -c 'grep -Eqx "gemini 5h 99% .* \(stale\)" "$1.out" && [ "$0" = 0 ]' \
  "$(gus_calls)" "$S/c6"
gus_snap - - - - - login > "$SNAP"
gus_run c7 "$GU" statusline
gus_t "statusline: no login reads not signed in" grep -qx "gemini not signed in" "$S/c7.out"
# The cache dir: made mode 700 when missing; refused before any read when group or others can write it or it is a link.
CD="${SNAP%/*}"
gus_snap 87 +259000 99 +7980 -60 - > "$S/row"
rm -rf "$CD"
gus_run p1 "$GU" --json --cached
gus_t "cache: a missing cache dir is made mode 700" sh -c '[ "$(cat "$1.rc")" = 1 ] && ls -ld "$0" | grep -q "^drwx------"' "$CD" "$S/p1"
mkdir -p "$CD" && cp "$S/row" "$SNAP" && chmod 775 "$CD"
gus_run p2 "$GU" --json --cached
gus_run p3 "$GU" statusline
chmod 755 "$CD" && mv "$CD" "$CD.real" && ln -s "$CD.real" "$CD"
gus_run p4 "$GU" --json --cached
rm "$CD" && mv "$CD.real" "$CD"
gus_t "cache: one group can write, or a link to one, is refused before its row is read: exit 1, stdout empty" sh -c 'for n in p2 p3 p4; do
  [ "$(cat "$0/$n.rc")" = 1 ] && [ ! -s "$0/$n.out" ] && grep -q "group and others cannot write" "$0/$n.err" || exit 1; done' "$S"
gus_run p5 "$GU" --json --cached
gus_t "cache: an existing one of mode 755 is read" sh -c '[ "$(cat "$1.rc")" = 0 ] && grep -q "\"week_left_pct\":87," "$1.out"' _ "$S/p5"
chmod 664 "$SNAP"
gus_run p6 "$GU" --json --cached
cp "$S/row" "$S/row.link" && rm "$SNAP" && ln -s "$S/row.link" "$SNAP"
gus_run p7 "$GU" --json --cached
rm "$SNAP" && cp "$S/row" "$SNAP"
gus_t "cache: a snapshot group can write, or a link, is not read: exit 1, stdout empty" sh -c '[ "$(cat "$0.rc")$(cat "$1.rc")" = 11 ] &&
  [ ! -s "$0.out" ] && [ ! -s "$1.out" ]' "$S/p6" "$S/p7"
# Only relative entries on PATH, from a dir holding the first tools the tool runs, the interpreter included: an empty
# PATH would find them there. Both calls run the tool itself, so its first line picks the interpreter.
mkdir -p "$S/relbin" || echo "FAIL  fixture: a dir for relative entries"
for c in bash readlink dirname uname mkdir find cat; do
  printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$c" "$S/rel-ran" "$(command -v "$c")" > "$S/relbin/$c" && chmod +x "$S/relbin/$c" ||
    echo "FAIL  fixture: plant $c"
done
(cd "$S/relbin" && PATH=relbin exec "$GU" statusline) < /dev/null > "$S/p8.out" 2> "$S/p8.err"
gus_t "PATH: only relative entries exits 1 before any lookup" sh -c '[ "$0" = 1 ] && [ ! -e "$1" ] && grep -q "PATH holds no absolute dir" "$2"' "$?" "$S/rel-ran" "$S/p8.err"
(cd "$S" && PATH="relbin:$PATH" exec "$GU" --json --cached) < /dev/null > /dev/null 2>&1
gus_t "PATH: a relative entry first supplies neither the interpreter nor a tool" test ! -e "$S/rel-ran"
gus_run d1 gus_darwin "$GU"
gus_run d2 gus_darwin "$GU" gate
gus_run d3 gus_darwin "$GU" refresh
gus_run d4 gus_darwin "$GU" best
gus_t "off Linux: the table, refresh and best exit 1, the gate exits 3 with a stop line, and none probes" sh -c '
  [ "$(cat "$1.rc")$(cat "$3.rc")$(cat "$4.rc")" = 111 ] && grep -q "Linux only" "$1.err" && grep -q "Linux only" "$4.err" &&
  [ "$(cat "$2.rc")" = 3 ] && grep -Eqx "stop: .*Linux only" "$2.out" && [ "$0" = 0 ]' "$(gus_calls)" "$S/d1" "$S/d2" "$S/d3" "$S/d4"

[ "$(uname -s)" = Linux ] || { echo "skip  the cases that probe run on Linux only"; exit "$FAIL"; }
for c in python3 pgrep; do command -v "$c" > /dev/null || { echo "skip  $c not installed"; exit "$FAIL"; }; done

# --- probes through the canned engine -------------------------------------------------------------------------------
gus_fresh
gus_answer $'week 87 @+259000\nsession 99 @+7980' 0
gus_run t1 "$GU"
gus_t "table off a terminal: one probe, the box, the row, no colour" sh -c '[ "$(cat "$1.rc")" = 0 ] && [ "$0" = 1 ] &&
  grep -Eqx "│ sub +│  87%  2d23h +│  99%  2h1[23]m +│" "$1.out" && grep -q "^┌─" "$1.out" && grep -q "^  Gemini models" "$1.out" &&
  ! grep -q "$(printf "\033")" "$1.out"' "$(gus_calls)" "$S/t1"
gus_t "the engine got usage and the WORKER_* values only, its PATH absolute" sh -c 'p=$(cut -d" " -f1 "$1") && e="$2/env.$p" &&
  [ "$(cut -d" " -f2- "$1")" = usage ] && grep -q "^WORKER_PATH=/" "$e" && ! grep -Eq "^(WORKER_PATH=.*:[^/]|HOME=|XDG_CACHE_HOME=|GUS_PLANTED=)" "$e"' _ "$E/calls" "$E"
gus_run t2 "$GU" --exact
gus_run t3 "$GU" table --exact
gus_t "--exact: resets as a date and time, and a reading under 10 minutes old is reused" sh -c '[ "$0" = 1 ] &&
  grep -Eq "│ sub +│  87%  [A-Z][a-z]{2} [0-9]{1,2} [0-9]{1,2}(:[0-9]{2})?(am|pm) +│" "$1.out" && cmp -s "$1.out" "$2.out"' "$(gus_calls)" "$S/t2" "$S/t3"
gus_run j1 "$GU" --json
gus_t "--json: parsed strictly, from the reading" sh -c '[ "$(cat "$1.rc")" = 0 ] && python3 -c "import json,sys; json.load(sys.stdin)" < "$1.out" &&
  python3 -c "import json,sys; r = json.load(open(sys.argv[1]))[0]; assert r[\"week_left_pct\"] == 87 and r[\"note\"] == \"\" and r[\"session_resets_at\"] > r[\"observed_at\"], r" "$1.out"' _ "$S/j1"
gus_answer $'week 100 0\nsession 100 0' 0
gus_run r1 "$GU" refresh
gus_run t4 "$GU"
gus_run j2 "$GU" --json
gus_t "a window not started: idle in the table, a null reset in --json" sh -c '[ "$(cat "$1.rc")" = 0 ] && grep -Eqx "│ sub +│ 100%  idle +│ 100%  idle +│" "$2.out" &&
  python3 -c "import json,sys; r = json.load(open(sys.argv[1]))[0]; assert r[\"week_resets_at\"] is None and r[\"session_resets_at\"] is None and r[\"session_left_pct\"] == 100, r" "$3.out"' _ "$S/r1" "$S/t4" "$S/j2"
gus_fresh
gus_answer $'week 87 @+259000\nsession 99 @+7980' 0
gus_run x1 env XDG_CACHE_HOME="$S/xdg" "$GU" refresh
gus_run x2 env -i PATH="$PATH" HOME="$HOME" "$GU" gate
gus_t "the cache: a refresh under XDG_CACHE_HOME and the leg's gate under env -i share one snapshot, so one probe" sh -c '[ "$0" = 1 ] &&
  grep -qx "ok: week 87% left, 5h 99% left" "$1.out" && [ -f "$2" ] && [ ! -e "$3" ]' "$(gus_calls)" "$S/x2" "$SNAP" "$S/xdg"

# --- the gate -------------------------------------------------------------------------------------------------------
gus_fresh
gus_snap 87 +259000 99 +7980 -60 - > "$SNAP"
gus_run g1 "$GU" gate
gus_t "gate: a fresh reading over the floors is ok, exit 0, no probe" sh -c '[ "$0" = 0 ] && grep -qx "ok: week 87% left, 5h 99% left" "$1.out" &&
  [ "$(cat "$1.rc")" = 0 ]' "$(gus_calls)" "$S/g1"
gus_snap 7 +259000 99 +7980 -60 - > "$SNAP"
gus_run g2 "$GU" gate
gus_t "gate: the week under its floor stops, exit 1" gus_is g2 1 "stop: the week has 7% left, under its 10% floor"
gus_snap 87 +259000 0 +7980 -60 - > "$SNAP"
gus_run g3 "$GU" gate
gus_t "gate: a spent window stops, exit 1, back when it resets" gus_is g3 1 "stop: the 5h window is spent, back in 2h1[23]m"
gus_snap 50 +259000 0 - -60 - > "$SNAP"
gus_run g4 "$GU" gate
gus_t "gate: a window not started counts as full" gus_is g4 0 "ok: week 50% left, 5h 100% left"
gus_snap 87 +259000 99 +7980 -60 - > "$SNAP"
gus_run b1 "$GU" best
gus_snap 87 +259000 0 +7980 -60 - > "$SNAP"
gus_run b2 "$GU" best
gus_t "best: sub with the gate's verdict as the why, exit 0 even on a stop, no probe" sh -c '[ "$0" = 0 ] &&
  grep -qx "sub (week 87% left, 5h 99% left)" "$1.out" && grep -Eqx "sub \(the 5h window is spent, back in 2h1[23]m\)" "$2.out" &&
  [ "$(cat "$1.rc")$(cat "$2.rc")" = 00 ]' "$(gus_calls)" "$S/b1" "$S/b2"
gus_run g5 "$GU" gate now
gus_t "gate: an argument is a usage error, exit 2" sh -c '[ "$(cat "$1.rc")" = 2 ] && grep -q "usage: gemini-usage gate" "$1.err"' _ "$S/g5"
gus_snap 87 +259000 99 +7980 -60 - > "$SNAP" && chmod 775 "${SNAP%/*}"
gus_run gw "$GU" gate
chmod 755 "${SNAP%/*}"
gus_t "gate: a cache dir group can write is refused before its row is read: exit 3, a stop line naming it, no probe" sh -c '[ "$0" = 0 ] &&
  [ "$(cat "$1.rc")" = 3 ] && grep -Eqx "stop: no usable quota reading: .*/gemini-usage must be .*" "$1.out"' "$(gus_calls)" "$S/gw"
gus_fresh
gus_answer $'week 87 @+259000\nsession 99 @+7980' 0
gus_run b4 "$GU" best
gus_t "best: a cold cache probes once and answers from that reading" sh -c '[ "$0" = 1 ] && [ "$(cat "$1.rc")" = 0 ] &&
  [ "$(cat "$1.out")" = "sub (week 87% left, 5h 99% left)" ]' "$(gus_calls)" "$S/b4"
gus_fresh
gus_answer "note login" 3
gus_run g6 "$GU" gate
gus_run b3 "$GU" best
gus_t "best: no usable reading exits 1 with the reason on stderr" sh -c '[ "$(cat "$1.rc")" = 1 ] && [ ! -s "$1.out" ] &&
  grep -qx "gemini-usage: no usable reading: not signed in — run: gemini-usage login" "$1.err"' _ "$S/b3"
gus_run t5 "$GU"
gus_t "gate: no login exits 3 naming gemini-usage login" gus_is g6 3 "stop: no usable quota reading: not signed in — run: gemini-usage login"
gus_t "table: no login shows as a note on a row with no reading" sh -c 'grep -q "sub: not signed in — run: gemini-usage login" "$1.out" &&
  grep -Eqx "│ sub +│ - +│ - +│" "$1.out" && [ "$(cat "$2")" = "$(printf "%s\t%s\t%s\t%s\t%s\t%s" - - - - - login)" ]' _ "$S/t5" "$SNAP"
gus_fresh
gus_snap 87 +259000 99 +7980 -900 - > "$SNAP"
OLD=$(cut -f5 "$SNAP")
gus_answer "note error" 1
gus_run g7 "$GU" gate
gus_t "gate: a failing probe beside a 15-minute-old reading over the floors exits 3" sh -c '[ "$0" = 1 ] && [ "$(cat "$1.rc")" = 3 ] &&
  grep -qx "stop: no usable quota reading: the last quota probe failed" "$1.out"' "$(gus_calls)" "$S/g7"
gus_run t6 "$GU"
gus_t "a failed probe keeps the old row, shown stale with its note" sh -c '[ "$(cut -f1,3,5,6 "$1")" = "$(printf "87\t99\t%s\terror" "$2")" ] &&
  grep -Eqx "│ sub +│  87%  2d23h +│  99%  2h[0-9]+m +│" "$3.out" && grep -q "sub: numbers are 1[56]m old" "$3.out" &&
  grep -q "sub: the last quota probe failed" "$3.out"' _ "$SNAP" "$OLD" "$S/t6"
gus_answer "ERROR: the pin names another file"$'\n'"NEXT: run the pin step again" 4
gus_run g8 "$GU" gate
gus_t "gate: an engine refusal exits 3, its ERROR line on stderr" sh -c '[ "$(cat "$1.rc")" = 3 ] && grep -q "^stop: no usable quota reading: the engine refused" "$1.out" &&
  grep -qx "gemini-usage: engine: ERROR: the pin names another file" "$1.err"' _ "$S/g8"
gus_fresh
gus_answer $'week 87 @+259000\nsession 99 @+7980' 0
gus_snap 87 +259000 60 -60 -120 - > "$SNAP"
gus_run g9 "$GU" gate
gus_t "gate: a reading from before a passed reset is probed again" sh -c '[ "$0" = 1 ] && grep -qx "ok: week 87% left, 5h 99% left" "$1.out"' "$(gus_calls)" "$S/g9"
gus_fresh
gus_snap 87 +259000 99 +7980 +300 - > "$SNAP"
gus_run g10 "$GU" gate
gus_t "gate: a reading dated in the future is probed again" sh -c '[ "$0" = 1 ] && [ "$(cat "$1.rc")" = 0 ]' "$(gus_calls)" "$S/g10"
gus_fresh
{ gus_snap 87 +259000 99 +7980 -60 - && gus_snap 87 +259000 99 +7980 -60 -; } > "$SNAP"
gus_answer $'week 87 @+259000\nweek 87 @+259000\nsession 99 @+7980' 0
gus_run g11 "$GU" gate
gus_t "gate: a duplicate row is no reading, in the snapshot and in the engine's answer: exit 3" sh -c '[ "$0" = 1 ] && [ "$(cat "$1.rc")" = 3 ]' "$(gus_calls)" "$S/g11"
gus_fresh
gus_answer $'week 87 @+259000\nsession 50 @+1' 0
echo 2 > "$E/sleep"
gus_run g12 "$GU" gate
gus_t "gate: a reset that passes while the probe runs leaves no usable reading: exit 3" sh -c '[ "$0" = 1 ] && [ "$(cat "$1.rc")" = 3 ] &&
  grep -qx "stop: no usable quota reading: the reading went stale while the probe ran" "$1.out"' "$(gus_calls)" "$S/g12"

# A clock whose first `date +%s` reads the time in clock/now and each later one 700 s after the one before, counted
# in clock/n: past the 10-minute reuse window, so a reading judged usable at one read is stale at the next.
mkdir -p "$S/clock" && printf '#!/bin/sh\n[ "$1" = +%%s ] || exec %s "$@"\nn=$(cat "${0%%/*}/n" 2> /dev/null || echo 0)\necho $((n + 1)) > "${0%%/*}/n"\necho $(($(cat "${0%%/*}/now") + 700 * n))\n' \
  "$(command -v date)" > "$S/clock/date" && chmod +x "$S/clock/date" || { echo "FAIL  fixture setup: the clock"; exit 1; }
# A row dated by the clock's first read, so the tool's first read sees the same second.
gus_clock() { gus_fresh; date +%s > "$S/clock/now"; rm -f "$S/clock/n"; PATH="$S/clock:$PATH" gus_snap "$@" > "$SNAP"; rm -f "$S/clock/n"; }
gus_clock 0 +300 99 +7980 -60 -
gus_run k1 env PATH="$S/clock:$PATH" "$GU" gate
gus_clock 87 +259000 99 +7980 -590 -
gus_run k2 env PATH="$S/clock:$PATH" "$GU" gate
gus_t "gate: validity and verdict share one clock sample, so the week resetting or the reading aging past 10 minutes between them changes nothing" sh -c '
  [ "$(cat "$1.rc")" = 1 ] && grep -qx "stop: the week is spent, back in 5m" "$1.out" && [ "$(cat "$2")" = 1 ] && [ "$(cat "$3.rc")" = 0 ] && grep -qx "ok: week 87% left, 5h 99% left" "$3.out" && [ "$0" = 0 ]' \
  "$(gus_calls)" "$S/k1" "$S/clock/n" "$S/k2"
# Usable at the first read, stale at the table's own: its age and both cells come from that one read.
gus_clock 87 +256300 99 +1000 -590 -
gus_run k3 env PATH="$S/clock:$PATH" "$GU"
gus_t "table: the age note and both cells read the table's one clock sample, so the clock moving while it prints changes none" sh -c '
  [ "$0" = 0 ] && [ "$(cat "$1.rc")" = 0 ] && grep -Eqx "│ sub +│  87%  2d23h +│  99%  5m +│" "$1.out" && grep -q "sub: numbers are 21m old" "$1.out"' "$(gus_calls)" "$S/k3"
rm -f "$S/clock/n"
gus_t "lib: elapsed measures from one clock read" test "$(env PATH="$S/clock:$PATH" bash -c '. "$1"; elapsed $(($2 - 900))' _ "$T/lib/usage.sh" \
  "$(cat "$S/clock/now")")" = 15m

# Another probe holds the lock: the gate waits in its poll loop (a sleep child), then rereads.
gus_waiting() {
  local i=0
  while ! pgrep -P "$1" -x sleep > /dev/null && [ "$i" -lt 600 ]; do sleep 0.1; i=$((i + 1)); done
}
gus_fresh
gus_snap 87 +259000 99 +7980 -900 - > "$SNAP"
sleep 300 & HOLD=$!
mkdir -p "$LOCK" && echo "$HOLD" > "$LOCK/pid"
"$GU" gate < /dev/null > "$S/w1.out" 2> "$S/w1.err" & GP=$!
gus_waiting "$GP"
gus_snap 87 +259000 98 +7980 -1 - > "$SNAP"
rm -rf "$LOCK"
wait "$GP"; echo "$?" > "$S/w1.rc"
gus_t "gate: one that waited for the lock rereads the snapshot and never probes" sh -c '[ "$0" = 0 ] && grep -qx "ok: week 87% left, 5h 98% left" "$1.out" &&
  [ "$(cat "$1.rc")" = 0 ]' "$(gus_calls)" "$S/w1"
gus_snap 87 +259000 99 +7980 -900 - > "$SNAP"
mkdir -p "$LOCK" && echo "$HOLD" > "$LOCK/pid"
"$GU" gate < /dev/null > "$S/w2.out" 2> "$S/w2.err" & GP=$!
gus_waiting "$GP"
kill "$HOLD"; wait "$HOLD" 2> /dev/null; HOLD=""
wait "$GP"; echo "$?" > "$S/w2.rc"
gus_t "gate: a lock holder that dies leaving no usable reading exits 3, unprobed" sh -c '[ "$0" = 0 ] && [ "$(cat "$1.rc")" = 3 ] &&
  grep -qx "stop: no usable quota reading: another probe held the lock and left no usable reading" "$1.out"' "$(gus_calls)" "$S/w2"
rm -rf "$LOCK"

# A probe's row goes through a fresh temp name, never through a link planted where its pid would name one, and the
# lock dir it holds is private.
gus_fresh
gus_answer $'week 80 @+259000\nsession 90 @+7980' 0
: > "$E/hold"
"$GU" refresh < /dev/null > /dev/null 2>&1 & GP=$!
i=0; while [ "$(gus_calls)" = 0 ] && [ "$i" -lt 600 ]; do sleep 0.1; i=$((i + 1)); done
echo keep > "$S/victim" && ln -s "$S/victim" "$SNAP.$(cat "$LOCK/pid")" && ls -ld "$LOCK" > "$S/lockmode"
: > "$E/go"
wait "$GP"
gus_t "refresh: the row is published through a fresh temp name, not a link at the snapshot's name and the pid; the lock dir is 700" sh -c '
  [ "$(cat "$0")" = keep ] && [ -f "$1" ] && [ ! -L "$1" ] && [ "$(cut -f1,3 "$1")" = "$(printf "80\t90")" ] && grep -q "^drwx------" "$2"' \
  "$S/victim" "$SNAP" "$S/lockmode"
rm -f "$SNAP".*
# A snapshot path that links to a dir: the next probe's row replaces the link, and nothing lands in that dir.
gus_fresh
gus_answer $'week 70 @+259000\nsession 60 @+7980' 0
mkdir -p "$S/linkdir" && ln -s "$S/linkdir" "$SNAP"
gus_run lr "$GU" refresh
gus_t "refresh: a snapshot path linked to a dir is replaced by the row, nothing moved into the dir" sh -c '[ -f "$0" ] && [ ! -L "$0" ] &&
  [ "$(cut -f1,3 "$0")" = "$(printf "70\t60")" ] && [ -z "$(ls -A "$1")" ]' "$SNAP" "$S/linkdir"

# --- statusline on Linux: a stale snapshot refreshes in the background, never inline --------------------------------
gus_fresh
gus_answer $'week 80 @+259000\nsession 90 @+7980' 0
gus_snap 87 +259000 99 +7980 -4000 - > "$SNAP"
touch -d "@$((NOW - 4000))" "$SNAP"
cp "$SNAP" "$S/before.tsv"
: > "$E/hold"
gus_run s1 "$GU" statusline
gus_t "statusline: a stale snapshot shows at once, the probe still held" sh -c 'grep -Eqx "gemini 5h 99% .* \(stale\)" "$1.out" && cmp -s "$2" "$3"' _ "$S/s1" "$S/before.tsv" "$SNAP"
i=0; while [ "$(gus_calls)" = 0 ] && [ "$i" -lt 600 ]; do sleep 0.1; i=$((i + 1)); done
: > "$E/go"
gus_settle
gus_t "statusline: the background refresh then writes the new reading" sh -c '[ "$(cut -f1,3,6 "$1")" = "$(printf "80\t90\t-")" ]' _ "$SNAP"

# --- login ----------------------------------------------------------------------------------------------------------
NOAGENT=(env -u CLAUDECODE -u CLAUDE_PID -u GEMINI_WORKER -u CREW_WORKER -u CODEX_THREAD_ID)
LOGIN="$HOME/.gemini-accounts/sub/.gemini/antigravity-cli/antigravity-oauth-token"
echo "$LOGIN" > "$E/login"
gus_fresh
gus_snap 87 +259000 99 +7980 -60 - > "$SNAP"
gus_run l1 "${NOAGENT[@]}" "$GU" login
gus_t "login: exit 2 without a terminal, nothing started" sh -c '[ "$(cat "$1.rc")" = 2 ] && grep -q "own terminal" "$1.err" && [ "$0" = 0 ]' "$(gus_calls)" "$S/l1"
if command -v script > /dev/null && command -v tmux > /dev/null && command -v jq > /dev/null; then
  "${NOAGENT[@]}" CLAUDECODE=1 script -qec "$GU login" /dev/null < /dev/null > "$S/l2.out" 2>&1; echo "$?" > "$S/l2.rc"
  gus_t "login: under a terminal, CLAUDECODE alone exits 2, nothing started" sh -c '[ "$(cat "$1.rc")" = 2 ] && grep -q "CLAUDECODE is set" "$1.out" &&
    [ "$0" = 0 ] && [ -e "$2" ]' "$(gus_calls)" "$S/l2" "$SNAP"
  "${NOAGENT[@]}" script -qec "$GU login" /dev/null < /dev/null > "$S/l3.out" 2>&1; echo "$?" > "$S/l3.rc"
  gus_t "login: the owner's run reaches signin through worker-gemini.sh, then says what a new reading says" sh -c '[ "$(cat "$1.rc")" = 0 ] &&
    [ "$(cut -d" " -f2- "$2" | paste -sd, -)" = "signin $3,usage" ] && [ "$(cut -f1,3,6 "$4")" = "$(printf "80\t90\t-")" ] &&
    grep -q "^signed in: 80% of the week and 90% of the 5h left" "$1.out"' _ "$S/l3" "$E/calls" \
    "$HOME/.cache/gemini-worker/.tui" "$SNAP"
  gus_fresh
  gus_answer "note login" 3 && echo "$LOGIN-elsewhere" > "$E/login"
  "${NOAGENT[@]}" script -qec "$GU login" /dev/null < /dev/null > "$S/l5.out" 2>&1; echo "$?" > "$S/l5.rc"
  gus_t "login: a sign-in the engine cannot find exits 1 and names the file agy wrote" sh -c '[ "$(cat "$1.rc")" = 1 ] && ! grep -q "^signed in" "$1.out" &&
    grep -q "^agy wrote antigravity-oauth-token-elsewhere: if you did sign in" "$1.out"' _ "$S/l5"
  rm -f "$LOGIN-elsewhere"; echo "$LOGIN" > "$E/login"
  # A Codex session's own marker.
  gus_fresh
  gus_snap 87 +259000 99 +7980 -60 - > "$SNAP"
  "${NOAGENT[@]}" CODEX_THREAD_ID=x script -qec "$GU login" /dev/null < /dev/null > "$S/l4.out" 2>&1; echo "$?" > "$S/l4.rc"
  gus_t "login: under a terminal, CODEX_THREAD_ID alone exits 2, nothing started" sh -c '[ "$(cat "$1.rc")" = 2 ] && grep -q "CODEX_THREAD_ID is set" "$1.out" &&
    [ "$0" = 0 ] && [ -e "$2" ]' "$(gus_calls)" "$S/l4" "$SNAP"
else
  echo "skip  login under a terminal: script, tmux or jq not installed"
fi

# --- the real launcher and engine, from a dir holding a bunfig.toml and a .env --------------------------------------
if command -v bun > /dev/null && command -v jq > /dev/null; then
  # shellcheck source=fixtures/agy-leg.sh
  . "$ROOT/tests/fixtures/agy-leg.sh"
  R="$S/real/tree"
  { agy_stage "$S/real" "$ROOT" sub && mkdir -p "$R/bin" "$S/hostile" && cp "$ROOT/bin/gemini-usage" "$R/bin/" && cp "$ROOT/lib/usage.sh" "$ROOT/lib/director.sh" "$R/lib/" &&
    { printf 'if (process.env.GUS_DOTENV) require("node:fs").writeFileSync("%s", "loaded");\n' "$S/dotenv-mark" && cat "$R/skills/gemini/engines/agy.ts"; } > "$S/agy.ts" &&
    mv "$S/agy.ts" "$R/skills/gemini/engines/agy.ts" &&
    printf 'require("node:fs").appendFileSync("%s", process.argv.join(" ") + "\\n");\n' "$S/bunfig-mark" > "$S/hostile/mark.ts" &&
    echo 'preload = ["./mark.ts"]' > "$S/hostile/bunfig.toml" && echo GUS_DOTENV=loaded > "$S/hostile/.env" &&
    printf 'if (process.env.GUS_DOTENV) require("node:fs").writeFileSync("%s", "loaded");\n' "$S/dotenv-mark" > "$S/proof.ts" &&
    (cd "$S/hostile" && env -i PATH=/usr/bin:/bin "$(command -v bun)" "$S/proof.ts"); } > /dev/null 2>&1
  gus_t "fixture: Bun started in the hostile dir loads its bunfig.toml and its .env" test -s "$S/bunfig-mark" -a -s "$S/dotenv-mark"
  rm -f "$S/bunfig-mark" "$S/dotenv-mark"
  (cd "$S/hostile" && env -i PATH="$PATH" HOME="$S/realhome" "$R/bin/gemini-usage" gate) > "$S/a1.out" 2> "$S/a1.err"; echo "$?" > "$S/a1.rc"
  (cd "$S/hostile" && env -i PATH="$PATH" HOME="$S/realhome" "$R/bin/gemini-usage" --json --cached) > "$S/a2.out" 2> /dev/null
  gus_t "the real tool and launcher from that dir: the engine's reading admits a call, and neither file loads" sh -c '[ "$(cat "$1.rc")" = 0 ] &&
    grep -qx "ok: week 99% left, 5h 99% left" "$1.out" && [ ! -e "$3/bunfig-mark" ] && [ ! -e "$3/dotenv-mark" ] &&
    python3 -c "import json,sys; r = json.load(open(sys.argv[1]))[0]; assert r[\"week_resets_at\"] == int(sys.argv[2]) and r[\"note\"] == \"\", r" "$2" \
      "$(date -ud 2026-12-06T22:04:16Z +%s)"' _ "$S/a1" "$S/a2.out" "$S"
else
  echo "skip  the real launcher: bun or jq not installed"
fi

exit "$FAIL"
