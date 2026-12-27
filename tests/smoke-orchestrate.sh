#!/usr/bin/env bash
# Smoke test for skills/orchestrate/scripts/lead.sh: a mock claude-usage plays the leads, a fake HOME holds their
# records, and fake Claude Code sessions (tests/fixtures/fake-director.sh) direct. No account, login or live home.
# shellcheck disable=SC2016 # literal $… in bash -c bodies
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[ -r /proc/$$/stat ] || { echo "skip  lead.sh is Linux only"; exit 0; }
S="$(cd "$(mktemp -d)" && pwd -P)"
# Only this run's leads hold its scratch path in their environment, whatever has their pids now.
so_clean() {
  local p
  for p in $(cat "$S"/mock/*.pid "$S"/mock/*.child 2> /dev/null); do grep -qzxF "MOCK=$S/mock" "/proc/$p/environ" 2> /dev/null && kill -9 "$p"; done
  rm -rf "$S"
}
trap so_clean EXIT
unset ORCHESTRATE_LEAD ORCHESTRATE_HOME CREW_WORKER GEMINI_WORKER AGENT_WRITER AGENT_CONSULT CLAUDE_CONFIG_DIR
export HOME="$S/home" PATH="$S/bin:$PATH" MOCK="$S/mock" FD_DIR="$S/fd"
export CLAUDE_CODE_MESSAGING_SOCKET="$S/director.sock" CLAUDE_CODE_MESSAGING_TOKEN=director-secret CLAUDE_CODE_SESSION_ID=director-session CLAUDECODE=1
mkdir -p "$HOME" "$S/bin" "$MOCK" "$FD_DIR" "$S/repo" "$S/tree"
git -C "$S/repo" init -q && git -C "$S/repo" remote add origin git@example.test:some-owner/some.repo.git
# shellcheck source=fixtures/fake-director.sh
. "$ROOT/tests/fixtures/fake-director.sh"
fd_init || { echo "FAIL  fake director"; exit 1; }

# A lead obeys its prompt: "report" writes report.md and answers, "error" answers with an error, "die" leaves half a
# line and exits ("die early" as its first output), "hang" starts a child in a session of its own, then hangs. "cost N"
# is the session's running total.
cat > "$S/bin/claude-usage" << 'MOCKED'
#!/usr/bin/env bash
if [ "$1" = resolve ]; then
  case $2 in other) echo acct-b ;; =*) echo "${2#=}" ;; acct-*) echo "$2" ;; *) echo "no account: $2" >&2; exit 1 ;; esac
  exit
fi
[ "$1" = run ] || exit 9
prompt=$(cat); n=$(ls "$MOCK" | grep -c '\.args$')
printf '%s\n' "$@" > "$MOCK/$n.args"; { compgen -e; env | grep -E '^(ORCHESTRATE_LEAD|CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS)='; } > "$MOCK/$n.env"; pwd > "$MOCK/$n.cwd"; printf '%s' "$prompt" > "$MOCK/$n.prompt"; echo $$ > "$MOCK/$n.pid"
while [ $# -gt 0 ]; do case $1 in --session-id | --resume) sid=$2 ;; --add-dir) out=$2 ;; esac; shift; done
cost=$(sed -n 's/^cost //p' <<< "$prompt")
result() { printf '{"is_error":%s,"result":"%s","session_id":"%s","total_cost_usd":%s,"type":"result"}\n' "$1" "$2" "$sid" "${cost:-1}"; }
case $prompt in
  *"exit at once"*) echo "mock: not signed in" >&2; exit 1 ;;
  *"die early"*) printf '{"type":"system","sub'; sleep 1; echo "mock: killed early" >&2; exit 1 ;;
esac
printf '{"type":"system","subtype":"init","session_id":"%s"}\n' "$sid"
echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"bun test slow"}}]}}'
case $prompt in
  *report*) sleep 1; echo "12:00Z tests written" > "$out/progress.md"; echo "STATUS done" > "$out/report.md"; result false "all done" ;;
  *error*) sleep 1; result true "You have hit your limit" ;;
  *die*) sleep 1; printf '{"type":"assistant","mess'; echo "mock: killed" >&2; exit 1 ;;
  *hang*) setsid sleep 300 & echo $! > "$MOCK/$n.child"; sleep 300 ;;
esac
MOCKED
chmod +x "$S/bin/claude-usage"

LEAD="$ROOT/skills/orchestrate/scripts/lead.sh"
H="$HOME/.cache/orchestrate/some-owner-some.repo"
FAILED=0
so_ok() { local label=$1; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; sed 's/^/      /' "$S/o.out" "$S/o.err" 2> /dev/null; FAILED=1; fi; }
# so_as "<claude's flags>" <command>...: runs it from the repository under a fake session started with those flags.
so_as() { local flags=$1; shift; (cd "$S/repo" && fd_run claude "$S/o" $flags -- "$@"); }
# so_refused <label> <words of the refusal> "<flags>" <command>...: it must fail, say why, and start no lead.
so_refused() {
  local label=$1 why=$2 before after rc; shift 2
  before=$(ls "$MOCK"); so_as "$@"; rc=$?; after=$(ls "$MOCK")
  so_ok "refused: $label" bash -c '[ "$1" -ne 0 ] && grep -qF -- "$2" "$3" && [ "$4" = "$5" ]' _ "$rc" "$why" "$S/o.err" "$before" "$after"
}
# A zombie, which kill -0 still finds, is gone too.
so_gone() { ! grep -qs '^State:.[^Z]' "/proc/$1/status"; }
so_prompt() { printf '%s\n' "$2" > "$S/$1.md"; echo "$S/$1.md"; }
BYPASS=--dangerously-skip-permissions
R=$(so_prompt report $'report\nheron-4417\ncost 1.5'); HANG=$(so_prompt hang hang)

# --- start ---
so_as "$BYPASS" "$LEAD" start one best "$S/tree" "$R"
so_ok "start: returns at once, with the best account other than this session's" grep -q '^one: running on acct-b, pid [0-9]*, session ' "$S/o.out"
so_ok "start: the prompt goes in on stdin, with the memo line, and never in argv" bash -c 'head -1 "$0/0.prompt" | grep -qx "You are a subagent. Don.t run memo." && grep -qx heron-4417 "$0/0.prompt" && ! grep -q heron "$0/0.args"' "$MOCK"
so_ok "start: runs in its folder, with the default model and full permissions" bash -c 'grep -qx "$1" "$0/0.cwd" && grep -A1 -x -- --model "$0/0.args" | grep -qx opus && grep -qx -- --dangerously-skip-permissions "$0/0.args"' "$MOCK" "$S/tree"
so_ok "start: the director's session and messaging stay behind, and the lead is marked" bash -c '! grep -qE "^(CLAUDECODE|CLAUDE_PID|CLAUDE_CODE_SESSION_ID|CLAUDE_CODE_MESSAGING_.*)$" "$0/0.env" && grep -qx ORCHESTRATE_LEAD=one "$0/0.env" && grep -qx CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0 "$0/0.env"' "$MOCK"
so_as "$BYPASS" "$LEAD" start two acct-c "$S/tree" "$HANG" --model haiku
so_ok "start: on the account and model named" bash -c 'grep -qx =acct-c "$0/1.args" && grep -A1 -x -- --model "$0/1.args" | grep -qx haiku' "$MOCK"

# --- wait and status ---
so_as "" "$LEAD" wait
so_ok "wait: returns when one lead ends, with its last words and its report, and names the rest" bash -c 'grep -q "^== one: ended, saying: all done" "$0" && grep -qx "STATUS done" "$0" && grep -q "still running, wait again: two" "$0"' "$S/o.out"
so_as "$BYPASS" "$LEAD" status
so_ok "status: the home, then what a finished lead cost and a running one does not know yet" bash -c 'grep -qx "home: $1" "$0" && grep -qE "^one +ended +0m +acct-b +1.5 +12:00Z tests written" "$0" && grep -qE "^two +running +0m +acct-c +- +-" "$0"' "$S/o.out" "$H"
cp "$S/o.out" "$S/quiet"
so_quiet() { (cd "$S/repo" && fd_run "$1" "$S/o" "${@:2}"); cat "$S/o.out" >> "$S/quiet"; }
so_quiet codex -- "$LEAD" status; so_quiet plain -- "$LEAD" status
so_quiet plainbg -- "$FD_DIR/claude" -c "$FD_CODE" "$BYPASS" -- "$LEAD" status
so_ok "status: no word on permissions in a session that has them, a terminal or Codex, or when the walk above it fails" bash -c '[ "$(grep -c "^home: " "$0")" -eq 4 ] && ! grep -q "full permissions" "$0"' "$S/quiet"
touch -d '20 minutes ago' "$H/leads/two/log"; so_as "--permission-mode auto" "$LEAD" status
so_ok "status: right under the home, a session without full permissions reads how to get them" bash -c 'sed -n 2p "$0" | grep "not started with full permissions" | grep -q "/exit, then run .clu resume-last.*clu --resume director-session"' "$S/o.out"
so_ok "status: a quiet lead shows its newest command" grep -qx "two is quiet; its newest command: bun test slow" "$S/o.out"
so_as "" "$LEAD" wait one; rc=$?
so_ok "wait: an ended lead is told once" test "$rc" -eq 1

# --- refusals ---
so_refused "a second lead on a running lane" "lead is running" "$BYPASS" "$LEAD" start two best "$S/tree" "$R"
so_refused "a lead starting a lead" "starts no lead (ORCHESTRATE_LEAD)" "$BYPASS" env ORCHESTRATE_LEAD=one "$LEAD" start x best "$S/tree" "$R"
so_refused "a crew worker starting a lead" "starts no lead (CREW_WORKER)" "$BYPASS" env CREW_WORKER=1 "$LEAD" start x best "$S/tree" "$R"
so_refused "a session in auto" "run 'clu resume-last'" "--permission-mode auto" "$LEAD" start x best "$S/tree" "$R"
so_refused "a session whose flags prove no mode" "run 'clu resume-last'" "" "$LEAD" start x best "$S/tree" "$R"
so_refused "a resume from a session without full permissions" "run 'clu resume-last'" "" "$LEAD" resume one "$R"
so_refused "a mode for the lead" "unknown option: --permission-mode" "$BYPASS" "$LEAD" start x best "$S/tree" "$R" --permission-mode auto
so_refused "a lane name that leaves the folder" "a lane is named with" "$BYPASS" "$LEAD" start ../x best "$S/tree" "$R"
so_refused "an unknown account" "no account for lane x" "$BYPASS" "$LEAD" start x nobody "$S/tree" "$R"
so_refused "a missing prompt" "no prompt in" "$BYPASS" "$LEAD" start x best "$S/tree" "$S/none.md"
so_refused "a resume of a lane that never ran" "no lead was ever started" "$BYPASS" "$LEAD" resume x "$R"
(cd "$S/repo" && fd_run codex "$S/o" --dangerously-bypass-approvals-and-sandbox -- "$LEAD" start x best "$S/tree" "$R"); rc=$?
so_ok "refused: a Codex session" bash -c '[ "$0" -ne 0 ] && grep -q "only a Claude Code session" "$1"' "$rc" "$S/o.err"
so_as "$BYPASS" "$LEAD" start gone best "$S/tree" "$(so_prompt gone "exit at once")"; rc=$?
so_ok "start: a lead that ends at once is a failure, with its error" bash -c '[ "$0" -ne 0 ] && grep -q "mock: not signed in" "$1"' "$rc" "$S/o.err"

# --- resume ---
sid=$(jq -r .session "$H/leads/one/lead.json")
so_as "$BYPASS" "$LEAD" resume one "$(so_prompt limit $'error\ncost 4')" acct-d
(cd "$S/repo" && "$LEAD" wait one > "$S/other.out" 2>&1) & so_as "" "$LEAD" wait one; wait "$!"
so_ok "wait: of two waits at once, one tells of the end" test "$(cat "$S/o.out" "$S/other.out" | grep -c '^== one: ')" -eq 1
[ -s "$S/other.out" ] && grep -q '^== one: ' "$S/other.out" && cp "$S/other.out" "$S/o.out"
so_ok "resume: the same session, model, folder and permissions, on another account" bash -c 'grep -qx =acct-d "$0/3.args" && grep -qx -- --dangerously-skip-permissions "$0/3.args" && grep -A1 -x -- --resume "$0/3.args" | grep -qx "$1" && grep -A1 -x -- --model "$0/3.args" | grep -qx opus && grep -qx "$2" "$0/3.cwd"' "$MOCK" "$sid" "$S/tree"
so_ok "wait: an error is one, and an earlier run's report is not this one's" bash -c 'grep -q "^== one: stopped by an error: You have hit your limit" "$0" && grep -q "no report in this run" "$0" && ! grep -q "STATUS done" "$0"' "$S/o.out"
so_ok "resume: an earlier report is set aside, not lost" bash -c 'grep -qx "STATUS done" "$0"/report-until-*.md && [ ! -e "$0/report.md" ]' "$H/leads/one"
yes '{"type":"user"}' | head -20000 >> "$H/leads/one/log"
so_as "$BYPASS" "$LEAD" resume one "$(so_prompt early "die early")"
so_ok "resume: a run cut in its first line does not pass for the one before it, however long the log" bash -c 'grep -q "^== one: died without a word: mock: killed early" "$0" && ! grep -q "hit your limit" "$0"' "$S/o.err"
so_as "$BYPASS" "$LEAD" resume one "$(so_prompt die die)"; so_as "" "$LEAD" wait one
so_ok "wait: a killed lead says so, with its last error" grep -q "^== one: died without a word: mock: killed" "$S/o.out"
so_as "$BYPASS" "$LEAD" start one best "$S/tree" "$R"; so_as "" "$LEAD" wait one; so_as "" "$LEAD" status --json
so_ok "status: each session's last total counts once, across a cut line" jq -e '.[] | select(.lane == "one") | .usd == 5.5 and .state == "ended"' "$S/o.out"

# --- stop ---
child=$(cat "$MOCK/1.child"); pid=$(cat "$MOCK/1.pid")
cp "$H/leads/two/lead.json" "$S/two.json"
jq '.start = "1"' "$S/two.json" > "$H/leads/two/lead.json"; so_as "$BYPASS" "$LEAD" stop two
so_ok "stop: a pid that now names another process is left alone" bash -c 'grep -q "not running" "$0" && kill -0 "$1"' "$S/o.out" "$pid"
cp "$S/two.json" "$H/leads/two/lead.json"; so_as "$BYPASS" "$LEAD" stop two
so_ok "stop: ends the lead" grep -q "^two: stopped" "$S/o.out"
so_ok "stop: its process is gone" so_gone "$pid"
so_ok "stop: so is a command in a session of its own" so_gone "$child"

mv "$S/tree" "$S/removed"; mv "$H/leads/two/seen" "$S/seen"; so_as "" "$LEAD" status
so_ok "status: an end not told yet stays in sight without its folder" grep -q "^two  *ended" "$S/o.out"
mv "$S/seen" "$H/leads/two/seen"; so_as "" "$LEAD" status; cp "$S/o.out" "$S/table"; so_as "" "$LEAD" status --json
so_ok "status: an ended lane whose folder is gone is only counted, and stays in --json" bash -c '! grep -qE "^(one|two) " "$0" && [ "$(tail -1 "$0")" = "$(jq length "$1") finished lanes not shown" ] && jq -e "map(select(.gone).lane) | contains([\"one\", \"two\"])" "$1"' "$S/table" "$S/o.out"
[ "$FAILED" -eq 0 ] && echo "all ok"
exit "$FAILED"
