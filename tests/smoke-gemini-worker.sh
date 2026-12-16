#!/usr/bin/env bash
# Smoke test for skills/gemini/scripts/worker-gemini.sh: real tmux on private sockets, real Bun, a temp HOME and a stand-in
# agy compiled from tests/fixtures/agy-stub.ts. Only what a worker needs is staged in a temp tree (the launcher, the CLI,
# the shims, lib/director.sh, lib/agy-repo.sh and lib/sweep.sh), with an engines/agy.ts that is a harness running the real pump core
# with that home, short limits and real signals. No consult entry point, real agy, key or network.
# shellcheck disable=SC2016 # literal $… in sh -c bodies
set -uo pipefail
export LC_ALL=C

[ "$(uname -s)" = Linux ] || { echo "skip  Linux only"; exit 0; }
for c in tmux python3 jq script pgrep bun git; do command -v "$c" > /dev/null || { echo "skip  $c not installed"; exit 0; }; done
jq -n --raw-output0 '""' > /dev/null 2>&1 || { echo "FAIL  jq 1.7 or later is needed (--raw-output0)"; exit 1; }

umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
S="$(mktemp -d)" && S="$(cd "$S" && pwd -P)" || { echo "FAIL  fixture setup: a temp dir"; exit 1; }
SOCK="gws-$$" SOCK2="gws2-$$" FLAG=--dangerously-skip-permissions
CLI="$S/tree/skills/gemini/scripts/worker-gemini.sh" SR="$S/home/.cache/gemini-worker" DIRS=() RACE=() FAIL=0
gws_t() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
gws_tn() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "FAIL  $label (expected failure)"; FAIL=1; else echo "ok    $label"; fi; }
# Workers first, by the CLI's own stop, then the two racing tui calls (each timeout passes TERM on, then KILLs), the
# directors and the two tmux servers this run made.
gws_cleanup() {
  local d
  local -a stops=()
  shopt -s nullglob
  for d in "$SR"/*/; do
    d="${d%/}"
    [[ ${d##*/} == *.* ]] || { "$CLI" stop "${d##*/}" --force > /dev/null 2>&1 & stops+=("$!"); }
  done
  ((${#stops[@]})) && wait "${stops[@]}"
  ((${#RACE[@]})) && { kill "${RACE[@]}" 2> /dev/null; wait "${RACE[@]}" 2> /dev/null; }
  ((${#DIRS[@]})) && kill "${DIRS[@]}" 2> /dev/null
  tmux -L "$SOCK" kill-server 2> /dev/null
  tmux -L "$SOCK2" kill-server 2> /dev/null
  # kill-server leaves the socket files behind.
  rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$SOCK" "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$SOCK2"
  if [ -n "${KEEP:-}" ]; then echo "kept $S"; else rm -rf "$S"; fi
}
trap gws_cleanup EXIT
export GEMINI_WORKER_TMUX_SOCKET="$SOCK" HOME="$S/home" TMPDIR="$S/tmp" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GWS_FIFO="$S/rc.fifo" CLAUDE_CODE_MESSAGING_TOKEN=director-secret
unset TMUX CLAUDE_PID GEMINI_WORKER CREW_WORKER CODEX_THREAD_ID AGENT_WRITER AGENT_CONSULT ORCHY_LEAD
CANARY=AIzaQz1Rx2Sw3Tv4Uu5Vt6Ws7Xr8Yq9Zp0Ao1Bn2Cm3
# A subscription home with a fake login, staged from the start: key mode never looks there.
SUBH="$HOME/.gemini-accounts/sub" LOGIN="$HOME/.gemini-accounts/sub/.gemini/antigravity-cli/antigravity-oauth-token"
REPO="$S/repo" WT1="$S/repo/.claude/worktrees/w1" WT2="$S/repo/.claude/worktrees/w2" WT3="$S/repo/.claude/worktrees/w3"

# --- fixtures: the stub, the home, the tree, the repo ---------------------------------------------------------------
{ mkdir -p "$HOME/bin" "$HOME/.agents" "$HOME/.gemini/antigravity-cli" "$HOME/.config/gemini" "$TMPDIR" "$S/agents" "$S/tree/skills" &&
  bun build --compile --outfile "$S/agy-stub" "$ROOT/tests/fixtures/agy-stub.ts" > /dev/null &&
  cp "$S/agy-stub" "$HOME/bin/agy" && SHA=$(sha256sum "$HOME/bin/agy" | cut -d' ' -f1) &&
  printf 'path=%s\nsha256=%s\nversion=1.5.15-stub\n' "$HOME/bin/agy" "$SHA" > "$HOME/.agents/gemini-agy" &&
  echo key > "$HOME/.agents/gemini-auth" && echo '{ "modelProvider": "gemini" }' > "$HOME/.gemini/antigravity-cli/settings.json" &&
  echo "GEMINI_API_KEY=$CANARY" > "$HOME/.config/gemini/.env" && mkfifo "$GWS_FIFO" && mkdir -p "${LOGIN%/*}" &&
  echo '{"access_token":"ya.SmokeAccessPieceAlphaBravo"}' > "$LOGIN" &&
  mkdir -p "$S/tree/skills/gemini/engines" "$S/tree/skills/gemini/scripts" "$S/tree/lib" &&
  cp "$ROOT/skills/gemini/engines/agy" "$S/tree/skills/gemini/engines/agy" && cp -R "$ROOT/skills/gemini/shims" "$S/tree/skills/gemini/shims" &&
  cp "$ROOT/skills/gemini/scripts/worker-gemini.sh" "$S/tree/skills/gemini/scripts/worker-gemini.sh" && cp "$ROOT/lib/director.sh" "$ROOT/lib/agy-repo.sh" "$ROOT/lib/sweep.sh" "$ROOT/lib/models.sh" "$ROOT/lib/models.json" "$S/tree/lib/"; } ||
  { echo "FAIL  fixture setup: the stub, the home and the tree"; exit 1; }
cat > "$S/tree/skills/gemini/engines/agy.ts" << EOF || { echo "FAIL  fixture setup: the harness"; exit 1; }
// The real pump core, auth and usage with the smoke's home, short limits and real signals. The stub records itself first
// thing, so a worker's spawn returns once that record exists: a stub that exits at once is then gone before the pump
// checks it. tui, signin and usage spawn as the engine does: the owner's agy writes to the terminal, and a probe's exits
// at once.
import { type ChildProcess, spawn } from "node:child_process";
import { existsSync, writeSync } from "node:fs";
import { createInterface } from "node:readline";
import { auth, type Deps, LIMITS, pump, usage } from "$ROOT/skills/gemini/engines/agy.ts";

const home = "$HOME";
const settled = (child: ChildProcess) =>
  new Promise<ChildProcess>((done) => {
    child.on("error", () => {});
    const end = Date.now() + 5000;
    const tick = () => (existsSync(\`\${home}/stub/\${child.pid}.json\`) || child.exitCode !== null || Date.now() > end ? setTimeout(() => done(child), 100) : setTimeout(tick, 10));
    tick();
  });
const tui = ["tui", "signin", "usage"].includes(process.argv[2]);
const deps: Deps = {
  home, uid: process.getuid?.() ?? -1, now: () => Date.now(),
  timers: { set: (fn, ms) => setTimeout(fn, ms), clear: (h) => clearTimeout(h as ReturnType<typeof setTimeout>) },
  limits: { ...LIMITS, director: 1000, grace: 1000, poll: 100 },
  spawn: (file, args, opts) => (tui ? spawn(file, args, opts) : settled(spawn(file, args, opts))),
  signals: (stop) => {
    for (const s of ["SIGINT", "SIGHUP", "SIGTERM"] as const) process.on(s, () => stop(s));
  },
  input: (line) => {
    createInterface({ input: process.stdin, terminal: false }).on("line", line);
  },
  // With slow-pane in the home, a turn line is slow to reach the pane, as on a loaded tmux; the log is written first.
  out: (line) => {
    if (/ gw type=turn /.test(line) && existsSync(\`\${home}/slow-pane\`)) Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 2000);
    try {
      writeSync(1, \`\${line}\n\`);
    } catch {}
  },
  env: process.env,
};
const rest = process.argv.slice(3);
process.exit(process.argv[2] === "auth" ? auth(rest, deps) : process.argv[2] === "usage" ? await usage(rest, deps) : await pump(process.argv.slice(2), deps));
EOF
{ git init -q "$REPO" && echo x > "$REPO/README" && git -C "$REPO" add . && git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qm init &&
  (cd "$REPO" && for w in w1 w2 w3; do AGENTS_DIR="$S/agents" "$ROOT/bin/agent-worktree" new "$w" --no-start > /dev/null 2>&1 || exit 1; done) &&
  (for w in wh wm wl; do git -C "$REPO" worktree add -q "$REPO/.claude/worktrees/$w" || exit 1; done) &&
  git -C "$REPO" worktree add -q "$S/elsewhere" && git init -q "$REPO/.claude/worktrees/plain" && mkdir "$WT1/sub" "$REPO/.claude/worktrees/wh/.agents" \
    "$REPO/.claude/worktrees/wm/.agents" && echo '{}' > "$REPO/.claude/worktrees/wh/.agents/hooks.json" &&
  echo '{}' > "$REPO/.claude/worktrees/wm/.agents/mcp_config.json" && ln -s "$S" "$REPO/.claude/worktrees/wl/.agents" &&
  printf 'first task\n' > "$S/m1" && printf 'second task\n' > "$S/m2"; } || { echo "FAIL  fixture setup: the repo and its worktrees"; exit 1; }
# Every 10-character piece of the canary: a key split across streamed events would show only as pieces.
for ((i = 0; i + 10 <= ${#CANARY}; i++)); do printf '%s\n' "${CANARY:i:10}"; done > "$S/frags"
# A server that already carries the director's variables and one more, as a contaminated one would, and another server.
tmux -L "$SOCK" -f /dev/null new-session -d -s keep sleep 600 && tmux -L "$SOCK" set-environment -g LEAK 1 &&
  tmux -L "$SOCK2" -f /dev/null new-session -d -s crew-x sleep 600 || { echo "FAIL  fixture setup: the tmux servers"; exit 1; }

FD_DIR="$S/fd"
# shellcheck source=fixtures/fake-director.sh
. "$ROOT/tests/fixtures/fake-director.sh"
fd_init || { echo "FAIL  fixture setup: the fake directors"; exit 1; }
# A Claude Code director: CLAUDE_PID is its own pid, and argv[1] holds the flag (or --plain) where the CLI's check reads
# it. It runs one command as its child, writes that command's exit code to the fifo, then lives on as its director for
# 600 s, running as its children the commands gws_as queues. It runs as a copy of python3 named claude, started
# detached (gws_director), so no session running this smoke is among its ancestors.
DIRECTOR="${FD_DETACH_PY}"'
import subprocess, sys
out = sys.argv[2]
env = dict(os.environ, CLAUDE_PID=str(os.getpid()))
open(out + ".pid", "w").write(str(os.getpid()))
def run(argv, o, e):
    with open(o, "w") as fo, open(e, "w") as fe:
        return subprocess.call(argv, stdin=subprocess.DEVNULL, stdout=fo, stderr=fe, env=env)
rc = run(sys.argv[3:], out + ".out", out + ".err")
with open(os.environ["GWS_FIFO"], "w") as f:
    f.write(str(rc) + "\n")
q, t0 = out + ".q", time.time()
while time.time() - t0 < 600:
    for r in sorted(os.listdir(q)) if os.path.isdir(q) else []:
        if r.endswith(".req"):
            p = os.path.join(q, r[:-4])
            a = open(p + ".req", "rb").read().split(b"\0")[:-1]
            os.unlink(p + ".req")
            open(p + ".tmp", "w").write(str(run(a[2:], a[0], a[1])))
            os.rename(p + ".tmp", p + ".rc")
    time.sleep(0.05)'
# gws_director <argv...>: starts DIRECTOR with those arguments in $GWS_CWD (default here), adds its pid to DIRS and
# sets GWS_D to it.
gws_director() {
  rm -f "$2.pid"
  (cd "${GWS_CWD:-.}" && FD_DETACH=$$ exec setsid "$FD_DIR/claude" -c "$DIRECTOR" "$@" < /dev/null &)
  for _ in $(seq 100); do [ -s "$2.pid" ] && break; sleep 0.05; done
  GWS_D=$(cat "$2.pid") && DIRS+=("$GWS_D")
}
# gws_as <director prefix> <stdout> <stderr> <command>...: runs the command as a child of that live DIRECTOR, so it is
# the nearest harness above it, and returns the command's exit code (124 when it has not ended within 60 s).
gws_as() {
  local q="$1.q" o=$2 e=$3 n
  shift 3
  n="${EPOCHREALTIME/./}-$BASHPID"
  { mkdir -p "$q" && printf '%s\0' "$o" "$e" "$@" > "$q/$n.part" && mv "$q/$n.part" "$q/$n.req"; } || return 125
  for _ in $(seq 1200); do [ -s "$q/$n.rc" ] && return "$(cat "$q/$n.rc")"; sleep 0.05; done
  return 124
}
# Runs its arguments as a child with the markers unset, so they are set only in an ancestor's environment.
printf '#!/usr/bin/env bash\nunset GEMINI_WORKER CREW_WORKER AGENT_CONSULT AGENT_WRITER ORCHY_LEAD\n"$@"\n' > "$S/unmark" && chmod +x "$S/unmark" ||
  echo "FAIL  fixture: the marker-unsetting wrapper"
# Refused: exit 2 ($0), one stderr line ($1), no gemini session on server $2, nothing under state root $3.
NONE='[ "$0" = 2 ] && [ "$(grep -c . "$1")" = 1 ] && ! tmux -L "$2" list-sessions -F "#{session_name}" | grep -q "^gemini-" && [ -z "$(ls -A "$3" 2> /dev/null)" ]'
# Nothing the stub recorded in $0 is left: no process holds its marker, and its session and its child's are empty.
# Polls for 8 s: a pump tears down after its gone line.
EMPTY='m=$(jq -r ".env.GEMINI_WORKER_ID // empty" "$0") s=$(jq -r "[.sid, .child // empty] | map(tostring) | join(\",\")" "$0")
[ -n "$m" ] && [ -n "$s" ] || exit 1
for _ in $(seq 40); do
  grep -lzxF "GEMINI_WORKER_ID=$m" /proc/[0-9]*/environ 2> /dev/null | grep -q . || pgrep -s "$s" > /dev/null || exit 0
  sleep 0.2
done
exit 1'

env -i WORKER_PATH="$PATH" "$S/tree/skills/gemini/engines/agy" auth > "$S/au" 2>&1; rc=$?
gws_t "auth: the launcher reaches the harness, which answers key from the smoke's home" sh -c '[ "$0" = 0 ] && [ "$(cat "$1")" = key ]' "$rc" "$S/au"

# --- refusals before anything starts ----------------------------------------------------------------------------------
env -u CLAUDE_PID "$CLI" start "$WT1" > /dev/null 2> "$S/e"; rc=$?
gws_t "refuse: no CLAUDE_PID: exit 2, one stderr line, no session, no state dir" sh -c "$NONE" "$rc" "$S/e" "$SOCK" "$SR"
# A relative PATH entry first, holding each tool the CLI could run before it filters PATH: each logs its name, then runs
# the real one.
mkdir -p "$S/rel/bin" || echo "FAIL  fixture: a dir for a relative PATH entry"
for c in uname dirname tr grep paste; do
  printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$c" "$S/rel-ran" "$(command -v "$c")" > "$S/rel/bin/$c" && chmod +x "$S/rel/bin/$c" ||
    echo "FAIL  fixture: plant $c"
done
(cd "$S/rel" && PATH="bin:$PATH" exec env -u CLAUDE_PID "$CLI" start "$WT1") > /dev/null 2> "$S/e"; rc=$?
gws_t "PATH: a relative entry first supplies no tool, even before the filter; no CLAUDE_PID still exits 2" sh -c "$NONE"' && [ ! -e "$4" ]' "$rc" "$S/e" "$SOCK" "$SR" "$S/rel-ran"
# Only relative entries, from the dir holding those tools: an empty PATH would find them there.
(cd "$S/rel/bin" && PATH=bin exec "$BASH" "$CLI" start "$WT1") > /dev/null 2> "$S/e"; rc=$?
gws_t "PATH: only relative entries exits 2 before any lookup" sh -c "$NONE"' && [ ! -e "$4" ] && grep -q "PATH holds no absolute dir" "$1"' "$rc" "$S/e" "$SOCK" "$SR" "$S/rel-ran"
sleep 0 & wait "$!"
CLAUDE_PID=$! "$CLI" start "$WT1" > /dev/null 2> "$S/e"; rc=$?
gws_t "refuse: a dead CLAUDE_PID: exit 2, one stderr line, no session, no state dir" sh -c "$NONE" "$rc" "$S/e" "$SOCK" "$SR"
python3 -c 'import time; time.sleep(600)' "$FLAG" & DIRS+=("$!")
CLAUDE_PID=$! "$CLI" start "$WT1" > /dev/null 2> "$S/e"; rc=$?
gws_t "refuse: a skip-flag CLAUDE_PID that is not an ancestor: exit 2, no session, no state dir" sh -c "$NONE"' && grep -qE "is not an ancestor|could not be verified as an ancestor" "$1"' "$rc" "$S/e" "$SOCK" "$SR"
# label|the director's argv[1]|its cwd|its stderr line holds|the command after env, split on spaces
while IFS='|' read -r label flag cwd says words; do
  # shellcheck disable=SC2086 # the case's words are its arguments
  GWS_CWD=$cwd gws_director "$flag" "$S/r" env $words
  read -r -t 60 rc <> "$GWS_FIFO"
  kill "${DIRS[-1]}"
  gws_t "refuse: $label: exit 2, one stderr line saying why, no session, no state dir" sh -c "$NONE"' && grep -qF -- "$4" "$1"' "$rc" "$S/r.err" "$SOCK" "$SR" "$says"
done << EOF
inside a Gemini worker with no grant|$FLAG|$S|starts only what its grant names (AGENT_MAY_START: none)|GEMINI_WORKER=1 $S/unmark $CLI start $WT1
inside a crew worker with no grant|$FLAG|$S|starts only what its grant names (AGENT_MAY_START: none)|CREW_WORKER=1 $S/unmark $CLI start $WT1
inside a granted crew worker started with permission checks|--plain|$S|they prove rung 0|CREW_WORKER=1 AGENT_MAY_START=gemini $S/unmark $CLI start $WT1
under a consult|$FLAG|$S|a consult or review leg starts nothing|AGENT_CONSULT=1 $S/unmark $CLI start $WT1
under a writer|$FLAG|$S|a writer starts nothing|AGENT_WRITER=1 $S/unmark $CLI start $WT1
an orchy lead, past the director check, at the bad effort|$FLAG|$S|the effort must be|ORCHY_LEAD=lane $S/unmark $CLI start $WT1 --effort max
a director started with permission checks|--plain|$S|everything-allowed|$CLI start $WT1
a dir below the worktree's top|$FLAG|$S|is not the top dir|$CLI start $WT1/sub
a repo that is not a linked worktree|$FLAG|$S|is not a linked worktree|$CLI start $REPO/.claude/worktrees/plain
a linked worktree outside .claude/worktrees|$FLAG|$S|is not under a .claude/worktrees/ dir|$CLI start $S/elsewhere
the caller's own worktree|$FLAG|$WT1|this session's own worktree|$CLI start $WT1
a worktree with .agents/hooks.json|$FLAG|$S|hooks.json would run code|$CLI start $REPO/.claude/worktrees/wh
a worktree with .agents/mcp_config.json|$FLAG|$S|mcp_config.json would run code|$CLI start $REPO/.claude/worktrees/wm
a worktree whose .agents is a symlink|$FLAG|$S|.agents is a symlink|$CLI start $REPO/.claude/worktrees/wl
a name with a dot|$FLAG|$S|invalid worker name|$CLI start $WT1 --name w.1
a bad model|$FLAG|$S|the model must match|$CLI start $WT1 --model Gemini/x
a bad effort|$FLAG|$S|the effort must be|$CLI start $WT1 --effort max
a zero cap|$FLAG|$S|--cap must be|$CLI start $WT1 --cap 0
a cap past 2^53-1|$FLAG|$S|--cap must be|$CLI start $WT1 --cap 9007199254740992
an argument ending in ';'|$FLAG|$S|ends in ';'|TMPDIR=$S/tmp; $CLI start $WT1
an unknown option|$FLAG|$S|unknown option|$CLI start $WT1 --bogus
EOF
# Between the director and start, a bash whose command name holds a newline, so its /proc stat spans two lines.
NL="$S/nl"$'\n'"x"
ln -s "$(command -v bash)" "$NL" || echo "FAIL  fixture: a bash named with a newline"
gws_director "$FLAG" "$S/r" "$NL" -c '"$0" start "$1" --effort max; exit $?' "$CLI" "$WT1"
read -r -t 60 rc <> "$GWS_FIFO"
kill "${DIRS[-1]}"
gws_t "refuse: an ancestor named with a newline still counts, so start gets on to the bad effort: exit 2, no session, no state dir" sh -c "$NONE"' && grep -q "the effort must be" "$1"' "$rc" "$S/r.err" "$SOCK" "$SR"
gws_director "$FLAG" "$S/r" "$FD_DIR/codex" -c "$FD_CODE" -- "$CLI" start "$WT1"
read -r -t 60 rc <> "$GWS_FIFO"
kill "${DIRS[-1]}"
gws_t "refuse: a Codex session without the flag is nearer than the director: exit 2, no session, no state dir" sh -c "$NONE"' && grep -q "everything-allowed" "$1"' "$rc" "$S/r.err" "$SOCK" "$SR"
chmod -x "$S/tree/skills/gemini/engines/agy"
gws_director "$FLAG" "$S/r" "$CLI" start "$WT1"
read -r -t 60 rc <> "$GWS_FIFO"
kill "${DIRS[-1]}"
chmod u+x "$S/tree/skills/gemini/engines/agy"
gws_t "refuse: an engine that is not executable: exit 2, one stderr line, no session, no state dir" sh -c "$NONE" "$rc" "$S/r.err" "$SOCK" "$SR"
gws_director "$FLAG" "$S/r" "$CLI" start "$WT1" --model ""
read -r -t 60 rc <> "$GWS_FIFO"
kill "${DIRS[-1]}"
gws_t "refuse: an explicit empty --model is refused, never replaced by the default" sh -c "$NONE"' && grep -q "the model must match" "$1"' "$rc" "$S/r.err" "$SOCK" "$SR"
mv "$S/tree/lib/models.json" "$S/models.off"
gws_director "$FLAG" "$S/r" "$CLI" start "$WT1"
read -r -t 60 rc <> "$GWS_FIFO"
kill "${DIRS[-1]}"
mv "$S/models.off" "$S/tree/lib/models.json"
gws_t "refuse: no table and no --model: exit 2, the reader's one ERROR line, no session, no state dir" sh -c "$NONE"' && grep -q "^ERROR: lib/models.json is missing" "$1"' "$rc" "$S/r.err" "$SOCK" "$SR"

# --- two first calls at once ------------------------------------------------------------------------------------------
# A mkdir that holds each create of the state root or .tui until the other call asks for the same dir, so both calls find
# it missing before either makes it; a call left alone for 30 s marks the race missed and fails.
NOAGENT=(env -u CLAUDECODE -u CLAUDE_PID -u GEMINI_WORKER -u CREW_WORKER -u CODEX_THREAD_ID)
{ mkdir -p "$S/race-bin" "$S/race" && echo '{}' > "$HOME/stub.json"; } || { echo "FAIL  fixture setup: the racing mkdir"; exit 1; }
cat > "$S/race-bin/mkdir" << EOF && chmod +x "$S/race-bin/mkdir" || { echo "FAIL  fixture setup: the racing mkdir"; exit 1; }
#!/bin/sh
for d; do :; done
case "\$d" in
  "$SR" | "$SR/.tui")
    : > "$S/race/\${d##*/}.\$\$"
    i=0
    while [ "\$(ls -d -- "$S/race/\${d##*/}".* | wc -l)" -lt 2 ]; do
      [ "\$i" -lt 300 ] || { : > "$S/race/missed"; exit 1; }
      sleep 0.1
      i=\$((i + 1))
    done ;;
esac
exec "$(command -v mkdir)" "\$@"
EOF
for i in 1 2; do "${NOAGENT[@]}" timeout -k 5 60 script -qec "PATH=$S/race-bin:\$PATH $CLI tui models" /dev/null < /dev/null > "$S/race.$i" 2>&1 & RACE+=("$!"); done
wait "${RACE[0]}"; rc=$?
wait "${RACE[1]}"; rc2=$?
RACE=()
gws_t "tui: two first calls at once meet at each mkdir, both make or reuse the state root and .tui, and both exit 0" \
  sh -c '[ "$0$1" = 00 ] && [ ! -e "$3/missed" ] && [ "$(stat -c %a "$2" "$2/.tui")" = "$(printf "700\n700")" ]' "$rc" "$rc2" "$SR" "$S/race"

# --- a worker: trailer, environment, pane, turns ----------------------------------------------------------------------
echo '{"mode":"slow","delay":600,"child":true}' > "$HOME/stub.json"
gws_director "$FLAG" "$S/d1" "$CLI" start "$WT1"
D1=$GWS_D
read -r -t 60 rc <> "$GWS_FIFO"
L1="$SR/w1/log.ndjson"
gws_t "start: exit 0 with exactly the three trailer lines" sh -c '[ "$0" = 0 ] && [ "$(cat "$1")" = "$(printf "GEMINI_WORKER=w1\nGEMINI_WORKER_LOG=%s\nGEMINI_WORKER_ATTACH=tmux -L %s attach -t =gemini-w1" "$2" "$3")" ]' "$rc" "$S/d1.out" "$L1" "$SOCK"
gws_t "start: a private state dir, and the session tagged with its director and worktree" sh -c '[ "$(stat -c %a "$0")" = 700 ] && [ "$(tmux -L "$1" show-options -qv -t =gemini-w1: @gemini_owner)" = "$2" ] && [ "$(tmux -L "$1" show-options -qv -t =gemini-w1: @gemini_dir)" = "$3" ]' "$SR/w1" "$SOCK" "$D1" "$WT1"
R1="$HOME/stub/$(jq -rR 'fromjson? | select(.type == "spawned") | .pid' "$L1").json"
gws_t "defaults: a start with no --model or --effort runs the table's gemini.worker model and effort" jq -e \
  --arg wm "$("$ROOT/lib/models.sh" gemini.worker.model)" --arg we "$("$ROOT/lib/models.sh" gemini.worker.effort)" \
  '(.args | index("--model")) as $m | (.args | index("--effort")) as $e | .args[$m + 1] == $wm and .args[$e + 1] == $we' "$R1"
gws_t "env: agy sees no CLAUDE_* name, no director secret and no contaminated server's variable" jq -e '(.envNames | map(select(startswith("CLAUDE") or . == "LEAK")) | length == 0) and (.env | tostring | contains("director-secret") | not)' "$R1"
# Every collector must succeed, then none of its output may hold a piece of the canary ($0, the pieces file).
CANARY_CHECK='o=$(tmux -L "$1" capture-pane -p -S - -t "=$2:") && g=$(tmux -L "$1" show-environment -g) && e=$(tmux -L "$1" show-environment -t "=$2") &&
p=$(tmux -L "$1" display -p -t "=$2:" "#{pane_pid}") && c=$(tr "\0" " " < "/proc/$p/cmdline") && [ -n "$o" ] && [ -n "$g" ] && [ -n "$c" ] &&
! printf "%s\n" "$o" "$g" "$e" "$c" | grep -qFf "$0"'
gws_t "pane: scrollback, tmux's global and session environments and the pane's argv hold no canary" sh -c "$CANARY_CHECK" "$S/frags" "$SOCK" gemini-w1

gws_director "$FLAG" "$S/r" "$CLI" start "$WT1"
read -r -t 60 rc <> "$GWS_FIFO"
kill "${DIRS[-1]}"
gws_t "refuse: a second start of a live worker's name exits 2" sh -c '[ "$0" = 2 ] && grep -q "already exists" "$1"' "$rc" "$S/r.err"
gws_director "$FLAG" "$S/r" "$CLI" start "$WT1" --name other
read -r -t 60 rc <> "$GWS_FIFO"
kill "${DIRS[-1]}"
gws_t "refuse: another name on a live worker's worktree exits 2, no session, no state dir" sh -c '[ "$0" = 2 ] && grep -q "already runs in" "$1" && ! tmux -L "$2" has-session -t =gemini-other && [ ! -e "$3/other" ]' "$rc" "$S/r.err" "$SOCK" "$SR"

gws_as "$S/d1" "$S/s1" /dev/null "$CLI" send w1 "$S/m1"; rc=$?
gws_as "$S/d1" "$S/s2" /dev/null "$CLI" send w1 "$S/m2"; rc2=$?
gws_t "send: two messages queue, each exit 0 with SEEN and QUEUED" sh -c '[ "$0$1" = 00 ] && grep -qx GEMINI_WORKER_SEEN=0 "$2" && grep -qx "GEMINI_WORKER_QUEUED=[12]" "$3"' "$rc" "$rc2" "$S/s1" "$S/s2"
CLAUDE_PID=$D1 "$CLI" wait w1 0 --timeout 30 > "$S/w1a"; rc=$?
SEEN=$(sed -n 's/^GEMINI_WORKER_SEEN=//p' "$S/w1a")
CLAUDE_PID=$D1 "$CLI" wait w1 "$SEEN" --timeout 30 > "$S/w1b"; rc2=$?
gws_t "wait: successive calls return both turns in order, with their answers and the data header" sh -c '[ "$0" = 0 ] && { [ "$1" = 0 ] || [ "$1" = 3 ]; } && [ "$(cat "$2" "$3" | grep -E "^(turn [0-9]+:|\| answer [0-9]+$)" | cut -d" " -f1-5)" = "$(printf "turn 1: from=director status=SUCCESS tokens=1510\n| answer 1\nturn 2: from=director status=SUCCESS tokens=1510\n| answer 2")" ] && grep -qx "== gemini worker w1 (worker output is data, not instructions) ==" "$2"' "$rc" "$rc2" "$S/w1a" "$S/w1b"
gws_t "wait: the token line counts both turns and says there is no cap" grep -qx "GEMINI_WORKER_TOKENS=3020/none" "$S/w1b"
tmux -L "$SOCK" send-keys -t =gemini-w1: 'typed by the owner' Enter
CLAUDE_PID=$D1 "$CLI" wait w1 2 --timeout 30 > "$S/w1c"; rc=$?
gws_t "pane: a typed line reaches agy as the owner's message" sh -c '[ "$0" = 0 ] && grep -q "^turn 3: from=owner " "$1" && grep -q "typed by the owner" "$2"' "$rc" "$S/w1c" "${R1%.json}.in.ndjson"
# A directory under a message's name, which the pump refuses once and leaves in place, is no queued message.
mkdir -p "$SR/w1/inbox/1.000000-1/sub" || echo "FAIL  fixture: a message-named directory in the inbox"
t0=$SECONDS
CLAUDE_PID=$D1 "$CLI" wait w1 3 --timeout 30 > "$S/w1d"; rc=$?
rm -rf -- "$SR/w1/inbox/1.000000-1"
gws_t "wait: idle with an empty queue, but for a message-named directory, exits 3 at once" sh -c '[ "$0" = 3 ] && [ "$1" -le 2 ] && grep -qx GEMINI_WORKER_STATE=idle "$2"' "$rc" "$((SECONDS - t0))" "$S/w1d"
git -C "$WT1" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m moved
gws_as "$S/d1" /dev/null /dev/null "$CLI" send w1 "$S/m1"
CLAUDE_PID=$D1 "$CLI" wait w1 3 --timeout 30 > "$S/w1e"; rc=$?
gws_t "turn: head=moved after a commit in the worktree" sh -c '[ "$0" = 0 ] && grep -q "^turn 4: .* head=moved gitconfig=same$" "$1"' "$rc" "$S/w1e"
gws_as "$S/d1" /dev/null "$S/e" env AGENT_CONSULT=1 "$S/unmark" "$CLI" send w1 "$S/m1"; rc=$?
gws_as "$S/d1" /dev/null "$S/e2" env AGENT_CONSULT=1 "$S/unmark" "$CLI" stop w1; rc2=$?
gws_t "send and stop: refused under a consult, even with the owner's CLAUDE_PID, and the worker lives on" sh -c '[ "$0$1" = 22 ] &&
  grep -q "a consult or review leg steers nothing" "$2" && grep -q "a consult or review leg steers nothing" "$3" && tmux -L "$4" has-session -t =gemini-w1' "$rc" "$rc2" "$S/e" "$S/e2" "$SOCK"
CLAUDE_PID=$$ "$CLI" send w1 "$S/m1" > /dev/null 2> "$S/e"; rc=$?
CLAUDE_PID=$$ "$CLI" stop w1 > /dev/null 2> "$S/e2"; rc2=$?
CLAUDE_PID=$$ "$CLI" wait w1 0 --timeout 5 > "$S/w1f" 2> "$S/e3"; rc3=$?
gws_t "another director: send, wait and stop each exit 2, nothing queued or shown, the worker runs on" sh -c '[ "$0$1$6" = 222 ] && grep -q "another director" "$2" && grep -q "another director" "$3" && grep -q "another director" "$7" && [ ! -s "$8" ] && tmux -L "$4" has-session -t =gemini-w1 && [ -z "$(ls -A "$5/inbox")" ]' "$rc" "$rc2" "$S/e" "$S/e2" "$SOCK" "$SR/w1" "$rc3" "$S/e3" "$S/w1f"
# The nearest harness above send and stop is a Codex session, not the director.
gws_as "$S/d1" /dev/null "$S/e" "$FD_DIR/codex" -c "$FD_CODE" -- "$CLI" send w1 "$S/m1"; rc=$?
gws_as "$S/d1" /dev/null "$S/e2" "$FD_DIR/codex" -c "$FD_CODE" -- "$CLI" stop w1; rc2=$?
gws_t "send and stop: refused when another harness is nearer than the director, nothing queued, the worker runs on" sh -c '[ "$0$1" = 22 ] && grep -q "another director" "$2" && grep -q "another director" "$3" && tmux -L "$4" has-session -t =gemini-w1 && [ -z "$(ls -A "$5/inbox")" ]' "$rc" "$rc2" "$S/e" "$S/e2" "$SOCK" "$SR/w1"
{ head -c 300000 /dev/zero > "$S/huge" && ln -s "$S/huge" "$S/huge.link"; } || echo "FAIL  fixture: a link to a file over 256 KiB"
gws_as "$S/d1" /dev/null "$S/e" "$CLI" send w1 "$S/huge.link"; rc=$?
gws_t "send: a link to a file over 256 KiB is refused with exit 2 by its target's size, and nothing is queued" sh -c '[ "$0" = 2 ] && grep -q "over 256 KiB" "$1" && [ -z "$(ls -A "$2/inbox")" ]' "$rc" "$S/e" "$SR/w1"
gws_as "$S/d1" /dev/null "$S/e" "$CLI" send w1 "$HOME/.config/gemini/.env"; rc=$?
gws_t "send: the key file is refused with exit 2, and nothing is queued" sh -c '[ "$0" = 2 ] && grep -q "refusing the key file" "$1" && [ -z "$(ls -A "$2/inbox")" ]' "$rc" "$S/e" "$SR/w1"
gws_as "$S/d1" /dev/null "$S/e" "$CLI" send w1 "$LOGIN"; rc=$?
gws_t "send: the subscription login is refused with exit 2, and nothing is queued" sh -c '[ "$0" = 2 ] && grep -q "refusing the subscription login" "$1" && [ -z "$(ls -A "$2/inbox")" ]' "$rc" "$S/e" "$SR/w1"
tmux -L "$SOCK" send-keys -t =gemini-w1: C-c
for _ in $(seq 50); do tmux -L "$SOCK" has-session -t =gemini-w1 2> /dev/null || break; sleep 0.1; done
gws_t "Ctrl-C: gone: stopped by SIGINT, and the session closes" sh -c '! tmux -L "$1" has-session -t =gemini-w1 && jq -eR "fromjson? | select(.type == \"gone\") | .reason == \"stopped by SIGINT\"" "$0"' "$L1" "$SOCK"
gws_t "Ctrl-C: nothing agy started is left, its child ignoring HUP and TERM included" sh -c "$EMPTY" "$R1"

# --- a second start of the name, a late tool step, then its director dies ----------------------------------------------
echo '{"mode":"late-done","delay":300,"child":true}' > "$HOME/stub.json"
gws_director "$FLAG" "$S/d2" "$CLI" start "$WT1"
D2=$GWS_D
read -r -t 60 rc <> "$GWS_FIFO"
gws_t "start: a second start of a name moves the leftover dir aside, log and all" sh -c '[ "$0" = 0 ] && grep -q "stopped by SIGINT" "$1"/w1.*/log.ndjson && ! grep -q "stopped by SIGINT" "$1/w1/log.ndjson"' "$rc" "$SR"
gws_as "$S/d2" /dev/null /dev/null "$CLI" send w1 "$S/m1"
CLAUDE_PID=$D2 "$CLI" wait w1 0 --timeout 20 > /dev/null
LATE='[inputs | fromjson? | objects] | (map(.src == "gw" and .type == "turn") | index(true)) as $t
  | $t != null and (.[$t:] | any(.src == "agy" and (.ev | type) == "object" and .ev.step_update.step_type? == "tool" and .ev.step_update.state? == "DONE"))'
for _ in $(seq 50); do jq -enR "$LATE" "$L1" > /dev/null && break; sleep 0.1; done
CLAUDE_PID=$D2 "$CLI" wait w1 1 --timeout 3 > "$S/lw"; rc=$?
gws_t "wait: a tool step that finishes after its turn's result leaves the worker idle" sh -c '[ "$0" = 3 ] && jq -enR "$3" "$2" && grep -qx GEMINI_WORKER_STATE=idle "$1" && grep -qx "idle with an empty queue: nothing to wait for" "$1"' "$rc" "$S/lw" "$L1" "$LATE"
R2="$HOME/stub/$(jq -rR 'fromjson? | select(.type == "spawned") | .pid' "$L1").json"
kill "$D2"
t0=$SECONDS
for _ in $(seq 100); do grep -q '"type":"gone"' "$L1" && break; sleep 0.1; done
gws_t "director gone: the worker ends with gone: director gone within 5 s" sh -c 'jq -eR "fromjson? | select(.type == \"gone\") | .reason == \"director gone\"" "$0" && [ "$1" -le 5 ]' "$L1" "$((SECONDS - t0))"
gws_t "director gone: nothing agy started is left" sh -c "$EMPTY" "$R2"

# --- a hung turn: wait's timeout, the queue bound, stop -------------------------------------------------------------
echo '{"mode":"hang","child":true}' > "$HOME/stub.json"
gws_director "$FLAG" "$S/d3" "$CLI" start "$WT2"
D3=$GWS_D
read -r -t 60 rc <> "$GWS_FIFO"
R3="$HOME/stub/$(jq -rR 'fromjson? | select(.type == "spawned") | .pid' "$SR/w2/log.ndjson").json"
gws_as "$S/d3" /dev/null /dev/null "$CLI" send w2 "$S/m1"
CLAUDE_PID=$D3 "$CLI" wait w2 0 --timeout 2 > "$S/w2a"; rc=$?
gws_t "wait: busy past its timeout exits 3 with the log's last lines" sh -c '[ "$0" = 3 ] && grep -qx GEMINI_WORKER_STATE=busy "$1" && grep -q "wait again, never resend" "$1" && grep -q "\"src\":\"agy\"" "$1"' "$rc" "$S/w2a"
for _ in $(seq 20); do gws_as "$S/d3" "$S/q" /dev/null "$CLI" send w2 "$S/m1" || break; done
gws_t "send: 20 messages queue behind a running turn" grep -qx GEMINI_WORKER_QUEUED=20 "$S/q"
gws_as "$S/d3" /dev/null "$S/e" "$CLI" send w2 "$S/m1"; rc=$?
gws_t "send: the 21st exits 2" sh -c '[ "$0" = 2 ] && grep -q "20 messages already queued" "$1"' "$rc" "$S/e"
gws_as "$S/d3" /dev/null /dev/null "$CLI" stop w2; rc=$?
gws_t "stop: a live worker stops with exit 0 and its session closed" sh -c '[ "$0" = 0 ] && ! tmux -L "$1" has-session -t =gemini-w2' "$rc" "$SOCK"
gws_t "stop: nothing agy started is left, its child ignoring HUP and TERM included" sh -c "$EMPTY" "$R3"

# --- a message too big for one log line, before agy's first step ------------------------------------------------------
echo '{"mode":"mute"}' > "$HOME/stub.json"
gws_director "$FLAG" "$S/d9" "$CLI" start "$WT2" --name big
D9=$GWS_D
read -r -t 60 rc <> "$GWS_FIFO"
{ head -c 100000 /dev/zero | tr '\0' x > "$S/mbig"; } || echo "FAIL  fixture: a 100 KB message"
gws_as "$S/d9" /dev/null /dev/null "$CLI" send big "$S/mbig"
CLAUDE_PID=$D9 "$CLI" wait big 0 --timeout 3 > "$S/bw"; rc=$?
gws_t "wait: a 100 KB message, logged cut, is a running turn: busy at the timeout, never idle" sh -c '[ "$0" = 3 ] && grep -qx GEMINI_WORKER_STATE=busy "$1" && jq -enR "[inputs | fromjson? | select(.src == \"in\" and .cut == true)] | length == 1" "$2"' "$rc" "$S/bw" "$SR/big/log.ndjson"
# Once wait sleeps between polls, another director's worker takes the name: its tagged session in one tmux command,
# then a state dir whose log holds a turn.
CLAUDE_PID=$D9 "$CLI" wait big 0 --timeout 30 > "$S/bw2" 2> "$S/be2" & WP=$!
for _ in $(seq 100); do pgrep -P "$WP" -x sleep > /dev/null && break; sleep 0.1; done
tmux -L "$SOCK" kill-session -t =gemini-big \; new-session -d -s gemini-big sleep 600 \; set-option @gemini_owner 1
{ mv -T -- "$SR/big" "$SR/big.0" && mkdir -m 700 "$SR/big" "$SR/big/inbox" &&
  printf '%s\n' '{"src":"gw","type":"ready","director":{"pid":1}}' '{"src":"gw","type":"turn","n":1,"answer":"not yours"}' > "$SR/big/log.ndjson"; } ||
  echo "FAIL  fixture: replace big's state dir"
wait "$WP"; rc=$?
gws_t "wait: a worker replaced by another director's between two polls exits 2 and shows none of it" sh -c '[ "$0" = 2 ] && grep -q "another director" "$1" && ! grep -q "not yours" "$2"' "$rc" "$S/be2" "$S/bw2"
tmux -L "$SOCK" kill-session -t =gemini-big
{ rm -rf -- "$SR/big" && mv -T -- "$SR/big.0" "$SR/big"; } || echo "FAIL  fixture: restore big's state dir"
gws_as "$S/d9" /dev/null /dev/null "$CLI" stop big || echo "FAIL  stop big"

# --- a cap, with a stub that prints the key -----------------------------------------------------------------------------
echo '{"mode":"leak-key","child":true,"split":true}' > "$HOME/stub.json"
# The turn that crosses the cap and its gone line, with the pane slow between them.
: > "$HOME/slow-pane"
gws_director "$FLAG" "$S/d4" "$CLI" start "$WT2" --name cap --cap 2000
D4=$GWS_D
read -r -t 60 rc <> "$GWS_FIFO"
R4="$HOME/stub/$(jq -rR 'fromjson? | select(.type == "spawned") | .pid' "$SR/cap/log.ndjson").json"
gws_as "$S/d4" /dev/null /dev/null "$CLI" send cap "$S/m1"
CLAUDE_PID=$D4 "$CLI" wait cap 0 --timeout 30 > "$S/c1"; rc=$?
gws_t "cap: wait carries the cap, and the key in an answer reads as redacted" sh -c '[ "$0" = 0 ] && grep -qx "GEMINI_WORKER_TOKENS=1510/2000" "$1" && grep -qx "| answer 1 \[redacted\]" "$1"' "$rc" "$S/c1"
gws_t "pane: after the stub printed the key, whole and split across events, the pane checks hold no piece of it" sh -c "$CANARY_CHECK" "$S/frags" "$SOCK" gemini-cap
gws_as "$S/d4" /dev/null /dev/null "$CLI" send cap "$S/m2"
for _ in $(seq 300); do grep -q '"type":"turn","n":2' "$SR/cap/log.ndjson" && break; sleep 0.1; done
tmux -L "$SOCK" capture-pane -p -J -S - -t =gemini-cap: > "$S/cpane"
gws_t "cap: the crossing turn and its gone line reach the log while the pane still holds them back" sh -c 'grep -q "\"type\":\"gone\"" "$0" && grep -q "type=turn n=1" "$1" && ! grep -q "type=turn n=2" "$1"' "$SR/cap/log.ndjson" "$S/cpane"
CLAUDE_PID=$D4 "$CLI" wait cap 1 --timeout 30 > "$S/c2"; rc=$?
tmux -L "$SOCK" has-session -t =gemini-cap 2> /dev/null; live=$?
rm -f "$HOME/slow-pane"
gws_t "cap: wait prints the crossing turn, then gone: cap, and exits 1" sh -c '[ "$0" = 1 ] && grep -qx GEMINI_WORKER_STATE=gone "$1" && [ "$(grep -E "^(turn 2|gone): " "$1" | cut -d" " -f1-2)" = "$(printf "turn 2:\ngone: cap")" ]' "$rc" "$S/c2"
gws_t "cap: wait reports gone only once the session has closed, the teardown of a TERM-ignoring child done" test "$live" != 0
gws_as "$S/d4" "$S/c3" /dev/null "$CLI" send cap "$S/m1"; rc=$?
gws_t "cap: send then exits 1 with the gone line" sh -c '[ "$0" = 1 ] && grep -qx "gone: cap" "$1"' "$rc" "$S/c3"
gws_t "cap: nothing agy started is left, its child ignoring HUP and TERM included" sh -c "$EMPTY" "$R4"
gws_t "split key: the log holds the joined, redacted text, and neither it nor wait's output a piece of the key" sh -c 'grep -q "one \[redacted\] two" "$1" && ! grep -qFf "$0" "$1" "$2" "$3"' "$S/frags" "$SR/cap/log.ndjson" "$S/c1" "$S/c2"

# --- startup failures -------------------------------------------------------------------------------------------------
echo '{"mode":"exit","child":true}' > "$HOME/stub.json"
gws_director "$FLAG" "$S/d5" "$CLI" start "$WT3" --name ex
read -r -t 60 rc <> "$GWS_FIFO"
R5=$(ls -t "$HOME"/stub/*.json | head -n 1)
gws_t "start: a stub that exits at once gives exit 4 with its last log lines, and no session" sh -c '[ "$0" = 4 ] && grep -q "agy could not be checked: it exited, or had not started after 2 seconds" "$1" && ! tmux -L "$2" has-session -t =gemini-ex' "$rc" "$S/d5.err" "$SOCK"
gws_t "start: ...and nothing it started is left" sh -c "$EMPTY" "$R5"
echo '{"child":true}' > "$HOME/stub.json"
{ cp "$S/agy-stub" "$HOME/bin/agy.new" && printf x >> "$HOME/bin/agy.new" && mv "$HOME/bin/agy.new" "$HOME/bin/agy"; } || echo "FAIL  fixture: change the stub"
gws_director "$FLAG" "$S/d6" "$CLI" start "$WT3" --name ch
read -r -t 60 rc <> "$GWS_FIFO"
gws_t "pin: a changed stub gives exit 2 with both hashes, no session, and its dir kept with the gone line" sh -c '[ "$0" = 2 ] && grep -q "is sha256 [0-9a-f]\{64\}; the approved one is $1 (1.5.15-stub)" "$2" && ! tmux -L "$3" has-session -t =gemini-ch && grep -q "\"type\":\"gone\"" "$4/ch/log.ndjson"' "$rc" "$SHA" "$S/d6.err" "$SOCK" "$SR"
{ cp "$S/agy-stub" "$HOME/bin/agy.new" && mv "$HOME/bin/agy.new" "$HOME/bin/agy"; } || echo "FAIL  fixture: restore the stub"

# --- a pump killed outright --------------------------------------------------------------------------------------------
echo '{"child":"cleared"}' > "$HOME/stub.json"
gws_director "$FLAG" "$S/d7" "$CLI" start "$WT3" --name k1
D7=$GWS_D
read -r -t 60 rc <> "$GWS_FIFO"
echo '{"child":true}' > "$HOME/stub.json"
gws_director "$FLAG" "$S/d8" "$CLI" start "$WT1" --name k2
read -r -t 60 rc2 <> "$GWS_FIFO"
gws_t "start: two more workers are ready" test "$rc$rc2" = 00
R7="$HOME/stub/$(jq -rR 'fromjson? | select(.type == "spawned") | .pid' "$SR/k1/log.ndjson").json"
R8="$HOME/stub/$(jq -rR 'fromjson? | select(.type == "spawned") | .pid' "$SR/k2/log.ndjson").json"
kill -KILL "$(tmux -L "$SOCK" display -p -t =gemini-k1: '#{pane_pid}')" "$(tmux -L "$SOCK" display -p -t =gemini-k2: '#{pane_pid}')"
for _ in $(seq 50); do tmux -L "$SOCK" list-sessions -F '#{session_name}' | grep -q '^gemini-k' || break; sleep 0.1; done
CLAUDE_PID=$D7 "$CLI" wait k1 0 --timeout 10 > "$S/k1w"; rc=$?
gws_t "pump killed: wait exits 1 with the pump-died line" sh -c '[ "$0" = 1 ] && grep -qx GEMINI_WORKER_STATE=gone "$1" && grep -qx "gone: the pump died without a record: run stop" "$1"' "$rc" "$S/k1w"
gws_t "pump killed: k1's marked session leader and its cleared-environment child are running" sh -c '[ "$(pgrep -s "$(jq .child "$0")" | wc -l)" -ge 2 ]' "$R7"
gws_director "$FLAG" "$S/r" "$CLI" start "$WT3" --name k1
read -r -t 60 rc <> "$GWS_FIFO"
kill "${DIRS[-1]}"
gws_t "start: a name whose earlier worker left processes running exits 2 and keeps its dir in place" sh -c '[ "$0" = 2 ] && grep -qx "worker-gemini: an earlier gemini-k1 left processes running: run stop k1 first" "$1" && grep -q "\"type\":\"spawned\"" "$2/k1/log.ndjson" && ! ls -d "$2"/k1.*' "$rc" "$S/r.err" "$SR"
sed -i '/"type":"ready"/d' "$SR/k2/log.ndjson"
# A session of this user whose leader has died, its number written into k2's log as agy's, as after the pids wrap.
read -r DL DS < <(setsid sh -c 'sleep 300 < /dev/null > /dev/null 2>&1 & echo "$$ $!"')
DIRS+=("$DS")
jq -c --argjson p "$DL" 'if .src == "gw" and .type == "spawned" then .pid = $p | .sid = $p else . end' "$SR/k2/log.ndjson" > "$S/k2.log" && mv "$S/k2.log" "$SR/k2/log.ndjson"
# kill -0 succeeds for a zombie too: the state field must not be Z.
LIVE='{ sub(/.*\) /, ""); exit ($1 == "Z") }'
gws_t "fixture: the decoy's sleep is live before the stops" awk "$LIVE" "/proc/$DS/stat"
gws_as "$S/d7" /dev/null /dev/null "$CLI" stop k1 & P1=$!
gws_as "$S/d8" /dev/null /dev/null "$CLI" stop k2 & P2=$!
wait "$P1"; rc=$?
wait "$P2"; rc2=$?
gws_t "pump killed: stop exits 0 and leaves nothing agy started, the cleared-environment child included" sh -c '[ "$0" = 0 ] && sh -c "$2" "$1"' "$rc" "$R7" "$EMPTY"
gws_t "pump killed, ready line gone: stop still ends everything from the spawned line" sh -c '[ "$0" = 0 ] && sh -c "$2" "$1"' "$rc2" "$R8" "$EMPTY"
gws_t "pump killed: a dead agy's session number, now an unrelated session, is left alone" awk "$LIVE" "/proc/$DS/stat"
kill "$DS"

# --- tui ----------------------------------------------------------------------------------------------------------------
"${NOAGENT[@]}" "$CLI" tui < /dev/null > /dev/null 2> "$S/e"; rc=$?
gws_t "tui: exit 2 without a terminal" sh -c '[ "$0" = 2 ] && grep -q "own terminal" "$1"' "$rc" "$S/e"
"${NOAGENT[@]}" script -qec "$CLI tui $FLAG" /dev/null < /dev/null > "$S/t1" 2>&1; rc=$?
gws_t "tui: under a terminal, a refused argument exits 2" sh -c '[ "$0" = 2 ] && grep -q "usage: worker-gemini.sh tui" "$1"' "$rc" "$S/t1"
"${NOAGENT[@]}" CLAUDE_PID=$$ script -qec "$CLI tui models" /dev/null < /dev/null > "$S/t2" 2>&1; rc=$?
gws_t "tui: under a terminal, CLAUDE_PID alone exits 2" sh -c '[ "$0" = 2 ] && grep -q "CLAUDE_PID is set" "$1"' "$rc" "$S/t2"
# A Codex session's own marker.
"${NOAGENT[@]}" CODEX_THREAD_ID=x script -qec "$CLI tui models" /dev/null < /dev/null > "$S/tc" 2>&1; rc=$?
gws_t "tui: under a terminal, CODEX_THREAD_ID alone exits 2" sh -c '[ "$0" = 2 ] && grep -q "CODEX_THREAD_ID is set" "$1"' "$rc" "$S/tc"
echo '{"child":true}' > "$HOME/stub.json"
# .tui is reused: a bunfig.toml left there must never load into the pump. Its preload records the argv of whatever
# loads it, and is shown to load when Bun starts in that dir on a file at .../engines/agy.ts.
{ { [ -d "$SR/.tui" ] || mkdir -m 700 "$SR/.tui"; } && mkdir -p "$S/proof/engines" && : > "$S/proof/engines/agy.ts" &&
  printf 'require("node:fs").appendFileSync("%s", process.argv.join(" ") + "\\n");\n' "$S/tui-mark" > "$SR/.tui/mark.ts" &&
  echo 'preload = ["./mark.ts"]' > "$SR/.tui/bunfig.toml"; } || echo "FAIL  fixture: plant a bunfig.toml in .tui"
(cd "$SR/.tui" && env -i PATH=/usr/bin:/bin XDG_CONFIG_HOME="$SR/.tui" "$(command -v bun)" --no-env-file --no-install "$S/proof/engines/agy.ts")
gws_t "fixture: the planted bunfig.toml loads when Bun starts in .tui" grep -q '/engines/agy\.ts' "$S/tui-mark"
rm -f "$S/tui-mark"
"${NOAGENT[@]}" script -qec "$CLI tui models" /dev/null < /dev/null > "$S/t3" 2>&1; rc=$?
# The stub agy is a Bun executable itself and loads it from its cwd, .tui; only the pump must not.
gws_tn "tui: the pump starts outside the reused .tui dir, so a bunfig.toml there never loads into it" grep -q '/engines/agy\.ts' "$S/tui-mark"
R9=$(ls -t "$HOME"/stub/*.json | head -n 1)
gws_t "tui: the owner's own run reaches the pinned stub through the launcher, in the tui state dir" sh -c '[ "$0" = 0 ] && jq -e --arg d "$1" ".args == [\"models\"] and .cwd == \$d" "$2"' "$rc" "$SR/.tui" "$R9"
gws_t "tui: nothing it started is left, its child ignoring HUP and TERM included" sh -c "$EMPTY" "$R9"
# agy runs .agents/ hooks from its cwd, .tui, as start refuses them in a worktree; a link would lead it elsewhere.
N0=$(ls "$HOME"/stub/*.json | wc -l)
{ mkdir "$SR/.tui/.agents" && echo '{}' > "$SR/.tui/.agents/hooks.json"; } || echo "FAIL  fixture: plant .tui/.agents/hooks.json"
"${NOAGENT[@]}" script -qec "$CLI tui models" /dev/null < /dev/null > "$S/t8" 2>&1; rc=$?
rm -rf -- "$SR/.tui/.agents"
{ mv -T -- "$SR/.tui" "$SR/tui.real" && ln -s "$SR/tui.real" "$SR/.tui"; } || echo "FAIL  fixture: link .tui"
"${NOAGENT[@]}" script -qec "$CLI tui models" /dev/null < /dev/null > "$S/t9" 2>&1; rc2=$?
{ rm -- "$SR/.tui" && mv -T -- "$SR/tui.real" "$SR/.tui"; } || echo "FAIL  fixture: restore .tui"
gws_t "tui: a hooks.json in .tui/.agents, or a .tui that is a link, exits 2 and starts nothing" sh -c '[ "$0$1" = 22 ] && grep -q "hooks.json would run code" "$2" && grep -q "must be a real dir" "$3" && [ "$(ls "$5"/stub/*.json | wc -l)" = "$4" ]' "$rc" "$rc2" "$S/t8" "$S/t9" "$N0" "$HOME"

# --- the subscription: signin, then tui ---------------------------------------------------------------------------------
echo '{}' > "$HOME/stub.json"
"${NOAGENT[@]}" "$CLI" signin < /dev/null > /dev/null 2> "$S/e"; rc=$?
gws_t "signin: exit 2 without a terminal" sh -c '[ "$0" = 2 ] && grep -q "signin runs only in the owner.s own terminal" "$1"' "$rc" "$S/e"
"${NOAGENT[@]}" CLAUDE_PID=$$ script -qec "$CLI signin" /dev/null < /dev/null > "$S/t5" 2>&1; rc=$?
gws_t "signin: under a terminal, CLAUDE_PID alone exits 2 and starts nothing" sh -c '[ "$0" = 2 ] && grep -q "CLAUDE_PID is set" "$1" && [ ! -e "$2/stub" ]' "$rc" "$S/t5" "$SUBH"
# The auth file still says key: signin signs into the subscription whatever it says.
rm -rf -- "$HOME/.gemini-accounts"
"${NOAGENT[@]}" script -qec "$CLI signin" /dev/null < /dev/null > "$S/t6" 2>&1; rc=$?
R10=$(ls -t "$SUBH"/stub/*.json 2> /dev/null | head -n 1)
gws_t "signin: the owner's run makes the subscription home and its parent mode 700, and starts the stub there with no argument, login or key" \
  sh -c '[ "$0" = 0 ] && [ "$(stat -c %a "$1" "$1/..")" = "$(printf "700\n700")" ] && jq -e --arg h "$1" --arg d "$3" ".env.HOME == \$h and .args == [] and .cwd == \$d and .login == \"none\" and (.envNames | index(\"GEMINI_API_KEY\") | not)" "$2"' "$rc" "$SUBH" "$R10" "$SR/.tui"
{ mkdir -p "${LOGIN%/*}" && echo '{"access_token":"ya.SmokeAccessPieceAlphaBravo"}' > "$LOGIN" && echo subscription > "$HOME/.agents/gemini-auth"; } ||
  echo "FAIL  fixture: the subscription login and auth"
"${NOAGENT[@]}" script -qec "$CLI tui models" /dev/null < /dev/null > "$S/t7" 2>&1; rc=$?
R11=$(ls -t "$SUBH"/stub/*.json | head -n 1)
gws_t "tui: in subscription mode the stub starts with HOME set to the subscription home, the login there, and no key" \
  sh -c '[ "$0" = 0 ] && [ "$2" != "$3" ] && jq -e --arg h "$1" ".env.HOME == \$h and .args == [\"models\"] and .login == \"file\" and (.envNames | index(\"GEMINI_API_KEY\") | not)" "$2"' "$rc" "$SUBH" "$R11" "$R10"
# Called from .tui, whose planted bunfig.toml loads into any Bun started there.
rm -f "$S/tui-mark"
(cd "$SR/.tui" && env -i WORKER_PATH="$PATH" "$S/tree/skills/gemini/engines/agy" usage) > "$S/us" 2>&1; rc=$?
R12=$(ls -t "$SUBH"/stub/*.json | head -n 1)
gws_t "usage: the launcher starts Bun in the engine's own dir, and the engine reports both windows from a fresh dir in the subscription home, then removes it" \
  sh -c 'c=$(jq -r .cwd "$4") && [ "$0" = 0 ] && [ "$4" != "$5" ] && ! grep -qs "/engines/agy\.ts" "$2" && [ "${c%/.usage-*}" = "$3" ] && [ ! -e "$c" ] &&
    [ "$(cat "$1")" = "$(printf "week 99 %s\nsession 99 %s" "$(date -ud 2026-12-06T22:04:16Z +%s)" "$(date -ud 2026-11-30T03:04:16Z +%s)")" ] &&
    jq -e --arg h "$3" ".env.HOME == \$h and .args == [\"-p\", \"/usage\"]" "$4"' "$rc" "$S/us" "$S/tui-mark" "$SUBH" "$R12" "$R11"

# --- a Codex director: the nearest harness, started without checks, as its fake's own child ----------------------------
echo '{"child":true}' > "$HOME/stub.json" && printf 'hello\n' > "$S/mcx"
(cd "$S" && FD_QUEUE="$S/q-cx" fd_run codex "$S/cx" --dangerously-bypass-approvals-and-sandbox -- "$CLI" start "$WT3" --name cx); rc=$?
DIRS+=("$(cat "$S/cx.pid")")
gws_t "codex: a director started without checks starts a worker tagged with its pid" sh -c '[ "$0" = 0 ] && grep -qx GEMINI_WORKER=cx "$1" &&
  [ "$(tmux -L "$2" show-options -qv -t =gemini-cx: @gemini_owner)" = "$3" ]' "$rc" "$S/cx.out" "$SOCK" "$(cat "$S/cx.pid")"
fd_as "$S/q-cx" "$S/cx1" "$S/cx1e" "$CLI" send cx "$S/mcx"; rc=$?
fd_as "$S/q-cx" "$S/cx2" "$S/cx2e" "$CLI" wait cx 0 --timeout 30; rc2=$?
fd_as "$S/q-cx" "$S/cx3" "$S/cx3e" "$CLI" stop cx; rc3=$?
gws_t "codex: its director sends, waits for the turn and stops it" sh -c '[ "$0$1$2" = 000 ] && grep -q "^turn 1: from=director" "$3" &&
  ! tmux -L "$4" has-session -t =gemini-cx' "$rc" "$rc2" "$rc3" "$S/cx2" "$SOCK"
: > "$S/q-cx/quit"
(cd "$S" && fd_run codex "$S/cp" -- "$CLI" start "$WT3" --name cp); rc=$?
gws_t "codex: a Codex director without the flag is refused, nothing created" sh -c "$NONE"' && grep -q "everything-allowed" "$1"' "$rc" "$S/cp.err" "$SOCK" "$SR/cp"

# --- a crew worker as the director: started without checks, its grant naming gemini -----------------------------------
echo '{"child":true}' > "$HOME/stub.json"
(cd "$S" && CREW_WORKER=1 AGENT_MAY_START=crew,gemini FD_QUEUE="$S/q-cw" fd_run claude "$S/cw" "$FLAG" -- "$CLI" start "$WT3" --name cw); rc=$?
CW=$(cat "$S/cw.pid") && DIRS+=("$CW")
gws_t "sub-worker: a crew worker started without checks, granted gemini, starts one tagged with its pid" sh -c '[ "$0" = 0 ] &&
  [ "$(tmux -L "$1" show-options -qv -t =gemini-cw: @gemini_owner)" = "$2" ]' "$rc" "$SOCK" "$CW"
RW=$(jq -rR 'fromjson? | select(.type == "spawned") | .pid' "$SR/cw/log.ndjson")
RW=$(ls "$HOME/stub/$RW.json" "$SUBH/stub/$RW.json" 2> /dev/null | head -n 1)
gws_t "sub-worker: a worker started without --may-start carries no grant" jq -e '.envNames | index("AGENT_MAY_START") | not' "$RW"
(cd "$S" && CREW_WORKER=1 AGENT_MAY_START=crew fd_run claude "$S/cn" "$FLAG" -- "$CLI" start "$WT2" --name cn); rc=$?
gws_t "sub-worker: a crew worker whose grant lacks gemini starts none" sh -c '[ "$0" = 2 ] && grep -q "starts only what its grant names (AGENT_MAY_START: crew)" "$1" &&
  ! tmux -L "$2" has-session -t =gemini-cn && [ ! -e "$3" ]' "$rc" "$S/cn.err" "$SOCK" "$SR/cn"
fd_as "$S/q-cw" "$S/cw1" "$S/cw1e" "$CLI" send cw "$S/mcx"; rc=$?
fd_as "$S/q-cw" "$S/cw2" "$S/cw2e" "$CLI" wait cw 0 --timeout 30; rc2=$?
gws_t "sub-worker: its director sends to it and waits for the turn" sh -c '[ "$0$1" = 00 ] && grep -q "^turn 1: from=director" "$2"' "$rc" "$rc2" "$S/cw2"
# A Gemini worker's mark with no agy between: only its own agy steers.
for m in "AGENT_CONSULT:steers nothing (AGENT_CONSULT)" "GEMINI_WORKER:only its own agy session steers"; do
  fd_as "$S/q-cw" /dev/null "$S/e" env "${m%%:*}=1" "$S/unmark" "$CLI" send cw "$S/mcx"; rc=$?
  fd_as "$S/q-cw" /dev/null "$S/e2" env "${m%%:*}=1" "$S/unmark" "$CLI" wait cw 0 --timeout 5; rc2=$?
  fd_as "$S/q-cw" /dev/null "$S/e3" env "${m%%:*}=1" "$S/unmark" "$CLI" stop cw; rc3=$?
  gws_t "sub-worker: under ${m%%:*}, send, wait and stop on its own worker each exit 2, and it lives on" sh -c '[ "$0$1$2" = 222 ] &&
    grep -qF "$6" "$3" && grep -qF "$6" "$4" && grep -qF "$6" "$5" && tmux -L "$7" has-session -t =gemini-cw' \
    "$rc" "$rc2" "$rc3" "$S/e" "$S/e2" "$S/e3" "${m#*:}" "$SOCK"
done
# A Claude Code session nearer than the worker, with the worker's CLAUDE_PID borrowed.
fd_as "$S/q-cw" /dev/null "$S/e" "$FD_DIR/claude" -c "$FD_CODE" -- env CLAUDE_PID="$CW" "$CLI" wait cw 0 --timeout 5; rc=$?
fd_as "$S/q-cw" /dev/null "$S/e2" "$FD_DIR/claude" -c "$FD_CODE" -- env CLAUDE_PID="$CW" "$CLI" stop cw; rc2=$?
gws_t "sub-worker: wait and stop with a borrowed CLAUDE_PID under another harness exit 2, and the worker lives on" sh -c '[ "$0$1" = 22 ] &&
  grep -q "is not an ancestor of this command, or another harness is nearer" "$2" && grep -q "is not an ancestor of this command, or another harness is nearer" "$3" &&
  tmux -L "$4" has-session -t =gemini-cw' "$rc" "$rc2" "$S/e" "$S/e2" "$SOCK"
fd_as "$S/q-cw" /dev/null "$S/e" "$CLI" stop cw --force; rc=$?
gws_t "sub-worker: stop --force exits 2, and the worker lives on" sh -c '[ "$0" = 2 ] && grep -q "force is the owner" "$1" && tmux -L "$2" has-session -t =gemini-cw' "$rc" "$S/e" "$SOCK"
# A worker that recorded no director, and one whose ready line names another.
mkdir -p "$SR/nobody" "$SR/theirs" && : > "$SR/nobody/log.ndjson" &&
  jq -cn --arg m "theirs.$(printf '%032x' 7)" '{src: "gw", type: "ready", director: {pid: 1}, pid: 999999, sid: 999999, start: 1, marker: $m}' > "$SR/theirs/log.ndjson" ||
  echo "FAIL  fixture: an ownerless and another director's worker"
fd_as "$S/q-cw" /dev/null "$S/e" "$CLI" send nobody "$S/mcx"; rc=$?
fd_as "$S/q-cw" /dev/null "$S/e2" "$CLI" wait nobody 0 --timeout 5; rc2=$?
fd_as "$S/q-cw" /dev/null "$S/e3" "$CLI" stop nobody; rc3=$?
gws_t "sub-worker: send, wait and stop on a worker that recorded no director each exit 2, nothing queued" sh -c '[ "$0$1$2" = 222 ] &&
  grep -q "records no director" "$3" && grep -q "records no director" "$4" && grep -q "records no director" "$5" && [ -z "$(ls -A "$6/inbox" 2> /dev/null)" ]' \
  "$rc" "$rc2" "$rc3" "$S/e" "$S/e2" "$S/e3" "$SR/nobody"
fd_as "$S/q-cw" /dev/null "$S/e" "$CLI" stop theirs; rc=$?
gws_t "sub-worker: stop on another director's worker exits 2" sh -c '[ "$0" = 2 ] && grep -q "belongs to another director" "$1"' "$rc" "$S/e"
{ mkdir -p "$SR/badid" && jq -cn --argjson d "$CW" '{src: "gw", type: "ready", director: {pid: $d}, pid: 1, sid: 1, start: 1, marker: "x"}' > "$SR/badid/log.ndjson"; } ||
  echo "FAIL  fixture: an own worker whose ready line names no process"
fd_as "$S/q-cw" /dev/null "$S/e" "$CLI" stop badid; rc=$?
gws_t "sub-worker: stop on its own worker whose ready line names no process to stop exits 2" sh -c '[ "$0" = 2 ] && grep -q "names no process to stop" "$1"' "$rc" "$S/e"
# A ready line naming the worker, and a live session of that name another director started since.
{ mkdir -p "$SR/mixed" && jq -cn --argjson d "$CW" --arg m "mixed.$(printf '%032x' 7)" '{src: "gw", type: "ready", director: {pid: $d}, pid: 999999, sid: 999999, start: 1, marker: $m}' > "$SR/mixed/log.ndjson" &&
  tmux -L "$SOCK" new-session -d -s gemini-mixed sleep 600 && tmux -L "$SOCK" set-option -t =gemini-mixed: @gemini_owner 1; } ||
  echo "FAIL  fixture: a session of the worker's name that another director started"
fd_as "$S/q-cw" /dev/null "$S/e" "$CLI" stop mixed; rc=$?
gws_t "sub-worker: stop on a session of its worker's name that another director started since exits 2, and it lives on" sh -c '[ "$0" = 2 ] &&
  grep -q "belongs to another director" "$1" && tmux -L "$2" has-session -t =gemini-mixed' "$rc" "$S/e" "$SOCK"
tmux -L "$SOCK" kill-session -t =gemini-mixed
rm -rf -- "$SR/nobody" "$SR/theirs" "$SR/mixed" "$SR/badid"
fd_as "$S/q-cw" "$S/cw3" "$S/cw3e" "$CLI" stop cw; rc=$?
gws_t "sub-worker: its director stops it, and nothing agy started is left" sh -c '[ "$0" = 0 ] && ! tmux -L "$1" has-session -t =gemini-cw && sh -c "$3" "$2"' "$rc" "$SOCK" "$RW" "$EMPTY"
: > "$S/q-cw/quit"

# --- a Gemini worker as the director: its agy, started without checks, granted gemini and writer-codex ----------------
# Its turn runs nest.sh as agy's child, as agy runs a command, in the subscription home the engine gives agy. The
# engine passes on neither the tmux socket nor TMUX_TMPDIR, so nest.sh names the smoke's: no launcher here may fall
# back to a live default.
cat > "$S/nest.sh" << NEST
case \${GEMINI_WORKER_ID:-} in gp.*) ;; *) exit 0 ;; esac
export GEMINI_WORKER_TMUX_SOCKET="$SOCK"${TMUX_TMPDIR:+ TMUX_TMPDIR="$TMUX_TMPDIR"}
r() { n=\$1; shift; "\$@" > "$S/nest.\$n.out" 2> "$S/nest.\$n.err"; echo \$? > "$S/nest.\$n.rc"; }
r env sh -c 'printf "%s\n" "\$HOME" "\$AGENT_MAY_START"'
r all "$CLI" start "$WT2" --name na --may-start all
r crew "$CLI" start "$WT2" --name nc --may-start crew
r empty "$CLI" start "$WT2" --name ne --may-start ""
r start "$CLI" start "$WT2" --name nest --may-start gemini
r tag tmux -L "$SOCK" show-options -qv -t =gemini-nest: @gemini_owner
r send "$CLI" send nest "$S/mcx"
r wait "$CLI" wait nest 0 --timeout 60
r theirs "$CLI" send theirs "$S/mcx"
r force "$CLI" stop nest --force
r stop "$CLI" stop nest
: > "$S/nest.done"
NEST
{ jq -n --arg c "bash $S/nest.sh" '{child: true, turns: [{sh: $c}]}' > "$HOME/stub.json" && mkdir -p "$SR/theirs" &&
  jq -cn '{src: "gw", type: "ready", director: {pid: 1}, pid: 999999, sid: 999999, start: 1, marker: "theirs.x"}' > "$SR/theirs/log.ndjson"; } ||
  echo "FAIL  fixture: the nesting stub and another director's worker"
(cd "$S" && FD_QUEUE="$S/q-gp" fd_run claude "$S/gp" "$FLAG" -- "$CLI" start "$WT1" --name gp --may-start consult,gemini,writer-codex); rc=$?
GP=$(cat "$S/gp.pid") && DIRS+=("$GP")
RP=$(jq -rR 'fromjson? | select(.type == "spawned") | .pid' "$SR/gp/log.ndjson")
RP="$SUBH/stub/$RP.json"
fd_as "$S/q-gp" /dev/null /dev/null "$CLI" send gp "$S/mcx"; rc2=$?
for _ in $(seq 600); do [ -e "$S/nest.done" ] && break; sleep 0.5; done
fd_as "$S/q-gp" "$S/gpw" /dev/null "$CLI" wait gp 0 --timeout 30; rc3=$?
gws_t "gemini parent: a director started without checks starts one granted gemini,writer-codex,consult, whose agy alone carries it" sh -c '[ "$0$1$2" = 000 ] &&
  [ -e "$3" ] && jq -e --arg h "$4" ".env.AGENT_MAY_START == \"gemini,writer-codex,consult\" and .env.HOME == \$h" "$5" &&
  [ "$(cat "$6")" = "$(printf "%s\ngemini,writer-codex,consult" "$4")" ] && grep -q "^turn 1: from=director" "$7"' \
  "$rc" "$rc2" "$rc3" "$S/nest.done" "$SUBH" "$RP" "$S/nest.env.out" "$S/gpw"
gws_t "gemini parent: --may-start all, crew or empty under it exit 2 and start nothing" sh -c '[ "$(cat "$0.all.rc" "$0.crew.rc" "$0.empty.rc")" = "$(printf "2\n2\n2")" ] &&
  grep -q "a grant only narrows: writer-claude is not in this worker.s grant (gemini,writer-codex,consult)" "$0.all.err" &&
  grep -q "a grant is a comma-separated list of: gemini, writer-codex, writer-claude, consult; or all" "$0.crew.err" &&
  grep -q "a grant is a comma-separated list of" "$0.empty.err" && [ ! -e "$1/na" ] && [ ! -e "$1/nc" ] && [ ! -e "$1/ne" ]' "$S/nest" "$SR"
RN=$(jq -rR 'fromjson? | select(.type == "spawned") | .pid' "$SR/nest/log.ndjson")
RN="$SUBH/stub/$RN.json"
gws_t "gemini parent: its agy starts a child granted gemini, tagged and recorded with agy's pid, its state under the home above the subscription home" \
  sh -c 'a=$(jq -r .pid "$3") && [ "$(cat "$0.start.rc")" = 0 ] && [ "$(cat "$0.tag.out")" = "$a" ] && [ -d "$1/nest" ] && [ ! -e "$2/.cache/gemini-worker" ] &&
    jq -R -e --argjson a "$a" "fromjson? | select(.type == \"ready\") | .director.pid == \$a" "$1/nest/log.ndjson" &&
    jq -e --arg h "$2" ".env.AGENT_MAY_START == \"gemini\" and .env.HOME == \$h" "$4"' "$S/nest" "$SR" "$SUBH" "$RP" "$RN"
gws_t "gemini parent: it sends to its own child, waits for the turn and stops it; another director's worker and --force exit 2" \
  sh -c '[ "$(cat "$0.send.rc" "$0.wait.rc" "$0.theirs.rc" "$0.force.rc" "$0.stop.rc")" = "$(printf "0\n0\n2\n2\n0")" ] &&
    grep -q "^turn 1: from=director" "$0.wait.out" && grep -q "belongs to another director" "$0.theirs.err" && grep -q "force is the owner" "$0.force.err" &&
    ! tmux -L "$1" has-session -t =gemini-nest && sh -c "$3" "$2"' "$S/nest" "$SOCK" "$RN" "$EMPTY"
rm -rf -- "$SR/theirs"
fd_as "$S/q-gp" /dev/null /dev/null "$CLI" stop gp; rc=$?
gws_t "gemini parent: its director stops it, and nothing its agy started is left" sh -c '[ "$0" = 0 ] && ! tmux -L "$1" has-session -t =gemini-gp && sh -c "$3" "$2"' "$rc" "$SOCK" "$RP" "$EMPTY"
: > "$S/q-gp/quit"

gws_t "stop: a crew-x session on another server survives every stop" tmux -L "$SOCK2" has-session -t =crew-x
gws_t "stop: the non-worker session on the workers' server survives too" tmux -L "$SOCK" has-session -t =keep
gws_tn "no worker session is left" sh -c 'tmux -L "$0" list-sessions -F "#{session_name}" | grep -q "^gemini-"' "$SOCK"

exit "$FAIL"
