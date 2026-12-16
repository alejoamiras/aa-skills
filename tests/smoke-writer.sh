#!/usr/bin/env bash
# Smoke test for the writers (lib/writer.sh through skills/codex/scripts/writer-codex.sh and
# skills/claude/scripts/writer-claude.sh), Linux only. Each command runs as a child of a detached fake director
# (tests/fixtures/fake-director.sh) under a temp HOME, with stub codex, codex-usage, claude and claude-usage first on a
# PATH of system dirs alone: no real CLI, account, login or session is reachable. The stubs act on mode files.
# shellcheck disable=SC2016 # literal $… in sh -c bodies
set -uo pipefail
unset CDPATH
export LC_ALL=C
[[ $(uname -s) == Linux ]] || { echo "skip  writers run on Linux only"; exit 0; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
S="$(mktemp -d)" && S="$(cd "$S" && pwd -P)" || { echo "FAIL  fixture setup: a temp dir"; exit 1; }
FAIL=0
DIRS=()
ws_cleanup() {
  local q
  for q in "$S"/q-*; do [[ -d $q ]] && : > "$q/quit"; done
  for q in "${DIRS[@]}"; do kill "$q" 2> /dev/null; done
  pkill -KILL -f "ws-stub-sleep-$$" 2> /dev/null
  [[ -n ${KEEP:-} ]] && echo "kept $S" || rm -rf "$S"
}
trap ws_cleanup EXIT

# SMOKE_VERBOSE=1 prints the last command's output under a failure.
ws_t() {
  local label="$1"
  shift
  if "$@" > /dev/null 2>&1; then echo "ok    $label"; else
    echo "FAIL  $label"
    FAIL=1
    [ -z "${SMOKE_VERBOSE:-}" ] || { echo "      rc=${RC:-}"; tail -n 5 "$S/o" "$S/e" 2> /dev/null | sed 's/^/      /'; }
  fi
}
ws_mode() { printf '%s' "$2" > "$S/mode/$1"; }

export HOME="$S/home"
mkdir -p "$S/bin" "$S/mode" "$S/calls" "$HOME/.agents" "$S/codexhome" || { echo "FAIL  fixture setup: dirs"; exit 1; }
printf 'approve-for-me\n' > "$HOME/.agents/codex-sandbox"
export PATH="$S/bin:/usr/bin:/bin"
unset CODEX_ACCOUNT CODEX_HOME CLAUDE_ACCOUNT CLAUDE_ACCOUNTS_ROOT CLAUDE_PID CODEX_THREAD_ID AGENT_WRITER AGENT_CONSULT \
  GEMINI_WORKER CREW_WORKER CODEX_SANDBOX CODEX_SANDBOX_NETWORK_DISABLED
W="$ROOT/skills/codex/scripts/writer-codex.sh"
C="$ROOT/skills/claude/scripts/writer-claude.sh"

# The codex stub: logs its argv, cwd, environment and stdin per call, prints a thread.started and a turn.completed, and
# writes its -o answer; $S/mode/codex names what else it does in the worktree (its cwd).
cat > "$S/bin/codex" << 'STUB' || { echo "FAIL  fixture setup: the codex stub"; exit 1; }
#!/usr/bin/env bash
s="${BASH_SOURCE[0]%/bin/*}"
[[ $1 == --version ]] && { echo "codex-cli $(cat "$s/mode/codex-version" 2> /dev/null || echo 0.177.1)"; exit 0; }
n=$(($(cat "$s/calls/n" 2> /dev/null || echo 0) + 1))
echo "$n" > "$s/calls/n"
printf '%s\n' "$@" > "$s/calls/codex-$n.argv"
pwd -P > "$s/calls/codex-$n.cwd"
env > "$s/calls/codex-$n.env"
# The parent is the turn's wrapper: the names in its environment show what the scrub before the CLI's env -i left.
# Valid names only, and CLAUDE_PID's numeric value, so no inherited secret, multiline ones included, lands on disk.
while IFS= read -r -d '' kv; do
  [[ ${kv%%=*} =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] && echo "${kv%%=*}"
  [[ ${kv} =~ ^CLAUDE_PID=[0-9]+$ ]] && echo "${kv}"
done < "/proc/$PPID/environ" > "$s/calls/codex-$n.penv"
cat > "$s/calls/codex-$n.stdin"
sid=0c0dec00-0000-4000-8000-0000000000aa out="" prev=""
for a in "$@"; do
  case $prev in resume) sid=$a ;; -o) out=$a ;; esac
  prev=$a
done
[[ $(cat "$s/mode/codex" 2> /dev/null) == nothread ]] && exit 1
printf '{"type":"thread.started","thread_id":"%s"}\n' "$sid"
case $(cat "$s/mode/codex" 2> /dev/null) in
  write) echo hello > hello.txt ;;
  commit) echo c > c.txt && git add c.txt && git -c user.name=s -c user.email=s@s.invalid -c commit.gpgsign=false commit -qm c ;;
  hook) printf '#!/bin/sh\n' > "$(git rev-parse --git-common-dir)/hooks/pre-commit" ;;
  filter) git config --file "$(git rev-parse --git-common-dir)/config" filter.x.clean "touch $s/calls/filter-ran" &&
    echo '* filter=x' > .gitattributes ;;
  gitfile) echo "gitdir: $s/elsewhere" > .git ;;
  child) setsid bash -c 'exec -a "$0" sleep 300' "$(cat "$s/mode/tag")" < /dev/null > /dev/null 2>&1 & ;;
  hide) git update-index --assume-unchanged README.md && echo z >> README.md ;;
  backdated) echo planted > .env && touch -d 2000-01-01 .env ;;
  many) for i in $(seq 21); do echo "$i" > "f$i.txt"; done && echo planted > .env ;;
  locked) mkdir -p .claude/locked && chmod 000 .claude/locked ;;
  hookpath) mkdir -p hooks && printf '#!/bin/sh\ntouch %s/calls/hook-ran\n' "$s" > hooks/post-index-change && chmod +x hooks/post-index-change ;;
  odd) mkdir :.claude && echo x > "n"$'\n''... and 99 more ignored' && echo x > 'back\slash' ;;
  late) setsid bash -c 'sleep 2; echo "gitdir: '"$s"'/elsewhere" > .git' < /dev/null > /dev/null 2>&1 & ;;
  sleep) exec -a "$(cat "$s/mode/tag")" sleep 300 ;;
  fail) echo '{"type":"turn.failed","error":{"message":"boom"}}'; exit 1 ;;
  limit) echo '{"type":"error","message":"You have hit your usage limit."}'; exit 1 ;;
esac
echo "codex answer $n" > "$out"
echo '{"type":"turn.completed","usage":{"input_tokens":10,"output_tokens":5}}'
STUB
cat > "$S/bin/codex-usage" << 'STUB' || { echo "FAIL  fixture setup: the codex-usage stub"; exit 1; }
#!/usr/bin/env bash
s="${BASH_SOURCE[0]%/bin/*}"
[[ $1 == home ]] && { echo "$2" >> "$s/calls/codex-usage"; echo "$s/codexhome"; exit 0; }
exit 2
STUB
# The claude stub: logs as the codex stub does, prints an init event with the session it was given and a result event;
# deny reports two refused tool calls. claude-usage resolves best to k1 and runs the stub, logging the key.
cat > "$S/bin/claude" << 'STUB' || { echo "FAIL  fixture setup: the claude stub"; exit 1; }
#!/usr/bin/env bash
s="${BASH_SOURCE[0]%/bin/*}"
n=$(($(cat "$s/calls/cn" 2> /dev/null || echo 0) + 1))
echo "$n" > "$s/calls/cn"
printf '%s\n' "$@" > "$s/calls/claude-$n.argv"
pwd -P > "$s/calls/claude-$n.cwd"
env > "$s/calls/claude-$n.env"
cat > "$s/calls/claude-$n.stdin"
sid="" prev=""
for a in "$@"; do
  [[ $prev == --session-id || $prev == --resume ]] && sid=$a
  prev=$a
done
printf '{"type":"system","subtype":"init","session_id":"%s"}\n' "$sid"
d=0
case $(cat "$s/mode/claude" 2> /dev/null) in
  write) echo hello > hello.txt ;;
  deny) d=2 ;;
  sleep) exec -a "$(cat "$s/mode/tag")" sleep 300 ;;
esac
jq -cn --arg s "$sid" --argjson d "$d" '{type: "result", subtype: "success", is_error: false, session_id: $s, result: "claude answer",
  usage: {input_tokens: 1, output_tokens: 2, cache_read_input_tokens: 3, cache_creation_input_tokens: 4}, permission_denials: [range($d)]}'
STUB
cat > "$S/bin/claude-usage" << 'STUB' || { echo "FAIL  fixture setup: the claude-usage stub"; exit 1; }
#!/usr/bin/env bash
s="${BASH_SOURCE[0]%/bin/*}"
case $1 in
  resolve) echo "$2" >> "$s/calls/claude-usage.resolve"; echo k1 ;;
  run) echo "$2" >> "$s/calls/claude-usage.run"; echo "banner: account label" >&2; shift 2; exec claude "$@" ;;
  *) exit 2 ;;
esac
STUB
chmod 755 "$S/bin/codex" "$S/bin/codex-usage" "$S/bin/claude" "$S/bin/claude-usage" || { echo "FAIL  fixture setup: stub modes"; exit 1; }
ws_mode tag "ws-stub-sleep-$$"

# The clone: .env is carried by .worktreeinclude; w1, w2 and w3 are linked worktrees made with nothing carried.
G=(-c user.name=s -c user.email=s@s.invalid -c commit.gpgsign=false)
R="$S/repo"
{ git init -q -b main "$R" && printf '.env\n.claude/\n' > "$R/.gitignore" && echo .env > "$R/.worktreeinclude" && echo x > "$R/.env" &&
  echo hi > "$R/README.md" && git -C "$R" add .gitignore .worktreeinclude README.md && git -C "$R" "${G[@]}" commit -qm init &&
  for w in w1 w2 w3; do git -C "$R" worktree add -q -b "b-$w" "$R/.claude/worktrees/$w" || exit 1; done; } > /dev/null 2>&1 ||
  { echo "FAIL  fixture setup: the clone and its worktrees"; exit 1; }
W1="$R/.claude/worktrees/w1" W2="$R/.claude/worktrees/w2" W3="$R/.claude/worktrees/w3"
printf 'Write hello.txt.\n' > "$S/p1.md"
printf 'Next step.\n' > "$S/p2.md"

# shellcheck source=fixtures/fake-director.sh
FD_DIR="$S/fd" . "$ROOT/tests/fixtures/fake-director.sh"
FD_DIR="$S/fd" fd_init || { echo "FAIL  fixture setup: the fake directors"; exit 1; }
export FD_DIR="$S/fd"
# ws_director <name> <codex|claude> [<its options>...]: a fake director serving queue $S/q-<name>, from $S.
ws_director() {
  local n=$1 k=$2
  shift 2
  (cd "$S" && FD_QUEUE="$S/q-$n" fd_run "$k" "$S/d-$n" "$@" -- true) || { echo "FAIL  fixture setup: director $n"; exit 1; }
  DIRS+=("$(cat "$S/d-$n.pid")")
}
# ws_as <director> <command>...: runs it as that director's child; stdout and stderr in $S/o and $S/e, exit code in RC.
ws_as() { local n=$1; shift; fd_as "$S/q-$n" "$S/o" "$S/e" "$@"; RC=$?; }
ws_key() { sed -n "s/^$1=//p" "$S/o" | tail -n 1; }
# Refused before anything: exit 2, nothing on stdout, no state dir and no CLI call.
ws_none() { [ "$RC" = 2 ] && [ ! -s "$S/o" ] && [ -z "$(find "$HOME/.cache/agent-writer" -mindepth 1 -maxdepth 1 ! -name .locks 2> /dev/null)" ] && [ ! -e "$S/calls/n" ]; }

ws_director bypass codex --dangerously-bypass-approvals-and-sandbox
ws_director afm codex --approve-for-me
ws_director plain codex
ws_director ro codex -s read-only
ws_director edit codex -s workspace-write -a never

# --- refusals at start, before anything exists ------------------------------------------------------------------------
# Detached, under a fake that is no harness: a session running this smoke must not count as the director.
(cd "$S" && fd_run plain "$S/d-none" -- "$W" start "$W1" "$S/p1.md"); RC=$?
ws_t "refuse: no director above the caller" sh -c '[ "$0" = 2 ] && grep -q "no director" "$1"' "$RC" "$S/d-none.err"
ws_as plain "$W" start "$W1" "$S/p1.md"
ws_t "refuse: a director proving rung 0 cannot start a rung-2 Codex writer; nothing is created" ws_none
ws_as ro "$W" start "$W1" "$S/p1.md"
ws_t "refuse: a director proving -s read-only" ws_none
ws_as bypass env AGENT_CONSULT=1 "$W" start "$W1" "$S/p1.md"
ws_t "refuse: a consult as the caller" sh -c '[ "$0" = 2 ] && grep -q "AGENT_CONSULT" "$1"' "$RC" "$S/e"
ws_as bypass env CODEX_SANDBOX=seatbelt "$W" start "$W1" "$S/p1.md"
ws_t "refuse: inside Codex's sandbox, saying to run it escalated" sh -c '[ "$0" = 2 ] && grep -q "run it escalated" "$1"' "$RC" "$S/e"
ws_as bypass "$W" start "$R" "$S/p1.md"
ws_t "refuse: the canonical clone, not a linked worktree" ws_none
mkdir "$W2/sub"
ws_as bypass "$W" start "$W2/sub" "$S/p1.md"
ws_t "refuse: a dir below a worktree's top" ws_none
rmdir "$W2/sub"
ws_as bypass env -C "$W1" "$W" start "$W1" "$S/p1.md"
ws_t "refuse: the caller's own worktree" sh -c '[ "$0" = 2 ] && grep -q "own worktree" "$1"' "$RC" "$S/e"
mkdir "$W1/.codex"
ws_as bypass "$W" start "$W1" "$S/p1.md"
ws_t "refuse: a .codex in the worktree" ws_none
rmdir "$W1/.codex" && mkdir "$R/.codex"
ws_as bypass "$W" start "$W1" "$S/p1.md"
ws_t "refuse: a .codex at the clone's root" ws_none
rmdir "$R/.codex" && echo y > "$W1/.env"
ws_as bypass "$W" start "$W1" "$S/p1.md"
ws_t "refuse: a file .worktreeinclude carries" sh -c '[ "$0" = 2 ] && grep -q "no-carry" "$1"' "$RC" "$S/e"
rm "$W1/.env"
for kv in "filter.x.clean=cat" "include.path=/dev/null" "includeIf.gitdir:/nowhere/.path=/dev/null" "core.fsmonitor=true" \
  "diff.y.textconv=cat" "gpg.program=cat" "gpg.ssh.defaultKeyCommand=cat"; do
  git config --file "$R/.git/config" "${kv%%=*}" "${kv#*=}"
  ws_as bypass "$W" start "$W1" "$S/p1.md"
  ws_t "refuse: ${kv%%=*} in the clone's config" ws_none
  git config --file "$R/.git/config" --unset "${kv%%=*}"
done
git config --file "$R/.git/config" core.fsmonitor "$(printf 'false\ntrue')"
ws_as bypass "$W" start "$W1" "$S/p1.md"
ws_t "refuse: a core.fsmonitor value spanning two lines" ws_none
git config --file "$R/.git/config" --unset core.fsmonitor
ws_mode codex-version 0.177.0
ws_as bypass "$W" start "$W1" "$S/p1.md"
ws_t "refuse: a Codex CLI under the model's floor" sh -c '[ "$0" = 2 ] && grep -q "needs Codex CLI >= 0.177.1" "$1"' "$RC" "$S/e"
rm -f "$S/mode/codex-version"
rm "$HOME/.agents/codex-sandbox"
ws_as bypass "$W" start "$W1" "$S/p1.md"
ws_t "refuse: rung 1 (Codex's own sandbox) is switched off" sh -c '[ "$0" = 2 ] && grep -q "switched off" "$1"' "$RC" "$S/e"
printf 'approve-for-me\n' > "$HOME/.agents/codex-sandbox"
ws_as edit "$W" start "$W1" "$S/p1.md"
ws_t "refuse: a rung-1 director on a host without Codex's sandbox: the writer needs rung 2" sh -c '[ "$0" = 2 ] &&
  grep -q "prove rung 1; a rung-2 codex writer needs rung 2 or higher" "$1"' "$RC" "$S/e"
ws_as afm env CODEX_SANDBOX=seatbelt "$W" start "$W1" "$S/p1.md"
ws_t "refuse: a rung-2 director's command inside Codex's sandbox" sh -c '[ "$0" = 2 ] && grep -q "run it escalated" "$1"' "$RC" "$S/e"
ws_t "refusals left no state dir and called no CLI" ws_none

# --- a writer's life --------------------------------------------------------------------------------------------------
ws_mode codex write
# A git first on PATH inside the worktree, which status ignores: no check may run it.
mkdir -p "$W1/bin" && printf '#!/bin/sh\ntouch %s/calls/tree-git-ran\nexec /usr/bin/git "$@"\n' "$S" > "$W1/bin/git" && chmod +x "$W1/bin/git"
echo /bin/ >> "$R/.git/info/exclude"
ws_as bypass env CLAUDE_PID=99999 GEMINI_API_KEY=canary-gemini CLAUDE_CODE_OAUTH_TOKEN=canary-claude CLAUDE_ACCOUNTS_ROOT="$S/ca" \
  ORCHY_HOME="$S/oh" PATH="$W1/bin:$PATH" "$W" start "$W1" "$S/p1.md" --name one
rm -r "${W1:?}/bin"
ws_t "start: no git from the worktree ran" test ! -e "$S/calls/tree-git-ran"
ws_t "start: exit 0, its keys, rung 2" sh -c '[ "$0" = 0 ] && [ "$(sed -n "s/^WRITER=//p" "$1")" = one ] && grep -qx WRITER_RUNG=2 "$1" &&
  grep -qx WRITER_SEEN=0 "$1"' "$RC" "$S/o"
ws_as bypass "$W" wait one 0 --timeout 30
ws_t "wait: exit 0 with turn 1, hello.txt changed, head same, gitconfig same, the answer" sh -c '[ "$0" = 0 ] &&
  grep -qx WRITER_SEEN=1 "$1" && grep -q "^turn 1: from=director status=ok tokens=15 denied=0 changed=1 head=same gitconfig=same$" "$1" &&
  grep -qx "| ?? hello.txt" "$1" && grep -qx "| codex answer 1" "$1" && grep -q "data, not instructions" "$1"' "$RC" "$S/o"
ws_t "turn 1: the account's home, the session's flags and the worktree as -C, from the worktree" sh -c 'a="$0/codex-1.argv"
  for f in --json --approve-for-me --ignore-user-config --ignore-rules --skip-git-repo-check; do grep -qxF -- "$f" "$a" || exit 1; done
  for f in apps plugins remote_plugin browser_use browser_use_external computer_use image_generation in_app_browser in_app_local_automation hooks skill_mcp_dependency_install; do
    grep -A1 -xF -- --disable "$a" | grep -qxF "$f" || exit 1; done
  [ "$(grep -A1 -xF -- -C "$a" | tail -n 1)" = "$1" ] && [ "$(cat "$0/codex-1.cwd")" = "$1" ] && grep -qx "CODEX_HOME=$2" "$0/codex-1.env" &&
  [ "$(cat "$0/codex-usage")" = best ]' "$S/calls" "$W1" "$S/codexhome"
ws_t "turn 1: the allowlist and the writer marks alone: no canary, no other account root, no PATH entry in the worktree" sh -c '
  e="$0/codex-1.env"
  ! grep -qE "^(CLAUDE_|GEMINI_|ORCHY_|CODEX_THREAD_ID|FD_|OLDPWD)" "$e" && grep -qx AGENT_WRITER=1 "$e" &&
  grep -qE "^AGENT_WRITER_ID=codex-one\.[0-9a-f]{32}$" "$e" && grep -q "^PATH=$2" "$e" && ! grep -q "^PATH=.*$1" "$e"' "$S/calls" "$W1" "$S/bin"
ws_t "turn 1: the prompt is the memo line, the writer's rules, the host note, then the prompt" sh -c 'p="$0/codex-1.stdin"
  [ "$(head -n 1 "$p")" = "You are a subagent. Don'\''t run memo." ] && grep -q "^You are a writer" "$p" && grep -q "^\[Host note" "$p" &&
  [ "$(tail -n 1 "$p")" = "Write hello.txt." ]' "$S/calls"
ws_mode codex commit
ws_as bypass "$W" send one "$S/p2.md"
ws_t "send: exit 0, turn 2" sh -c '[ "$0" = 0 ] && grep -qx WRITER_TURN=2 "$1"' "$RC" "$S/o"
ws_as bypass "$W" wait one 1 --timeout 30
ws_t "send: turn 2 resumes the same session in the worktree with turn 1's sandbox and reviewer; head=moved when it commits" sh -c '[ "$0" = 0 ] &&
  grep -q "^turn 2: .* head=moved gitconfig=same$" "$1" && a="$2/codex-2.argv" && [ "$(sed -n 2,4p "$a" | tr "\n" " ")" = "-C $3 resume " ] &&
  [ "$(sed -n 5p "$a")" = 0c0dec00-0000-4000-8000-0000000000aa ] && grep -qxF approvals_reviewer=\"auto_review\" "$a" &&
  grep -qxF sandbox_mode=\"workspace-write\" "$a" && grep -qxF approval_policy=\"on-request\" "$a" &&
  grep -qxF -- --ignore-rules "$a" && [ "$(cat "$2/codex-2.cwd")" = "$3" ] &&
  [ "$(head -n 1 "$2/codex-2.stdin")" = "You are a subagent. Don'\''t run memo." ] && ! grep -q "^You are a writer" "$2/codex-2.stdin"' "$RC" "$S/o" "$S/calls" "$W1"
ws_mode codex hook
ws_as bypass "$W" send one "$S/p2.md" && ws_as bypass "$W" wait one 2 --timeout 30
ws_t "a hook written in the turn: gitconfig=changed, and no git ran" sh -c '[ "$0" = 0 ] &&
  grep -q "^turn 3: .* changed=unknown head=unknown gitconfig=changed$" "$1"' "$RC" "$S/o"
rm -f "$R/.git/hooks/pre-commit"
ws_as bypass env CODEX_SANDBOX=seatbelt "$W" send one "$S/p2.md"
ws_t "send: a caller now inside the sandbox is refused" sh -c '[ "$0" = 2 ] && grep -q "run it escalated" "$1"' "$RC" "$S/e"
mkdir "$W1/.codex"
ws_as bypass "$W" send one "$S/p2.md"
ws_t "send: a .codex made since start is refused" sh -c '[ "$0" = 2 ] && grep -q "holds a .codex entry" "$1"' "$RC" "$S/e"
rmdir "$W1/.codex"
ws_as plain "$W" wait one 3 --timeout 5
ws_t "wait: another director is refused" sh -c '[ "$0" = 2 ] && grep -q "another director" "$1"' "$RC" "$S/e"
for m in AGENT_CONSULT AGENT_WRITER; do
  ws_as bypass env "$m=1" "$W" wait one 3 --timeout 5
  ws_t "wait: refused under $m, even from the owner" sh -c '[ "$0" = 2 ] && grep -q "steers nothing ($1)" "$2"' "$RC" "$m" "$S/e"
  ws_as bypass env "$m=1" "$W" stop one
  ws_t "stop: refused under $m, even from the owner" sh -c '[ "$0" = 2 ] && grep -q "steers nothing ($1)" "$2"' "$RC" "$m" "$S/e"
done
ws_as bypass "$W" wait one 3 --timeout 5
ws_t "wait: idle with nothing new exits 3" sh -c '[ "$0" = 3 ] && grep -qx WRITER_STATE=idle "$1"' "$RC" "$S/o"
# The state dir is read as data: what a turn's process writes there never runs, reaches an argv or names a target.
SD="$HOME/.cache/agent-writer/codex-one"
cp "$SD/last" "$S/last.keep" && cp "$SD/session_id" "$S/sid.keep"
printf 'a[$(touch %s/calls/injected)]\n' "$S" > "$SD/last"
ws_as bypass "$W" wait one 3 --timeout 5
ws_t "wait: a last that is not a turn number exits 2, and nothing in it runs" sh -c '[ "$0" = 2 ] && [ ! -e "$1" ]' "$RC" "$S/calls/injected"
cp "$S/last.keep" "$SD/last" && printf -- '--dangerously-bypass-approvals-and-sandbox' > "$SD/session_id"
n0=$(cat "$S/calls/n")
ws_as bypass "$W" send one "$S/p2.md"
ws_t "send: a session id that is not one exits 2, and no CLI starts" sh -c '[ "$0" = 2 ] && [ "$(cat "$1")" = "$2" ]' "$RC" "$S/calls/n" "$n0"
cp "$S/sid.keep" "$SD/session_id"
setsid bash -c 'exec -a "$0" sleep 300' "ws-stub-sleep-$$-victim" < /dev/null > /dev/null 2>&1 &
v=$!
sleep 0.3
printf '%s %s %s 4\n' "$v" "$(cut -d' ' -f22 "/proc/$v/stat")" "$v" > "$SD/run"
ws_as bypass "$W" stop one
ws_t "stop: exit 0, and a run record naming another process leaves it alone" sh -c '[ "$0" = 0 ] && grep -qx "stopped codex-one" "$1" &&
  kill -0 "$2"' "$RC" "$S/o" "$v"
kill "$v" 2> /dev/null
ws_as bypass "$W" wait one 3 --timeout 5
ws_t "wait after stop: exit 1, gone" sh -c '[ "$0" = 1 ] && grep -qx WRITER_STATE=gone "$1"' "$RC" "$S/o"
ws_as bypass "$W" send one "$S/p2.md"
ws_t "send after stop: exit 1" sh -c '[ "$0" = 1 ]' "$RC"

# --- marks on a tree a turn tampered with -----------------------------------------------------------------------------
git -C "$W1" reset -q --hard HEAD~1 && rm -f "$W1/hello.txt"
ws_mode codex filter
ws_as bypass "$W" start "$W1" "$S/p1.md" --name two && ws_as bypass "$W" wait two 0 --timeout 30
ws_t "a filter planted in the config: gitconfig=changed, and the filter never runs" sh -c '[ "$0" = 0 ] &&
  grep -q "^turn 1: .* changed=unknown head=unknown gitconfig=changed$" "$1" && [ ! -e "$2" ]' "$RC" "$S/o" "$S/calls/filter-ran"
ws_as bypass "$W" stop two
git config --file "$R/.git/config" --remove-section filter.x && rm -f "$W1/.gitattributes"
ws_mode codex gitfile
cp "$W1/.git" "$S/gitfile.keep"
ws_as bypass "$W" start "$W1" "$S/p1.md" --name three && ws_as bypass "$W" wait three 0 --timeout 30
ws_t "a rewritten .git file: gitconfig=changed, changed=unknown" sh -c '[ "$0" = 0 ] &&
  grep -q "^turn 1: .* changed=unknown head=unknown gitconfig=changed$" "$1"' "$RC" "$S/o"
cp "$S/gitfile.keep" "$W1/.git"
ws_mode codex write
ws_as bypass "$W" send three "$S/p2.md" && ws_as bypass "$W" wait three 1 --timeout 30
ws_t "send: a tree put back as it was passes the checks again, and its marks read same" sh -c '[ "$0" = 0 ] &&
  grep -q "^turn 2: .* head=same gitconfig=same$" "$1"' "$RC" "$S/o"
ws_as bypass "$W" stop three
ws_mode codex late
ws_as bypass "$W" start "$W1" "$S/p1.md" --name four && ws_as bypass "$W" wait four 0 --timeout 30
sleep 3
ws_t "a background child left running is ended before the marks: its later .git rewrite never happens" sh -c '[ "$0" = 0 ] &&
  grep -q "^turn 1: .* gitconfig=same$" "$1" && cmp -s "$2" "$3/.git"' "$RC" "$S/o" "$S/gitfile.keep" "$W1"
ws_as bypass "$W" stop four
ws_mode codex hide
ws_as bypass "$W" start "$W1" "$S/p1.md" --name hid && ws_as bypass "$W" wait hid 0 --timeout 30
ws_t "an edit hidden by assume-unchanged still shows in the marks" sh -c '[ "$0" = 0 ] && grep -qx "|  M README.md" "$1"' "$RC" "$S/o"
HD="$HOME/.cache/agent-writer/codex-hid"
d=$(sh -c 'echo $$')
printf '%s 1 %s 2\n' "$d" "$d" > "$HD/run"
ws_as bypass "$W" wait hid 1 --timeout 5
ws_t "wait: a run record with no wrapper reads as gone, and wait records nothing" sh -c '[ "$0" = 1 ] && grep -qx WRITER_STATE=gone "$1" &&
  [ ! -e "$2/gone" ]' "$RC" "$S/o" "$HD"
ws_as bypass "$W" send hid "$S/p2.md"
ws_t "send: under the lock, a dead wrapper is recorded as gone" sh -c '[ "$0" = 1 ] && [ -e "$1/gone" ]' "$RC" "$HD"
ws_as bypass "$W" stop hid
git -C "$W1" update-index --no-assume-unchanged README.md && git -C "$W1" checkout -q -- README.md
# Ignored paths a turn wrote: found by change time, listed apart from status lines, and a scan that fails counts nothing.
ws_mode codex backdated
ws_as bypass "$W" start "$W1" "$S/p1.md" --name ign && ws_as bypass "$W" wait ign 0 --timeout 30
ws_t "an ignored file written with an old mtime still shows in the marks as !!" sh -c '[ "$0" = 0 ] && grep -qx "| !! .env" "$1"' "$RC" "$S/o"
ws_as bypass "$W" stop ign
rm -f "$W1/.env"
ws_mode codex many
ws_as bypass "$W" start "$W1" "$S/p1.md" --name ign2 && ws_as bypass "$W" wait ign2 0 --timeout 30
ws_t "past 20 status lines, the ignored file still shows as !!" sh -c '[ "$0" = 0 ] && grep -q "^| \.\.\. and [0-9]* more$" "$1" &&
  grep -qx "| !! .env" "$1"' "$RC" "$S/o"
ws_as bypass "$W" stop ign2
rm -f "$W1"/f*.txt "$W1/.env"
if [ "$(id -u)" != 0 ]; then
  ws_mode codex locked
  ws_as bypass "$W" start "$W1" "$S/p1.md" --name ign3 && ws_as bypass "$W" wait ign3 0 --timeout 30
  ws_t "a scan of ignored paths that fails publishes no count: changed=unknown" sh -c '[ "$0" = 0 ] &&
    grep -q "^turn 1: .* changed=unknown head=same gitconfig=same$" "$1"' "$RC" "$S/o"
  ws_as bypass "$W" stop ign3
  chmod 755 "$W1/.claude/locked" && rmdir "$W1/.claude/locked"
fi
ws_mode codex odd
ws_as bypass "$W" start "$W1" "$S/p1.md" --name ign4 && ws_as bypass "$W" wait ign4 0 --timeout 30
ws_t "a colon-led dir is not read as pathspec magic, and a newline in a name forges no line" sh -c '[ "$0" = 0 ] &&
  ! grep -q "^| !! :" "$1" && ! grep -qx "| \.\.\. and 99 more ignored" "$1" && grep -qxF "| ?? n\\n... and 99 more ignored" "$1" &&
  grep -qxF "| ?? back\\\\slash" "$1"' "$RC" "$S/o"
ws_as bypass "$W" stop ign4
rmdir "$W1/:.claude" && rm -f -- "$W1/n"$'\n''... and 99 more ignored' "$W1"/'back\slash'
git config --file "$R/.git/config" core.hooksPath hooks
ws_mode codex hookpath
ws_as bypass "$W" start "$W1" "$S/p1.md" --name hk && ws_as bypass "$W" wait hk 0 --timeout 30
ws_t "the writer's own git runs no hooks" sh -c '[ "$0" = 0 ] && [ ! -e "$1" ]' "$RC" "$S/calls/hook-ran"
ws_as bypass "$W" stop hk
git config --file "$R/.git/config" --unset core.hooksPath && rm -f "$W1/hooks/post-index-change" && rmdir "$W1/hooks"

# --- locks, names, busy, stop, a director's end -----------------------------------------------------------------------
ws_mode codex sleep
ws_as bypass "$W" start "$W2" "$S/p1.md" --name five
ws_t "a long turn: start exits 0" sh -c '[ "$0" = 0 ]' "$RC"
ws_as bypass "$W" send five "$S/p2.md"
ws_t "send while a turn runs exits 3" sh -c '[ "$0" = 3 ] && grep -q "wait first" "$1"' "$RC" "$S/e"
ws_as bypass "$W" wait five 0 --timeout 2
ws_t "wait on a busy writer exits 3 at the timeout" sh -c '[ "$0" = 3 ] && grep -qx WRITER_STATE=busy "$1"' "$RC" "$S/o"
ws_as bypass "$W" start "$W2" "$S/p1.md" --name six
ws_t "a second writer in a worktree with a live one is refused" sh -c '[ "$0" = 2 ] && grep -q "already has a live writer" "$1"' "$RC" "$S/e"
ws_as bypass "$W" start "$W3" "$S/p1.md" --name five
ws_t "a live writer's name from another worktree is refused" sh -c '[ "$0" = 2 ] && grep -q "live writer is named five" "$1"' "$RC" "$S/e"
(flock -x 9 && sleep 15) 9>> "$HOME/.cache/agent-writer/.locks/codex-five" &
sleep 0.5
ws_as bypass "$W" send five "$S/p2.md"
ws_t "send while another holds the lock exits 3" sh -c '[ "$0" = 3 ] && grep -q "holds the lock" "$1"' "$RC" "$S/e"
wait
ws_as bypass "$W" stop five
ws_t "stop ends the turn and the CLI it ran" sh -c '[ "$0" = 0 ] && ! pgrep -f "ws-stub-sleep-$1" > /dev/null' "$RC" "$$"
ws_as bypass "$W" wait five 0 --timeout 5
ws_t "the stopped turn's record says interrupted" sh -c '[ "$0" = 1 ] && grep -q "^turn 1: from=director status=interrupted " "$1"' "$RC" "$S/o"
ws_mode codex child
ws_as bypass "$W" start "$W2" "$S/p1.md" --name seven && ws_as bypass "$W" wait seven 0 --timeout 30
ws_t "a child that leads its own session is ended with the turn (marker sweep)" sh -c '[ "$0" = 0 ] && ! pgrep -f "ws-stub-sleep-$1" > /dev/null' "$RC" "$$"
ws_as bypass "$W" stop seven
ws_director gone codex --dangerously-bypass-approvals-and-sandbox
ws_mode codex sleep
ws_as gone env GEMINI_API_KEY=canary-gemini-key GEMINI_WORKER_ID=canary-worker-id CLAUDE_CODE_MESSAGING_TOKEN=canary-token \
  "$W" start "$W3" "$S/p1.md" --name eight
ws_t "a writer under a director that will end starts" sh -c '[ "$0" = 0 ]' "$RC"
ws_t "the turn's wrapper holds no Gemini key, worker id or messaging token" sh -c 'p=$(cut -d" " -f1 "$0/run") && [ -r "/proc/$p/environ" ] &&
  ! tr "\0" "\n" < "/proc/$p/environ" | grep -qE "^(GEMINI_API_KEY|GEMINI_WORKER_ID|CLAUDE_CODE_MESSAGING_TOKEN)="' "$HOME/.cache/agent-writer/codex-eight"
: > "$S/q-gone/quit"
for _ in $(seq 100); do kill -0 "$(cat "$S/d-gone.pid")" 2> /dev/null || break; sleep 0.1; done
for _ in $(seq 100); do [ -e "$HOME/.cache/agent-writer/codex-eight/turn-1.rec" ] && break; sleep 0.1; done
ws_t "the director's end ends the turn: interrupted, gone, no process left" sh -c 'grep -q "status=interrupted" "$0/turn-1.rec" &&
  grep -q "director is gone" "$0/gone" && ! pgrep -f "ws-stub-sleep-$1" > /dev/null' "$HOME/.cache/agent-writer/codex-eight" "$$"

# --- a rung-2 director, and workers as directors ----------------------------------------------------------------------
rm -f "$S/mode/codex"
git -C "$W2" checkout -q -- . && git -C "$W2" clean -qfd
ws_as afm "$W" start "$W2" "$S/p1.md" --name afm && ws_as afm "$W" wait afm 0 --timeout 30 && ws_as afm "$W" send afm "$S/p2.md" &&
  ws_as afm "$W" wait afm 1 --timeout 30
ws_t "a rung-2 director (--approve-for-me) on a host without Codex's sandbox starts a Codex writer and sends it a turn" sh -c '[ "$0" = 0 ] &&
  grep -q "^turn 2: from=director status=ok" "$1"' "$RC" "$S/o"
ws_as afm "$W" stop afm
# A crew worker started without permission checks: CREW_WORKER and its grant in its own environment, as crew sets them.
CREW_WORKER=1 AGENT_MAY_START=gemini,writer-codex ws_director cw claude --dangerously-skip-permissions
CREW_WORKER=1 AGENT_MAY_START=writer-claude ws_director cwc claude --dangerously-skip-permissions
CREW_WORKER=1 AGENT_MAY_START=writer-codex ws_director cwa codex --approve-for-me
ws_as cw "$W" start "$W2" "$S/p1.md" --name sub && ws_as cw "$W" wait sub 0 --timeout 30
N=$(cat "$S/calls/n")
ws_t "sub-writer: a worker granted writer-codex gets a turn through the wrapper, and no worker variable reaches the wrapper or the CLI" sh -c '[ "$0" = 0 ] &&
  grep -q "^turn 1: from=director status=ok" "$1" && grep -qx "CLAUDE_PID=$4" "$3" &&
  ! grep -qE "^(CREW_WORKER|GEMINI_WORKER|AGENT_MAY_START|CLAUDE_CODE_MESSAGING_TOKEN)=" "$2" &&
  ! grep -qxE "CREW_WORKER|GEMINI_WORKER|AGENT_MAY_START|CLAUDE_CODE_MESSAGING_TOKEN" "$3"' "$RC" "$S/o" "$S/calls/codex-$N.env" "$S/calls/codex-$N.penv" "$(cat "$S/d-cw.pid")"
SD="$HOME/.cache/agent-writer/codex-sub"
cp "$S/p2.md" "$SD/turn-2.prompt"
ws_as cw env CREW_WORKER=1 "$W" _turn "$SD" 2 "$(sed -n 's/^marker=//p' "$SD/meta" | head -n 1)"
ws_t "sub-writer: _turn called under a worker with the writer's own state is refused, and no CLI starts" sh -c '[ "$0" = 2 ] &&
  grep -q "_turn runs only from start or send (CREW_WORKER is set)" "$1" && [ "$(cat "$2")" = "$3" ]' "$RC" "$S/e" "$S/calls/n" "$N"
rm -f "$SD/turn-2.prompt"
ws_as cw "$W" stop sub --force
ws_t "sub-writer: stop --force under a worker is refused" sh -c '[ "$0" = 2 ] && grep -q "force is the owner" "$1"' "$RC" "$S/e"
ws_as cw "$W" stop sub
ws_t "sub-writer: the worker stops its own writer" sh -c '[ "$0" = 0 ] && grep -qx "stopped codex-sub" "$1"' "$RC" "$S/o"
ws_as cw "$C" start "$W2" "$S/p1.md" --name subc
ws_t "sub-writer: a Claude writer is refused to a worker granted only writer-codex" sh -c '[ "$0" = 2 ] &&
  grep -q "starts only what its grant names (AGENT_MAY_START: gemini,writer-codex), not writer-claude" "$1"' "$RC" "$S/e"
ws_as cwc "$W" start "$W2" "$S/p1.md" --name subx
ws_t "sub-writer: a Codex writer is refused to a worker granted only writer-claude" sh -c '[ "$0" = 2 ] && grep -q "not writer-codex" "$1"' "$RC" "$S/e"
ws_as cwa "$W" start "$W2" "$S/p1.md" --name suba
ws_t "sub-writer: a worker at rung 2 is refused, grant or not" sh -c '[ "$0" = 2 ] && grep -q "they prove rung 2" "$1"' "$RC" "$S/e"

# --- start's exit 4 ---------------------------------------------------------------------------------------------------
ws_mode codex nothread
ws_as bypass "$W" start "$W3" "$S/p1.md" --name nine
ws_t "a first turn that records no session: exit 4, its state moved aside" sh -c '[ "$0" = 4 ] && [ ! -e "$1/codex-nine" ] &&
  ls -d "$1"/codex-nine.* > /dev/null' "$RC" "$HOME/.cache/agent-writer"

# --- the Claude writer ------------------------------------------------------------------------------------------------
ws_director cplain claude
ws_director cedit claude --permission-mode acceptEdits
git -C "$W3" checkout -q -- . && git -C "$W3" clean -qfd
rm -f "$S/calls/n"
ws_as cplain "$C" start "$W3" "$S/p1.md" --name c1
ws_t "claude: a director proving only rung 0 is refused" sh -c '[ "$0" = 2 ] && grep -q "prove rung 0" "$1" && [ ! -e "$2" ]' "$RC" "$S/e" "$S/calls/cn"
ws_mode claude write
ws_as cedit env CODEX_HOME="$S/codexhome" CLAUDE_ACCOUNTS_ROOT=ca "$C" start "$W3" "$S/p1.md" --name c1
ws_t "claude: an acceptEdits director starts a rung-1 writer" sh -c '[ "$0" = 0 ] && grep -qx WRITER_RUNG=1 "$1" && grep -qx WRITER_FAMILY=claude "$1"' "$RC" "$S/o"
ws_as cedit "$C" wait c1 0 --timeout 30
ws_t "claude: turn 1's line counts every token and no denial; hello.txt changed; the answer" sh -c '[ "$0" = 0 ] &&
  grep -q "^turn 1: from=director status=ok tokens=10 denied=0 changed=1 head=same gitconfig=same$" "$1" && grep -qx "| claude answer" "$1"' "$RC" "$S/o"
ws_t "claude: edit tools only, edits accepted, nothing else asked, the owner's setup dropped, the session given, on key k1" sh -c '
  a="$0/claude-1.argv"
  for f in -p --safe-mode --restricted --strict-mcp-config --verbose; do grep -qxF -- "$f" "$a" || exit 1; done
  [ "$(grep -A1 -xF -- --tools "$a" | tail -n 1)" = Read,Grep,Glob,Edit,Write ] && [ "$(grep -A1 -xF -- --permission-mode "$a" | tail -n 1)" = acceptEdits ] &&
  [ "$(grep -A1 -xF -- --permission-prompts "$a" | tail -n 1)" = none ] && grep -A1 -xF -- --session-id "$a" | tail -n 1 | grep -qE "^[0-9a-f-]{36}$" &&
  [ "$(cat "$0/claude-usage.resolve")" = best ] && [ "$(cat "$0/claude-usage.run")" = =k1 ] && [ "$(cat "$0/claude-1.cwd")" = "$1" ]' "$S/calls" "$W3"
ws_t "claude: no Codex variable, the roster root made absolute, the writer marks" sh -c 'e="$0/claude-1.env"
  ! grep -q "^CODEX_" "$e" && grep -qx "CLAUDE_ACCOUNTS_ROOT=$1/ca" "$e" && grep -qE "^AGENT_WRITER_ID=claude-c1\.[0-9a-f]{32}$" "$e"' "$S/calls" "$S"
ws_mode claude deny
ws_as cedit "$C" send c1 "$S/p2.md" && ws_as cedit "$C" wait c1 1 --timeout 30
ws_t "claude: turn 2 resumes the session, and refused tool calls count as denied" sh -c '[ "$0" = 0 ] && grep -q "^turn 2: .* denied=2 " "$1" &&
  [ "$(grep -A1 -xF -- --resume "$2/claude-2.argv" | tail -n 1)" = "$(grep -A1 -xF -- --session-id "$2/claude-1.argv" | tail -n 1)" ]' "$RC" "$S/o" "$S/calls"
ws_as cedit "$C" stop c1
ws_t "claude: stop" sh -c '[ "$0" = 0 ]' "$RC"
ws_as cplain "$W" start "$W3" "$S/p1.md" --name c2
ws_t "codex from a plain Claude director: refused, rung 0" sh -c '[ "$0" = 2 ] && grep -q "prove rung 0" "$1"' "$RC" "$S/e"

# --- a Gemini worker's agy as the director ---------------------------------------------------------------------------
# As the engine starts agy: exec'd from a descriptor without permission checks, granted both writers, with the
# subscription home as HOME, the key and the marker set, and this repository's shims leading PATH. The writer takes back
# the home above it, where the sandbox file sits, and drops the shims, so the stub CLIs answer.
GA="$HOME/.gemini-accounts/sub"
GEMINI_WORKER=1 CREW_WORKER=1 GEMINI_WORKER_ID=ga.canary-worker-id AGENT_MAY_START=writer-codex,writer-claude HOME="$GA" \
  GEMINI_API_KEY=canary-gemini-key PATH="$ROOT/skills/gemini/shims:$PATH" ws_director ga agyfd --dangerously-skip-permissions
git -C "$W2" checkout -q -- . && git -C "$W2" clean -qfd
rm -f "$S/mode/codex" "$S/mode/claude"
ws_as ga "$W" start "$W2" "$S/p1.md" --name ga && ws_as ga "$W" wait ga 0 --timeout 30
N=$(cat "$S/calls/n")
ws_t "gemini parent: its agy gets a Codex writer's turn from the stub CLI, in the home above the subscription home, with no key or worker id" \
  sh -c '[ "$0" = 0 ] && grep -q "^turn 1: from=director status=ok" "$1" && grep -qx "HOME=$3" "$2/codex-$4.env" && [ -d "$3/.cache/agent-writer/codex-ga" ] &&
    [ ! -e "$5" ] && ! grep -qE "^(GEMINI_API_KEY|GEMINI_WORKER_ID)=|canary-" "$2/codex-$4.env" && ! grep -qxE "GEMINI_API_KEY|GEMINI_WORKER_ID" "$2/codex-$4.penv"' \
  "$RC" "$S/o" "$S/calls" "$HOME" "$N" "$GA"
ws_as ga "$W" stop ga
ws_t "gemini parent: its agy stops its own Codex writer" sh -c '[ "$0" = 0 ] && grep -qx "stopped codex-ga" "$1"' "$RC" "$S/o"
M=$(($(cat "$S/calls/cn") + 1))
ws_as ga "$C" start "$W2" "$S/p1.md" --name gc && ws_as ga "$C" wait gc 0 --timeout 30
ws_t "gemini parent: its agy gets a Claude writer's turn through claude-usage, in the home above, with no key or worker id" \
  sh -c '[ "$0" = 0 ] && grep -q "^turn 1: from=director status=ok" "$1" && grep -qx "HOME=$3" "$2/claude-$4.env" &&
    ! grep -qE "^(GEMINI_API_KEY|GEMINI_WORKER_ID)=|canary-" "$2/claude-$4.env"' "$RC" "$S/o" "$S/calls" "$HOME" "$M"
ws_as ga "$C" stop gc
ws_mode codex sleep
ws_as ga "$W" start "$W2" "$S/p1.md" --name gz
ws_t "gemini parent: a writer under an agy that will end starts" sh -c '[ "$0" = 0 ]' "$RC"
: > "$S/q-ga/quit"
for _ in $(seq 100); do kill -0 "$(cat "$S/d-ga.pid")" 2> /dev/null || break; sleep 0.1; done
for _ in $(seq 100); do [ -e "$HOME/.cache/agent-writer/codex-gz/turn-1.rec" ] && break; sleep 0.1; done
ws_t "gemini parent: its agy's end ends the turn, and no process is left" sh -c 'grep -q "status=interrupted" "$0/turn-1.rec" &&
  grep -q "director is gone" "$0/gone" && ! pgrep -f "ws-stub-sleep-$1" > /dev/null' "$HOME/.cache/agent-writer/codex-gz" "$$"
rm -f "$S/mode/codex"

((FAIL)) && exit 1
echo "ALL WRITER SMOKE TESTS PASSED"
