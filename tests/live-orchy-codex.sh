#!/usr/bin/env bash
# Live check for a Codex orchy lead: `orchy.sh launch --harness codex` starts one short real `codex exec` lead on the
# Codex account codex-usage ranks best, in a scratch capacity root, home, repository and origin under ~/.cache. Spends
# real tokens, so it runs only with ORCHY_CODEX_LIVE=spend, from a Claude Code session (the seat records it). It proves
# the lead is seen alive, reports its thread, reads a `say` note through `inbox`, makes a signed commit and pushes it,
# writes its report marker, and that `stop` ends it. One line per check (ok, FAIL or note), then LIVE_DONE.
set -uo pipefail
[[ ${ORCHY_CODEX_LIVE:-} == spend ]] || { echo "skip  set ORCHY_CODEX_LIVE=spend: this starts a real Codex lead"; exit 0; }
HERE=$(cd "$(dirname "$0")/.." && pwd -P); K="$HERE/skills/start-orchy"; ORCHY="$K/scripts/orchy.sh"
export PATH="$HERE/bin:$PATH"   # this checkout's codex-usage beside its orchy.sh: the code under test, not the installed one
mkdir -p "$HOME/.cache" && S=$(mktemp -d "$HOME/.cache/live-orchy-codex.XXXXXX") || { echo "FAIL  a scratch dir"; exit 1; }
FAIL=0 pid=
lo_end() {
  [ -z "$pid" ] || "$ORCHY" stop live-a1 > /dev/null 2>&1
  if [[ ${ORCHY_CODEX_LIVE_KEEP:-} == 1 ]]; then echo "note  scratch kept: $S"; else rm -rf "${S:?}"; fi
}
trap lo_end EXIT
lo_t() { local label=$1; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
export ORCHY_CAPACITY_ROOT="$S/cap" ORCHY_HOME="$S/cap/home" ORCHY_REPO=example/live ORCHY_ASKS_DIR="$S/asks" ORCHY_ACCOUNTS="$S/accounts.json"
H=$ORCHY_HOME; W="$S/repo/.claude/worktrees/live"
{ git init -q --bare "$S/origin.git" && git init -q -b main "$S/repo" && git -C "$S/repo" remote add origin "$S/origin.git" &&
  echo live > "$S/repo/README.md" && git -C "$S/repo" add README.md &&
  git -C "$S/repo" -c user.name=live -c user.email=live@example.invalid -c commit.gpgsign=false commit -qm init &&
  git -C "$S/repo" push -q origin main && git -C "$S/repo" worktree add -q -b worktree-live "$W"; } > /dev/null 2>&1 || { echo "FAIL  the scratch repository"; exit 1; }
cd "$S/repo" || exit 1
mkdir -p "$H/prompts" "$H/briefs" && echo '{"schema": "orchy.accounts/1"}' > "$ORCHY_ACCOUNTS"
jq '.trunk = "main" | .leads.codex = {permission_mode: "auto", model: "gpt-6.2-sol", effort: "low"}' "$K/examples/orchy.example.json" > "$H/orchy.json"
cp "$K/examples/local.example.json" "$H/local.json"
"$ORCHY" lock > /dev/null || { echo "FAIL  the seat"; exit 1; }
"$ORCHY" render --keep KEY,WORKTREE,LANE,BRANCH codex-lead.md CODEX_LEAD_MODEL=gpt-6.2-sol CLAUDE_MODEL=opus > "$H/briefs/_codex.md" || { echo "FAIL  render"; exit 1; }
# The addendum names the installed orchy.sh; point it at this checkout's, so the check runs the code under test.
sed -i "s|~/.agents/skills/start-orchy/scripts/orchy.sh|$ORCHY|g" "$H/briefs/_codex.md"
grep -qF "$ORCHY inbox <KEY>" "$H/briefs/_codex.md" || { echo "FAIL  the addendum's inbox command"; exit 1; }
cat > "$H/prompts/live-a1.md" <<EOF
You are a subagent. Don't run memo.

Your KEY is live-a1, your LANE is live, your WORKTREE is $W, your BRANCH is worktree-live. This is a short live check; skip the common brief and blueprint.
1. Run the addendum's inbox command for your KEY and keep the file name its note gives you.
2. In the worktree, write that file with the single line hi, commit it (subject: chore: live check), and push the branch: git -C $W push -q origin worktree-live.
3. Write $H/reports/live-a1.md with exactly these lines: LEAD_DONE, then HEAD and the commit's full sha.
EOF
codex-usage refresh > /dev/null 2>&1
"$ORCHY" launch --harness codex live-a1 live auto > "$S/launch.out" 2>&1; lo_t "launch --harness codex starts a lead" grep -q 'launched on' "$S/launch.out"
read -r pid _ _ _ _ _ _ _ hn _ < "$H/leads/live-a1.started" 2> /dev/null
echo "note  the recorded lead runs: $(ps -o comm= -p "${pid:-0}" 2> /dev/null)"
"$ORCHY" say live-a1 "Name the file note-was-read.txt." > /dev/null 2>&1
lo_t "snapshot shows the lead alive" sh -c '"$0" snapshot 2>/dev/null | grep -q "^alive live-a1 "' "$ORCHY"
lo_t "the lead runs codex under the allowlist: no CLAUDE_PID, its ORCHY_LEAD set" sh -c 'tr "\0" "\n" < /proc/$0/environ | grep -qx ORCHY_LEAD=live-a1 &&
  ! tr "\0" "\n" < /proc/$0/environ | grep -q "^CLAUDE_PID="' "$pid"
for _ in $(seq 1 60); do t=$("$ORCHY" session-id live-a1); [ -n "$t" ] && break; sleep 2; done
lo_t "session-id prints the lead's thread" test -n "$t"
for _ in $(seq 1 280); do grep -qx LEAD_DONE "$H/reports/live-a1.md" 2> /dev/null && break; sleep 2; done
lo_t "the lead wrote LEAD_DONE" grep -qx LEAD_DONE "$H/reports/live-a1.md"
lo_t "the note reached it through inbox: its commit adds note-was-read.txt" sh -c 'git -C "$0" fetch -q origin worktree-live &&
  git -C "$0" show --name-only --format= FETCH_HEAD | grep -qx note-was-read.txt' "$S/repo"
lo_t "inbox delivered the note: the cursor reached the end of the inbox" sh -c 'test "$(cat "$0.cursor")" = "$(stat -c %s "$0.jsonl")"' "$H/inbox/live-a1"
echo "note  the pushed commit's signature: $(git -C "$S/repo" log -1 --format=%G? FETCH_HEAD 2> /dev/null)"
for _ in $(seq 1 45); do kill -0 "$pid" 2> /dev/null || break; sleep 2; done
kill -0 "$pid" 2> /dev/null && echo "note  the lead was still running 90 s after its report; stopping it"
"$ORCHY" stop live-a1 > /dev/null 2>&1; sleep 2
lo_t "the lead is gone after its report or stop" sh -c '! kill -0 "$0" 2>/dev/null' "${pid:-0}"; pid=
echo "note  harness=${hn:-?} tokens: $(jq -rR 'fromjson? // empty | objects | select(.type == "turn.completed") | .usage | "\(.input_tokens) in (\(.cached_input_tokens) cached), \(.output_tokens) out"' "$H/leads/live-a1.log" | paste -sd';' -)"
echo LIVE_DONE
exit "$FAIL"
