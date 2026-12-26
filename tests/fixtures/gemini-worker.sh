# shellcheck shell=bash disable=SC2016,SC2034 # literal $… in sh -c bodies; what it sets is read by the smokes
# The Gemini worker smokes' fixture (smoke-gemini-worker.sh, smoke-gemini-worker-race.sh), sourced first: real tmux on
# private sockets, real Bun, a temp HOME and a stand-in agy compiled from tests/fixtures/agy-stub.ts. Only what a worker
# needs is staged in a temp tree (the launcher and its update library, the CLI, the shims, lib/director.sh,
# lib/agy-repo.sh and lib/sweep.sh), with an engines/agy.ts that is a harness running the real pump core with that home,
# short limits and real signals. No consult entry point, real agy, key or network. Everything it makes goes at exit.
set -uo pipefail
export LC_ALL=C

[ "$(uname -s)" = Linux ] || { echo "skip  Linux only"; exit 0; }
for c in tmux python3 jq script pgrep bun git; do command -v "$c" > /dev/null || { echo "skip  $c not installed"; exit 0; }; done
jq -n --raw-output0 '""' > /dev/null 2>&1 || { echo "FAIL  jq 1.7 or later is needed (--raw-output0)"; exit 1; }

umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
S="$(mktemp -d)" && S="$(cd "$S" && pwd -P)" || { echo "FAIL  fixture setup: a temp dir"; exit 1; }
SOCK="gws-$$" SOCK2="gws2-$$" SOCK3="gws3-$$" SOCK4="gws4-$$" SOCK5="gws5-$$" FLAG=--dangerously-skip-permissions
CLI="$S/tree/skills/gemini/scripts/worker-gemini.sh" SR="$S/home/.cache/gemini-worker" DIRS=() RACE=() FAIL=0
gws_t() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
gws_tn() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "FAIL  $label (expected failure)"; FAIL=1; else echo "ok    $label"; fi; }
# Workers first, by the CLI's own stop, then the two racing tui calls (each timeout passes TERM on, then KILLs), the
# directors and the five tmux servers this run made.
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
  tmux -L "$SOCK3" kill-server 2> /dev/null
  tmux -L "$SOCK4" kill-server 2> /dev/null
  tmux -L "$SOCK5" kill-server 2> /dev/null
  # kill-server leaves the socket files behind.
  for d in "$SOCK" "$SOCK2" "$SOCK3" "$SOCK4" "$SOCK5"; do rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$d"; done
  if [ -n "${KEEP:-}" ]; then echo "kept $S"; else rm -rf "$S"; fi
}
trap gws_cleanup EXIT
export GEMINI_WORKER_TMUX_SOCKET="$SOCK" HOME="$S/home" TMPDIR="$S/tmp" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GWS_FIFO="$S/rc.fifo" CLAUDE_CODE_MESSAGING_TOKEN=director-secret
unset TMUX CLAUDE_PID GEMINI_WORKER CREW_WORKER CODEX_THREAD_ID AGENT_WRITER AGENT_CONSULT ORCHESTRATE_LEAD
CANARY=AIzaQz1Rx2Sw3Tv4Uu5Vt6Ws7Xr8Yq9Zp0Ao1Bn2Cm3
# A subscription home with a fake login, staged from the start: key mode never looks there.
SUBH="$HOME/.gemini-accounts/sub" LOGIN="$HOME/.gemini-accounts/sub/.gemini/antigravity-cli/antigravity-oauth-token"
REPO="$S/repo" WT1="$S/repo/.claude/worktrees/w1" WT2="$S/repo/.claude/worktrees/w2" WT3="$S/repo/.claude/worktrees/w3"
WT4="$S/repo/.claude/worktrees/w4" WT5="$S/repo/.claude/worktrees/w5"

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
# The update library with its tools led by stubs, so no smoke reaches the network: curl logs each fetch and serves
# $S/aup/manifest or $S/aup/archive by URL with a 200 (exit 6, a failed lookup, when absent); getent names this HOME.
AUP_LIB="$S/tree/skills/gemini/scripts/agy-update-lib.sh"
{ mkdir -p "$S/aup/bin" && sed "s|^AUP_TOOLS=.*|AUP_TOOLS=$S/aup/bin:/usr/bin:/bin|" "$ROOT/skills/gemini/scripts/agy-update-lib.sh" > "$AUP_LIB" &&
  grep -q "^AUP_TOOLS=$S/aup/bin:" "$AUP_LIB" && printf '#!/bin/sh\necho "me:x:$2:$2:me:%s:/bin/sh"\n' "$HOME" > "$S/aup/bin/getent" &&
  cat > "$S/aup/bin/curl" << EOF && chmod 755 "$S/aup/bin/getent" "$S/aup/bin/curl"; } || { echo "FAIL  fixture setup: the update library"; exit 1; }
#!/bin/bash
printf '%s\n' "\$*" >> "$S/aup/curl.log"
case \${!#} in */manifests/linux_*) f=$S/aup/manifest ;; *) f=$S/aup/archive ;; esac
while ((\$#)); do [[ \$1 == -D ]] && h=\$2; shift; done
[[ -f \$f ]] || exit 6
printf 'HTTP/2 200\r\n\r\n' > "\$h" && cat -- "\$f"
EOF
cat > "$S/tree/skills/gemini/engines/agy.ts" << EOF || { echo "FAIL  fixture setup: the harness"; exit 1; }
// The real pump core, auth and usage with the smoke's home, short limits and real signals. The stub records itself first
// thing, so a worker's spawn returns once that record exists: a stub that exits at once is then gone before the pump
// checks it. tui, signin and usage spawn as the engine does: the owner's agy writes to the terminal, and a probe's exits
// at once.
import { type ChildProcess, spawn } from "node:child_process";
import { existsSync, readFileSync, writeSync } from "node:fs";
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
// With director-swap in the home, the pump is given the pid that file holds instead of the director start checked.
const argv = process.argv.slice(2);
if (existsSync(\`\${home}/director-swap\`)) argv[5] = readFileSync(\`\${home}/director-swap\`, "utf8").trim();
process.exit(process.argv[2] === "auth" ? auth(rest, deps) : process.argv[2] === "usage" ? await usage(rest, deps) : await pump(argv, deps));
EOF
{ git init -q "$REPO" && echo x > "$REPO/README" && git -C "$REPO" add . && git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qm init &&
  (cd "$REPO" && for w in w1 w2 w3 w4 w5; do AGENTS_DIR="$S/agents" "$ROOT/bin/agent-worktree" new "$w" --no-start > /dev/null 2>&1 || exit 1; done) &&
  (for w in wh wm wl; do git -C "$REPO" worktree add -q "$REPO/.claude/worktrees/$w" || exit 1; done) &&
  git -C "$REPO" worktree add -q "$S/elsewhere" && git init -q "$REPO/.claude/worktrees/plain" && mkdir "$WT1/sub" "$REPO/.claude/worktrees/wh/.agents" \
    "$REPO/.claude/worktrees/wm/.agents" && echo '{}' > "$REPO/.claude/worktrees/wh/.agents/hooks.json" &&
  echo '{}' > "$REPO/.claude/worktrees/wm/.agents/mcp_config.json" && ln -s "$S" "$REPO/.claude/worktrees/wl/.agents" &&
  printf 'first task\n' > "$S/m1" && printf 'second task\n' > "$S/m2" && printf 'for X only\n' > "$S/mx"; } || { echo "FAIL  fixture setup: the repo and its worktrees"; exit 1; }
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
printf '#!/usr/bin/env bash\nunset GEMINI_WORKER CREW_WORKER AGENT_CONSULT AGENT_WRITER ORCHESTRATE_LEAD\n"$@"\n' > "$S/unmark" && chmod +x "$S/unmark" ||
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

