#!/usr/bin/env bash
# Smoke for orchy's Codex lanes: launch and resume --harness codex, the Codex roster's headroom and caps, liveness,
# session ids, stop, limits, notes through `inbox`, the foreign review's rounds and the public-text ban, with mocked
# codex, codex-usage, claude-usage and gh against a throwaway repo and home.
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd); K="$HERE/skills/start-orchy"; ORCHY="$K/scripts/orchy.sh"
T=$(mktemp -d -t orchy-codex-XXXX); sess=
ox_stop_all() { local f; for f in "$ORCHY_HOME"/leads/*.started; do [ -f "$f" ] && "$ORCHY" stop "$(basename "$f" .started)" >/dev/null 2>&1; done; return 0; }
trap 'ox_stop_all || true; [ -z "$sess" ] || kill "$sess" 2>/dev/null || true; rm -rf "$T"' EXIT
ox_fail() { echo "FAIL: $*" >&2; exit 1; }; set -E; trap 'e=$?; [ "$BASHPID" != "$$" ] || echo "FAIL: line $LINENO exited $e: $BASH_COMMAND" >&2' ERR   # set -e alone exits silently
ox_wait() { for _ in $(seq 1 50); do [ -e "$1" ] && return 0; sleep 0.1; done; return 1; }   # ox_wait <file>
ox_env() { local p; read -r p _ < "$ORCHY_HOME/leads/$1.started"; ox_wait "$MOCK_DIR/cx.env.$p" || ox_fail "$1's mock never started"; echo "$MOCK_DIR/cx.env.$p"; }
export PATH="$HERE/tests/mocks/orchy:$PATH" MOCK_DIR="$T/mock" ORCHY_CAPACITY_ROOT="$T/cap" ORCHY_HOME="$T/cap/home" ORCHY_REPO=example/app \
  ORCHY_ASKS_DIR="$T/asks" ORCHY_GITLEAKS=fake-gitleaks ORCHY_ACCOUNTS="$T/accounts.json" HOME="$T/h" MOCK_LEAD_SECS=120 \
  CLAUDE_ACCOUNTS_ROOT="$T/claude-accounts" CODEX_ACCOUNTS_ROOT="$T/codex-accounts"
mkdir -p "$MOCK_DIR/hx" "$HOME/.agents" "$T/sess"; for n in codex node claude; do cp "$(command -v bash)" "$MOCK_DIR/hx/$n"; done; echo approve-for-me > "$HOME/.agents/codex-sandbox"; echo 120 > "$MOCK_DIR/cx.secs"
ln -s "$(command -v python3)" "$T/sess/claude"   # the orchestrator session the seat records: a process named claude
"$T/sess/claude" -c 'import time; time.sleep(3600)' & sess=$!; export CLAUDE_PID=$sess
# Claude roster: the orchestrator's acct-o and acct-a. Codex roster: cx-a fresh with no rolling window, cx-b credit-only
# (its week spent), cx-c with no weekly reading, cx-d read 3 h ago, cx-e fresh, cx-u whose rolling window is unread,
# cx-r and cx-s, the labels of directories cx-rdir and cx-sdir (under a root with a space), and acct-a, a name both
# rosters share.
# The lists carry the notes the real ones print after a directory.
mkdir -p "$MOCK_DIR/cu" "$MOCK_DIR/xu"; printf '%-14s %s\n' main "$T/slot" acct-o "$T/claude-accounts/acct-o  (active in ~/.claude)  (token, 296d left)" \
  acct-a "$T/claude-accounts/acct-a  (token, 296d left)" > "$MOCK_DIR/cu/list.txt"
echo acct-o > "$MOCK_DIR/cu/current.txt"
for a in acct-o acct-a; do jq -nc --arg a "$a" --argjson now "$(date +%s)" '{account: $a, week_left_pct: 90, week_resets_at: ($now + 360000),
  session_left_pct: 80, session_resets_at: ($now + 3600), observed_at: ($now - 60), note: ""}'; done | jq -s . > "$MOCK_DIR/cu/rows.json"
xrow() { # xrow <name> <week %|null> [<rolling %|null> [<seconds since the reading>]]
  jq -nc --arg a "$1" --argjson w "$2" --argjson r "${3:-null}" --argjson ago "${4:-60}" --argjson now "$(date +%s)" '{account: $a, active: false,
    plan: "pro", week_left_pct: $w, week_resets_at: ($now + 86400), rolling_left_pct: $r, rolling_resets_at: (if $r == null then null else $now + 7200 end),
    credits: 50, unlimited: false, seen_at: ($now - $ago), note: "", rolling_window: (if $r == null then "none" else "read" end)}'; }
printf '%-14s %s\n' main "$HOME/.codex" > "$MOCK_DIR/xu/list.txt"
for a in cx-a cx-b cx-c cx-d cx-e cx-u acct-a; do printf '%-14s %s\n' "$a" "$T/codex-accounts/$a" >> "$MOCK_DIR/xu/list.txt"; mkdir -p "$MOCK_DIR/xu/homes/$a"; done
sed -i "s#/cx-a\$#/cx-a  (active in ~/.codex)#" "$MOCK_DIR/xu/list.txt"
printf '%-14s %s\n' cx-r "$T/codex-accounts/cx-rdir" cx-s "$T/codex accounts/cx-sdir  (active in ~/.codex)" >> "$MOCK_DIR/xu/list.txt"; mkdir -p "$MOCK_DIR/xu/homes/cx-rdir" "$MOCK_DIR/xu/homes/cx-sdir"
{ xrow cx-a 90; xrow cx-b 0; xrow cx-c null; xrow cx-d 90 null 10800; xrow cx-e 90 70; xrow cx-u 90 | jq -c '.rolling_window = "unread"'; xrow cx-r 90; xrow cx-s 90; xrow acct-a 90; } | jq -s . > "$MOCK_DIR/xu/rows.json"
ox_xset() { jq -c --arg a "$1" "(.[] | select(.account == \$a)) |= ($2)" "$MOCK_DIR/xu/rows.json" > "$T/rows" && cp "$T/rows" "$MOCK_DIR/xu/rows.json"; }
ox_ago() { touch -d "@$(( $(date +%s) - $2 ))" "$1"; }
ox_snap() { "$ORCHY" snapshot 2>/dev/null; }
echo '{"schema": "orchy.accounts/1"}' > "$ORCHY_ACCOUNTS"
git init -q --bare "$T/origin.git"; git init -q -b dev "$T/repo"; git -C "$T/repo" remote add origin "$T/origin.git"
(cd "$T/repo" && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m init && git push -q origin dev)
cd "$T/repo"; R=$(pwd -P)
mkdir -p "$ORCHY_HOME"; jq '.install="true"' "$K/examples/orchy.example.json" > "$ORCHY_HOME/orchy.json"; cp "$K/examples/local.example.json" "$ORCHY_HOME/local.json"
"$ORCHY" lock >/dev/null || ox_fail "lock"
mkdir -p "$ORCHY_HOME/prompts" "$ORCHY_HOME/briefs" .claude/worktrees/cl .claude/worktrees/c2 .claude/worktrees/x
for k in c-a1 c-a2 c-a3 c-a4 c-b1 c-l1 c-n1 c-q1 c-q2 c-q3 c-r1 c-z1 c-z2 c-z4 x-1 x-9; do printf 'You are a subagent. Do lane work %s.\n' "$k" > "$ORCHY_HOME/prompts/$k.md"; done
LM=$("$HERE/lib/models.sh" codex.lead.model) && LE=$("$HERE/lib/models.sh" codex.lead.effort) || ox_fail "read the model table"

# The addendum renders with the lane-bound tokens kept, and it, like the common brief, passes the text checks.
o=$("$ORCHY" launch --harness codex c-a1 cl cx-a 2>&1) && ox_fail "a Codex launch without briefs/_codex.md: $o"
grep -q 'no briefs/_codex.md' <<<"$o" || ox_fail "the missing addendum was not named: $o"
"$ORCHY" render --keep KEY,WORKTREE,LANE,BRANCH codex-lead.md CODEX_LEAD_MODEL="$LM" CLAUDE_MODEL=opus > "$ORCHY_HOME/briefs/_codex.md" || ox_fail "render codex-lead.md left a token"
for want in 'inbox <KEY>' 'CLAUDE: <converged' 'starts no Gemini worker' 'driver: codex'; do grep -qF "$want" "$ORCHY_HOME/briefs/_codex.md" || ox_fail "the addendum lacks: $want"; done
"$ORCHY" check-text "$ORCHY_HOME/briefs/_codex.md" >/dev/null && "$ORCHY" check-public --no-sensitive "$ORCHY_HOME/briefs/_codex.md" >/dev/null || ox_fail "the addendum fails the text checks"
cb=(REPO=example/app PRODUCT="the app" TRUNK=dev PLANS_DIR=plans ARCHIVE_DIR=plans/archive ORCHY_HOME="$ORCHY_HOME" CODEX_EFFORT=high CODEX_MODEL=gpt-6.2-sol LEAD_MODEL=opus
  LEAD_MODEL_NAME="Claude Opus 5.6" QUALITY_BAR=production GATES="lint, test" PROTECTED=main KNOWN_LIMIT_LABEL=known-limit DELEGATIONS="" NEVER_OPEN="" GEMINI_MODEL=off)
"$ORCHY" render --keep KEY,WORKTREE,LANE,BRANCH common-brief.md "${cb[@]}" > "$T/common.md" || ox_fail "render common-brief.md"
grep -qF "except a Codex lead" "$T/common.md" && "$ORCHY" check-text "$T/common.md" >/dev/null || ox_fail "the common brief lacks the inbox exception or fails check-text"

# Refusals before any spawn: the CLI floor, a .codex/ in the lane or the canonical root, a bad sandbox file, a failed
# home lookup; and the Codex roster's verdicts: spent, unknown and stale headroom refuse, never take a light lead.
o=$(MOCK_CODEX_VERSION=0.100.0 "$ORCHY" launch --harness codex c-a1 cl cx-a 2>&1) && ox_fail "an old CLI launched"; grep -q 'needs Codex CLI >=' <<<"$o" || ox_fail "old CLI: $o"
for dot in .claude/worktrees/cl/.codex .codex; do mkdir "$dot"; o=$("$ORCHY" launch --harness codex c-a1 cl cx-a 2>&1) && ox_fail "launched beside $dot"
  grep -q 'would configure Codex' <<<"$o" || ox_fail "$dot: $o"; rmdir "$dot"; done
echo nope > "$HOME/.agents/codex-sandbox"; o=$("$ORCHY" launch --harness codex c-a1 cl cx-a 2>&1) && ox_fail "launched with a bad sandbox file"
grep -q 'must contain exactly' <<<"$o" || ox_fail "sandbox file: $o"; echo approve-for-me > "$HOME/.agents/codex-sandbox"
o=$(MOCK_XU_FAIL=home "$ORCHY" launch --harness codex c-a1 cl cx-a 2>&1) && ox_fail "launched without a home"; grep -q 'no home for cx-a' <<<"$o" || ox_fail "home: $o"
for c in "cx-b:its week is spent" "cx-c:its week headroom is unknown" "cx-d:over 2 h old" "cx-u:its session headroom is unknown" "cx-z:not on the codex-usage roster"; do
  o=$("$ORCHY" launch --light --harness codex c-a1 cl "${c%%:*}" 2>&1) && ox_fail "${c%%:*} took a light lead"; grep -q "${c#*:}" <<<"$o" || ox_fail "${c%%:*}: $o"; done
[ ! -e "$MOCK_DIR/cx.log" ] || ox_fail "a refused launch spawned: $(cat "$MOCK_DIR/cx.log")"
o=$("$ORCHY" accounts --harness codex) || ox_fail "accounts --harness codex"
grep -q '^cx-a  heavy' <<<"$o" && grep -q '^cx-b  no' <<<"$o" && ! grep -q '^orchestrator:' <<<"$o" || ox_fail "accounts --harness codex: $o"
"$ORCHY" accounts --harness codex --json | jq -e 'any(.accounts[]; .key == "cx-sdir" and .label == "cx-s")' >/dev/null || ox_fail "a roster root with a space"
# a resume in a home with no lead records yet
"$ORCHY" resume x-1 x acct-a 99999999-9999-4999-8999-999999999999 >/dev/null 2>&1 || ox_fail "a Claude resume in a home with no lead records"; "$ORCHY" stop x-1 >/dev/null

# A launch: the command line, the allowlisted environment, the prompt, the record and the lock left behind.
export CLAUDE_CODE_OAUTH_TOKEN=canary-oauth GH_TOKEN=canary-gh OPENAI_API_KEY=canary-openai SSH_AUTH_SOCK="$T/agent.sock" CLAUDE_CODE_MESSAGING_SOCKET=canary-msg
# a codex planted in the checkout, reached by a relative entry, by its own path or through a link, never runs
mkdir -p "$R/bin"; printf '#!/bin/sh\ntouch %s/planted; exit 1\n' "$T" > "$R/bin/codex"; chmod +x "$R/bin/codex"; ln -s "$R/bin" "$T/rbin"
mkdir "$T/lbin"; ln -s "$R/bin/codex" "$T/lbin/codex"; o=$(PATH="$T/lbin:$PATH" "$ORCHY" launch --harness codex c-a1 cl cx-a 2>&1) && ox_fail "a codex linked into the checkout"
grep -q 'codex resolves into' <<<"$o" && [ ! -e "$T/planted" ] || ox_fail "linked codex: $o"
mkdir "$T/xbin" "$T/vbin"; cp "$(command -v codex)" "$T/xbin/codex-0.177.1"; ln -s "$T/xbin/codex-0.177.1" "$T/vbin/codex"
o=$(PATH="$T/vbin:$PATH" "$ORCHY" launch --harness codex c-a1 cl cx-a 2>&1) && ox_fail "a codex that resolves to another name ran unseen by liveness"; grep -q 'codex resolves to codex-0.177.1' <<<"$o" || ox_fail "renamed codex: $o"
PATH="bin:$R/bin:$T/rbin:$PATH" "$ORCHY" launch --harness codex c-a1 cl cx-a >/dev/null || ox_fail "codex launch"; [ ! -e "$T/planted" ] || ox_fail "the planted codex ran"
read -r lp _ la _ _ _ lg ll lh < "$ORCHY_HOME/leads/c-a1.started"; [ "$la $ll $lh" = "cx-a cl codex" ] && [ "$lp" = "$lg" ] || ox_fail "c-a1's record: $(cat "$ORCHY_HOME/leads/c-a1.started")"
e=$(ox_env c-a1); W="$R/.claude/worktrees/cl"
a=$(head -1 "$MOCK_DIR/cx.log"); for want in "exec --json --ignore-user-config --ignore-rules" "--disable hooks" "--disable apps" "-m $LM -c model_reasoning_effort=$LE" \
  "-C $W --approve-for-me --add-dir $ORCHY_HOME/reports --add-dir $ORCHY_HOME/scratch/cl -"; do grep -qF -- "$want" <<<"$a" || ox_fail "argv lacks $want: $a"; done
for want in "CODEX_HOME=$MOCK_DIR/xu/homes/cx-a" "ORCHY_LEAD=c-a1" "ORCHY_HOME=$ORCHY_HOME" "ORCHY_CAPACITY_ROOT=$T/cap" "ORCHY_REPO=example/app" "ORCHY_ROOT=$R" \
  "CLAUDE_ACCOUNTS_ROOT=$T/claude-accounts" "CODEX_ACCOUNTS_ROOT=$T/codex-accounts"; do grep -qxF "$want" "$e" || ox_fail "the lead's environment lacks $want"; done
! grep -qE '^(CLAUDE_PID|CLAUDE_CODE_[A-Z_]+|ORCHY_ASKS_DIR|SSH_AUTH_SOCK|GH_TOKEN|OPENAI_API_KEY)=|canary' "$e" || ox_fail "the lead inherited: $(grep -E 'CLAUDE_PID|CLAUDE_CODE|ASKS|SSH_AUTH|TOKEN|OPENAI|canary' "$e")"
lpath=$(sed -n 's/^PATH=//p' "$e"); IFS=: read -ra ps <<<"$lpath"; for x in "${ps[@]}"; do [[ $x == /* && $x != "$R"* && $x != "$T/rbin" ]] || ox_fail "the lead's PATH holds $x"; done
pf="$MOCK_DIR/cx.prompt.$lp"; [ "$(head -1 "$pf")" = "You are a subagent. Don't run memo." ] && grep -q '^\[Host note' "$pf" && grep -qF 'inbox <KEY>' "$pf" \
  && [ "$(tail -1 "$pf")" = 'You are a subagent. Do lane work c-a1.' ] || ox_fail "the prompt: $(head -c 400 "$pf")"
for x in /proc/"$lp"/fd/*; do readlink "$x"; done 2>/dev/null | grep -q 'spawn.lock' && ox_fail "the lead holds the spawn lock"
grep -q '^alive c-a1 cx-a heavy' <<<"$("$ORCHY" snapshot 2>/dev/null)" || ox_fail "snapshot does not show c-a1 alive"
grep -q refresh "$MOCK_DIR/xrefresh.log" || ox_fail "snapshot did not refresh the Codex readings while a Codex lead runs"
S1=$(printf '%08x-1111-4111-8111-111111111111' "$lp"); [ "$("$ORCHY" session-id c-a1)" = "$S1" ] || ox_fail "session-id c-a1"

# Caps per family: a Claude lead on acct-a and two Codex leads on acct-a's Codex namesake share nothing; the account's
# third heavy Codex lead, and auto with every Codex account at its cap, are refused.
"$ORCHY" launch x-1 x acct-a >/dev/null || ox_fail "the Claude lead on acct-a"
"$ORCHY" launch --harness codex c-a2 c2 acct-a >/dev/null && "$ORCHY" launch --harness codex c-a3 c2 acct-a >/dev/null || ox_fail "Codex leads beside a Claude lead of the same name"
o=$("$ORCHY" launch --harness codex c-a4 c2 acct-a 2>&1) && ox_fail "a third heavy Codex lead"; grep -q 'cap 2' <<<"$o" || ox_fail "cap: $o"
"$ORCHY" launch --harness codex c-b1 c2 cx-a >/dev/null || ox_fail "cx-a's second lead"
"$ORCHY" launch --harness codex c-l1 c2 cx-e >/dev/null && "$ORCHY" launch --harness codex c-a4 c2 cx-e >/dev/null || ox_fail "cx-e's two leads"
ox_xset cx-r '.week_left_pct = 0'; ox_xset cx-s '.week_left_pct = 0'; o=$("$ORCHY" launch --harness codex x-9 c2 auto 2>&1) && ox_fail "auto past every cap"
grep -q 'already runs 2' <<<"$o" || ox_fail "auto: $o"; ox_xset cx-r '.week_left_pct = 90'; ox_xset cx-s '.week_left_pct = 90'
for k in c-a2 c-a3 c-b1 c-a4 c-l1 x-1; do "$ORCHY" stop "$k" >/dev/null; done

# Stop ends the lead and its session-leader child; resume keeps the harness and the account, pins the permission
# flags and roots before `resume`, and does not need a Claude headroom snapshot.
gc=$(cat "$MOCK_DIR/cgc.$lp"); "$ORCHY" stop c-a1 | grep -q 'stopped' || ox_fail "stop c-a1"; sleep 1
! kill -0 "$lp" 2>/dev/null && ! kill -0 "$gc" 2>/dev/null || ox_fail "stop left c-a1's tree alive"
o=$("$ORCHY" resume c-a1 cl cx-e "$S1" 2>&1) && ox_fail "a Codex resume on another account"; grep -q "lives under cx-a's home" <<<"$o" || ox_fail "account: $o"
o=$("$ORCHY" resume --harness claude c-a1 cl cx-a "$S1" 2>&1) && ox_fail "a resume changed harness"; grep -q 'never changes harness' <<<"$o" || ox_fail "harness: $o"
o=$("$ORCHY" resume c-a1 cl cx-a 77777777-7777-4777-8777-777777777777 2>&1) && ox_fail "a Codex resume of a session no lead had"; grep -q 'no Codex lead of this home' <<<"$o" || ox_fail "unmatched: $o"
o=$("$ORCHY" resume c-a1 cl cx-a --dangerously-bypass-approvals-and-sandbox 2>&1) && ox_fail "a flag as the session id"; grep -q "thread's UUID" <<<"$o" || ox_fail "sid: $o"
echo 2 > "$MOCK_DIR/cx.secs"; echo 22222222-2222-4222-8222-222222222222 > "$MOCK_DIR/cx.thread"
mv "$MOCK_DIR/cu/rows.json" "$T/cu-rows"; "$ORCHY" resume c-a1 cl cx-a "$S1" >/dev/null || ox_fail "resume c-a1"
mv "$T/cu-rows" "$MOCK_DIR/cu/rows.json"; ox_env c-a1 >/dev/null
grep -qF -- "exec --approve-for-me --add-dir $ORCHY_HOME/reports --add-dir $ORCHY_HOME/scratch/cl resume $S1 --json --ignore-user-config" "$MOCK_DIR/cx.log" || ox_fail "resume argv: $(tail -1 "$MOCK_DIR/cx.log")"
[ "$("$ORCHY" session-id c-a1)" = 22222222-2222-4222-8222-222222222222 ] || ox_fail "session-id after the resume"
sleep 3; touch "$MOCK_DIR/cx.nothread"; "$ORCHY" resume c-a1 cl cx-a 22222222-2222-4222-8222-222222222222 >/dev/null || ox_fail "resume c-a1 again"; sleep 1
rm -f "$MOCK_DIR/cx.nothread" "$MOCK_DIR/cx.thread"; echo 120 > "$MOCK_DIR/cx.secs"
[ -z "$("$ORCHY" session-id c-a1)" ] || ox_fail "a resume that died before its thread printed the previous one"
echo 1 > "$MOCK_DIR/cx.secs"; "$ORCHY" resume c-a1 cl cx-a 22222222-2222-4222-8222-222222222222 >/dev/null || ox_fail "a resume that died before its thread left that thread unresumable"
ox_env c-a1 >/dev/null; sleep 2; echo 120 > "$MOCK_DIR/cx.secs"
S9=99999999-9999-4999-8999-999999999999; touch "$MOCK_DIR/cx.nothread"
o=$("$ORCHY" launch --harness codex c-z1 cl cx-a "$S9" 2>&1) || ox_fail "launch c-z1: $o"
for _ in $(seq 1 50); do grep -q '"turn.failed"' "$ORCHY_HOME/leads/c-z1.log" && break; sleep 0.1; done; rm -f "$MOCK_DIR/cx.nothread"
grep -q '"turn.failed"' "$ORCHY_HOME/leads/c-z1.log" && grep '^{"type":"orchy_invocation"' "$ORCHY_HOME/leads/c-z1.log" | tail -n 1 | jq -e 'has("session") | not' >/dev/null || ox_fail "c-z1's mock never failed, or its launch kept a session"
o=$("$ORCHY" resume --harness codex c-z2 cl cx-a "$S9" 2>&1) && ox_fail "a launch's stray session argument made a thread resumable"; grep -q 'no Codex lead of this home' <<<"$o" || ox_fail "stray: $o"
printf '999999 - cx-a 2026-01-01T00:00:00Z heavy prompts/c-z3.md - cl codex\n' > "$ORCHY_HOME/leads/c-z3.started"
printf '%s\n' '{"type":"orchy_invocation","key":"c-z3","lane":"other","cmd":"resume","account":"cx-a","harness":"codex","session":"'"$S9"'"}' > "$ORCHY_HOME/leads/c-z3.log"
o=$("$ORCHY" resume --harness codex c-z4 cl cx-a "$S9" 2>&1) && ox_fail "an invocation without its record lent a thread to the record's lane"; grep -q 'no Codex lead of this home' <<<"$o" || ox_fail "stale record: $o"
printf '%s\n' '{"type":"orchy_invocation","key":"c-z3","lane":"other","cmd":"launch","account":"cx-a","harness":"codex"}' '{"type":"thread.started","thread_id":"'"$S9"'"}' > "$ORCHY_HOME/leads/c-z3.log"
o=$("$ORCHY" resume --harness codex c-z4 cl cx-a "$S9" 2>&1) && ox_fail "a thread printed by another lane's run resumed in the record's lane"; grep -q 'no Codex lead of this home' <<<"$o" || ox_fail "stale thread: $o"
o=$("$ORCHY" resume c-z4 cl cx-a "$S9" 2>&1) && ox_fail "a Codex thread with a stale record resumed"; grep -q 'no Codex lead of this home' <<<"$o" && [ ! -e "$ORCHY_HOME/leads/c-z4.started" ] || ox_fail "a Codex thread went to Claude: $o"
S8=88888888-8888-4888-8888-888888888888; printf '%s\n' '{"type":"orchy_invocation","key":"c-z3","lane":"cl","cmd":"resume","account":"acct-a","harness":"claude","session":"'"$S8"'"}' > "$ORCHY_HOME/leads/c-z3.log"; o=$("$ORCHY" resume c-z4 cl cx-a "$S8" 2>&1) && ox_fail "a Claude session resumed on a Codex account"; grep -q 'not on the claude-usage roster' <<<"$o" || ox_fail "a Claude session beside a stale Codex record was taken for Codex's: $o"
sed -i 's/ codex$/ claude/' "$ORCHY_HOME/leads/c-z3.started"; printf '%s\n' '{"type":"orchy_invocation","key":"c-z3","lane":"cl","cmd":"launch","account":"cx-a","harness":"codex"}' '{"type":"thread.started","thread_id":"'"$S9"'"}' > "$ORCHY_HOME/leads/c-z3.log"; o=$("$ORCHY" resume c-z4 cl cx-a "$S9" 2>&1) && ox_fail "a Codex thread beside a stale Claude record resumed"; grep -q 'no Codex lead of this home' <<<"$o" || ox_fail "a Codex thread beside a stale Claude record went to Claude: $o"
rm -f "$ORCHY_HOME/leads/c-z3.started" "$ORCHY_HOME/leads/c-z3.log"
# a key's log says which run printed what: a Claude key's later run that printed nothing has no session, its earlier
# session stays Claude's after the key runs Codex, and a half-written invocation line (a full disk) is no invocation
Z=$ORCHY_HOME/leads/c-z4; S7=77777777-aaaa-4aaa-8aaa-777777777777; S6=66666666-bbbb-4bbb-8bbb-666666666666
ci='{"type":"orchy_invocation","key":"c-z4","lane":"cl","cmd":"launch","account":"acct-a","harness":"claude"}'; xi='{"type":"orchy_invocation","key":"c-z4","lane":"cl","cmd":"launch","account":"cx-a","harness":"codex"}'
printf '999999 - acct-a 2026-01-01T00:00:00Z heavy prompts/c-z4.md - cl claude\n' > "$Z.started"; printf '%s\n' "$ci" '{"type":"system","session_id":"'"$S7"'"}' "$ci" > "$Z.log"
[ -z "$("$ORCHY" session-id c-z4)" ] || ox_fail "session-id named the session of a run before the last"; printf '{"type":"system","session_id":"%s"}\n' "$S7" > "$Z.log"; [ "$("$ORCHY" session-id c-z4)" = "$S7" ] || ox_fail "session-id lost a log without invocation lines"
printf '999999 - cx-a 2026-01-01T00:00:00Z heavy prompts/c-z4.md - cl codex\n' > "$Z.started"; printf '%s\n' "$ci" '{"type":"system","session_id":"'"$S7"'"}' "$xi" '{"type":"thread.started","thread_id":"'"$S6"'"}' > "$Z.log"
o=$("$ORCHY" resume c-z4 cl cx-a "$S7" 2>&1) && ox_fail "a Claude session resumed on a Codex account"; grep -q 'not on the claude-usage roster' <<<"$o" || ox_fail "a key's earlier Claude session was taken for its Codex run's: $o"
Y=$ORCHY_HOME/leads/c-z5; S9=99999999-cccc-4ccc-8ccc-999999999999; printf '999999 - cx-a 2026-01-01T00:00:00Z heavy prompts/c-z5.md - cl codex\n' > "$Y.started"
printf '%s\n' "${xi//c-z4/c-z5}" '{"type":"thread.started","thread_id":"'"$S6"'"}' '{"type":"item.completed","item":{"type":"mcp_tool_call","result":{"session_id":"'"$S9"'"}}}' > "$Y.log"
o=$("$ORCHY" resume c-z5 cl acct-a "$S9" 2>&1) && ox_fail "a session id nested in a Codex event resumed as a Claude session"; "$ORCHY" stop c-z5 >/dev/null 2>&1 || :; rm -f "$Y".*
grep -q 'no Codex lead of this home has session' <<<"$o" || ox_fail "a session id nested in a Codex event was read as a Claude session: $o"
printf '{"type":"orchy_invocation","key":"c-z4","la' >> "$Z.log"; o=$("$ORCHY" resume c-z4 cl cx-a "$S6" 2>&1) || :; "$ORCHY" stop c-z4 >/dev/null 2>&1 || :
grep -q '"cmd":"resume".*"harness":"codex","session":"'"$S6"'"' "$Z.log" || ox_fail "a half-written invocation line stranded a resumable thread: $o"; rm -f "$Z.started" "$Z.log" "$Z.err"
# An arc resumes another key's session: the lead found by the session id gives the harness and the account.
# each lead lives until the smoke stops it: a lifetime in seconds races a loaded machine
S3=33333333-3333-4333-8333-333333333333; echo "$S3" > "$MOCK_DIR/cx.thread"
"$ORCHY" launch --harness codex c-q1 cl cx-e >/dev/null || ox_fail "launch c-q1"; ox_env c-q1 >/dev/null
for _ in $(seq 1 50); do grep -qF "\"thread_id\":\"$S3\"" "$ORCHY_HOME/leads/c-q1.log" && break; sleep 0.1; done; "$ORCHY" stop c-q1 >/dev/null
o=$("$ORCHY" resume c-q3 cl cx-a "$S3" 2>&1) && ox_fail "an arc resume on another account"; grep -q "lives under cx-e's home" <<<"$o" || ox_fail "arc account: $o"
"$ORCHY" resume c-q2 cl cx-e "$S3" >/dev/null || ox_fail "an arc resume of a Codex session"; ox_env c-q2 >/dev/null
read -r _ _ _ _ _ _ _ _ qh _ < "$ORCHY_HOME/leads/c-q2.started"; [ "$qh" = codex ] && tail -1 "$MOCK_DIR/cx.log" | grep -qF "resume $S3" || ox_fail "the arc resume ran as $qh"
# one session, one live lead; a key's own older record (c-a3 ran on acct-a) never stands for another lead's session
o=$("$ORCHY" resume c-a3 cl cx-e "$S3" 2>&1) && ox_fail "a second live lead on one session"; grep -q "c-q2 is alive on session" <<<"$o" || ox_fail "live session: $o"
o=$("$ORCHY" resume c-a3 c2 cx-e "$S3" 2>&1) && ox_fail "a session resumed in another lane"; grep -q "is lane cl's" <<<"$o" || ox_fail "lane: $o"
"$ORCHY" stop c-q2 >/dev/null; echo 60 > "$MOCK_DIR/cx.delay"; "$ORCHY" resume c-a3 cl cx-e "$S3" >/dev/null || ox_fail "a key's older record overrode the session's lead"
o=$("$ORCHY" resume c-q2 cl cx-e "$S3" 2>&1) && ox_fail "a resume before the first one's thread started"; grep -q "c-a3 is alive on session" <<<"$o" || ox_fail "early session: $o"
rm "$MOCK_DIR/cx.delay"; ox_env c-a3 >/dev/null; "$ORCHY" stop c-a3 >/dev/null
chmod 000 "$ORCHY_HOME/leads/c-q1.log"; o=$("$ORCHY" launch --harness codex c-q3 c2 cx-e 2>&1) && ox_fail "a launch beside a log that cannot be read"
chmod 644 "$ORCHY_HOME/leads/c-q1.log"; grep -q 'holds cx-e (c-q1)' <<<"$o" || ox_fail "unreadable log: $o"
o=$("$ORCHY" resume --harness codex c-q3 cl cx-e 44444444-4444-4444-8444-444444444444 2>&1) && ox_fail "a Codex resume of an unknown session"
grep -q 'no Codex lead of this home' <<<"$o" || ox_fail "unknown session: $o"; rm -f "$MOCK_DIR/cx.thread"; echo 120 > "$MOCK_DIR/cx.secs"; sleep 2

# Limits: a usage-limit failure in the current run reports the reset of a reading taken since; with no reading since,
# the reset is unknown and a resume waits; a reading since with headroom ends it. One from an earlier run, another
# failure, or a malformed one reports nothing. A renamed account joins its reading by its directory key.
ox_xset cx-e '.week_left_pct = 0'; rs=$(jq -r '.[] | select(.account == "cx-e") | .week_resets_at' "$MOCK_DIR/xu/rows.json")
L1="$ORCHY_HOME/leads/c-l1"; mk() { { echo '{"type":"orchy_invocation","key":"c-l1","lane":"c2","cmd":"launch","account":"cx-e","harness":"codex"}'; printf '%s\n' "$@"; } > "$L1.log"; }   # one run
L1S=66666666-6666-4666-8666-666666666666; mk '{"type":"thread.started","thread_id":"'"$L1S"'"}' '{"type":"error","message":"You have hit your usage limit."}' '{"type":"turn.failed","error":{"message":"You have hit your usage limit."}}'
ox_ago "$L1.log" 3600; grep -q "^LIMITED c-l1 resets $(date -ud "@$rs" +%FT%TZ)" <<<"$(ox_snap)" || ox_fail "no LIMITED line with the snapshot's reset"
ox_xset cx-e '.week_left_pct = 90'; touch "$L1.log"; grep -q '^LIMITED c-l1 resets unknown' <<<"$(ox_snap)" || ox_fail "a reading older than the limit gave its reset"
o=$("$ORCHY" resume c-l1 c2 cx-e "$L1S" 2>&1) && ox_fail "a resume past a limit with no reading since"; grep -q 'usage limit holds cx-e (c-l1)' <<<"$o" || ox_fail "limit resume: $o"
o=$("$ORCHY" launch --harness codex c-q3 c2 cx-e 2>&1) && ox_fail "a fresh launch on an account a limit holds"; grep -q 'usage limit holds cx-e' <<<"$o" || ox_fail "held launch: $o"
# relaunching the limited key on another account keeps cx-e held: the hold is the account's last run, not the key's
cp "$L1.log" "$T/l1.log"; cp "$L1.started" "$T/l1.started"; "$ORCHY" launch --harness codex c-l1 c2 cx-a >/dev/null || ox_fail "relaunch c-l1 on cx-a"; ox_env c-l1 >/dev/null; "$ORCHY" stop c-l1 >/dev/null
o=$("$ORCHY" launch --harness codex c-q3 c2 cx-e 2>&1) && ox_fail "a relaunch on another account cleared cx-e's hold"; grep -q 'usage limit holds cx-e (c-l1)' <<<"$o" || ox_fail "relaunch hold: $o"
"$ORCHY" launch c-l1 c2 acct-a >/dev/null || ox_fail "relaunch c-l1 as a Claude lead"; "$ORCHY" stop c-l1 >/dev/null
o=$("$ORCHY" launch --harness codex c-q3 c2 cx-e 2>&1) && ox_fail "a Claude relaunch cleared cx-e's hold"; grep -q 'usage limit holds cx-e (c-l1)' <<<"$o" || ox_fail "Claude relaunch hold: $o"
cp "$T/l1.log" "$L1.log"; cp "$T/l1.started" "$L1.started"
ox_xset cx-e ".seen_at = $(( $(date +%s) + 60 ))"; ! grep -q '^LIMITED c-l1' <<<"$(ox_snap)" || ox_fail "a reading since with headroom left the limit standing"
ox_xset cx-e ".week_left_pct = 0 | .seen_at = $(( $(date +%s) - 60 ))"
mk '{"type":"error","message":"You have hit your usage limit."}' '{"type":"orchy_invocation","key":"c-l1","lane":"c2","cmd":"launch","account":"cx-e","harness":"codex"}' '{"type":"turn.completed"}'
! grep -q '^LIMITED c-l1' <<<"$(ox_snap)" || ox_fail "an earlier run's limit counted"
mk '{"type":"turn.failed","error":{"message":"stream disconnected"}}'; ! grep -q '^LIMITED c-l1' <<<"$(ox_snap)" || ox_fail "a failure that is not a limit counted"
mk '{"type":"turn.failed","error":"usage limit"}'; python3 -I "$K/scripts/orchy/limit.py" --codex-rows <(echo '[]') "$L1.log" >/dev/null || ox_fail "limit.py failed on an error that is no object"
now=$(date +%s); printf '[{"account":"cx-e","seen_at":%s,"week_left_pct":0,"week_resets_at":null,"rolling_left_pct":0,"rolling_resets_at":%s}]' $((now + 60)) $((now + 600)) > "$T/pw.json"
mk '{"type":"turn.failed","error":{"message":"usage limit"}}'; [ "$(python3 -I "$K/scripts/orchy/limit.py" --codex-rows "$T/pw.json" "$L1.log" | cut -d' ' -f2)" = - ] || ox_fail "a spent week with no reset time read as known"
mk '{"type":"turn.completed"}'
"$ORCHY" launch --harness codex c-r1 c2 cx-r >/dev/null || ox_fail "launch on a renamed account"; read -r _ _ ra _ < "$ORCHY_HOME/leads/c-r1.started"
[ "$ra" = cx-rdir ] || ox_fail "c-r1's record names $ra, not the directory key"; ox_env c-r1 >/dev/null; "$ORCHY" stop c-r1 >/dev/null
"$ORCHY" resume c-r1 c2 cx-r "$("$ORCHY" session-id c-r1)" >/dev/null || ox_fail "a resume by the label of a renamed account"; ox_env c-r1 >/dev/null; "$ORCHY" stop c-r1 >/dev/null
ox_xset cx-r ".week_left_pct = 0 | .seen_at = $(( $(date +%s) + 60 ))"; rr=$(jq -r '.[] | select(.account == "cx-r") | .week_resets_at' "$MOCK_DIR/xu/rows.json")
printf '{"type":"orchy_invocation","key":"c-r1","lane":"c2","cmd":"resume","account":"cx-rdir","harness":"codex"}\n{"type":"turn.failed","error":{"message":"You have hit your usage limit."}}\n' > "$ORCHY_HOME/leads/c-r1.log"
grep -q "^LIMITED c-r1 resets $(date -ud "@$rr" +%FT%TZ)" <<<"$(ox_snap)" || ox_fail "a renamed account's reading did not join its lead"

# Notes: only a command whose nearest harness is the key's own lead reads them, each once, whole; concurrent pulls
# neither lose nor repeat one; a pull that cannot lock says so.
"$ORCHY" launch --harness codex c-b1 c2 cx-a >/dev/null || ox_fail "launch c-b1"
for n in 1 2 3; do "$ORCHY" say c-b1 "note number $n" >/dev/null || ox_fail "say c-b1"; done
pi=$(stat -c '%i %y' "$ORCHY_HOME/leads/c-b1.codex.md"); "$ORCHY" launch --harness codex c-b1 c2 cx-a >/dev/null 2>&1 && ox_fail "a second launch of live c-b1"
[ "$(stat -c '%i %y' "$ORCHY_HOME/leads/c-b1.codex.md")" = "$pi" ] || ox_fail "a refused launch rewrote the live lead's prompt"
o=$("$ORCHY" inbox c-b1 2>&1) && ox_fail "inbox outside the lead"; grep -q "runs only under c-b1's own live lead" <<<"$o" || ox_fail "inbox outside: $o"
# a command run as a child of lead $1's mock, so it descends from the lead's pid; its output in $2
ox_below() { local p; read -r p _ < "$ORCHY_HOME/leads/$1.started"; rm -f "$2" "$2.done"
  printf '{ %s; } > %s 2>&1; touch %s.done\n' "$3" "$2" "$2" > "$MOCK_DIR/run.$p"; ox_wait "$2.done" || sleep 2; ox_wait "$2.done" || ox_fail "lead $1 never ran: $3"; }
"$ORCHY" launch --harness codex c-a2 c2 cx-a >/dev/null || ox_fail "launch c-a2"
ox_below c-a2 "$T/sib" "$ORCHY inbox c-b1"; grep -q 'runs only under' "$T/sib" || ox_fail "a sibling lane's lead read c-b1's notes: $(cat "$T/sib")"
ox_below c-b1 "$T/nest" "$MOCK_DIR/hx/claude -c '$ORCHY inbox c-b1; true'"; grep -q 'runs only under' "$T/nest" || ox_fail "a session below the lead read its notes: $(cat "$T/nest")"
chmod 444 "$ORCHY_HOME/inbox/c-b1.jsonl"; ox_below c-b1 "$T/ro" "$ORCHY inbox c-b1; echo rc=\$?"; chmod 644 "$ORCHY_HOME/inbox/c-b1.jsonl"
grep -q 'cannot lock' "$T/ro" && grep -q 'rc=1' "$T/ro" || ox_fail "a pull that cannot lock: $(cat "$T/ro")"
ox_below c-b1 "$T/in1" "$ORCHY inbox c-b1 & $ORCHY inbox c-b1; wait"
[ "$(grep -c '^ORCHY-STEER: note number' "$T/in1")" = 3 ] && [ "$(grep '^ORCHY-STEER:' "$T/in1" | sort -u | wc -l)" = 3 ] || ox_fail "two concurrent pulls: $(cat "$T/in1")"
"$ORCHY" say c-b1 "note number 4" >/dev/null; ox_below c-b1 "$T/in2" "$ORCHY inbox c-b1"
[ "$(cat "$T/in2")" = 'ORCHY-STEER: note number 4' ] || ox_fail "the second pull: $(cat "$T/in2")"
grep -q '^c-b1: [0-9]* undelivered' <<<"$("$ORCHY" snapshot 2>/dev/null)" && ox_fail "snapshot still counts c-b1's notes undelivered"
touch "$MOCK_DIR/cx.launcher"; "$ORCHY" launch --harness codex c-n1 c2 acct-a >/dev/null || ox_fail "launch c-n1 under a launcher"; rm "$MOCK_DIR/cx.launcher"
"$ORCHY" say c-n1 "note under a launcher" >/dev/null || ox_fail "say c-n1"; ox_below c-n1 "$T/in3" "$ORCHY inbox c-n1"
[ "$(cat "$T/in3")" = 'ORCHY-STEER: note under a launcher' ] || ox_fail "a pull below the launcher's codex: $(cat "$T/in3")"; "$ORCHY" stop c-n1 >/dev/null

# The foreign review's rounds: a Codex lead's CLAUDE: line fills codex_rounds, its own CODEX: line never does.
printf 'LEAD_DONE\nPR #7 x ready checks: green\nCODEX: converged in 5 rounds\nCLAUDE: converged in 2 rounds\n' > "$ORCHY_HOME/reports/c-a1.md"
printf 'LEAD_DONE\nPR #8 x ready checks: green\nCODEX: converged in 3 rounds\nCLAUDE: converged in 9 rounds\n' > "$ORCHY_HOME/reports/x-1.md"
st=$("$ORCHY" state) || ox_fail "state"
[ "$(jq -c '[.reports[] | select(.key == "c-a1" or .key == "x-1") | .codex_rounds]' <<<"$st")" = '[2,3]' ] || ox_fail "state's rounds: $(jq -c .reports <<<"$st")"
# a report is a lead's own file: a FIFO, or a last PR number too long to convert, leaves both readers answering, and the
# number names no PR rather than the line before it
mkfifo "$ORCHY_HOME/reports/b-a1.md"; printf 'PR #5 \nPR #%s \n' "$(printf '9%.0s' $(seq 5000))" > "$ORCHY_HOME/reports/b-a2.md"; echo '{"type":"orchy_invocation","key":"b-a1","lane":"b","cmd":"launch"}' > "$ORCHY_HOME/leads/b-a1.log"
timeout 60 "$ORCHY" receipt --offline b >/dev/null && "$ORCHY" state | jq -e '[.reports[] | select(.key | startswith("b-")) | {key, pr}] == [{key: "b-a1", pr: null}, {key: "b-a2", pr: null}]' >/dev/null \
  || ox_fail "a FIFO report or an overlong PR number stalled or emptied the readers"; rm -f "$ORCHY_HOME/reports/b-a1.md" "$ORCHY_HOME/reports/b-a2.md" "$ORCHY_HOME/leads/b-a1.log"
# a CR-only report reads as lines, as a text-mode read did; a .progress swapped for a FIFO as it is opened stalls nothing
printf 'PR #5 x\rPR #6 y\r' > "$ORCHY_HOME/reports/b-a3.md"; echo '{"type":"orchy_invocation","key":"b-a3","lane":"b","cmd":"launch"}' > "$ORCHY_HOME/leads/b-a3.log"
"$ORCHY" receipt --json --offline b | jq -e '[.lanes[] | select(.lane == "b") | .prs] == [[5,6]]' >/dev/null || ox_fail "a CR-only report lost its later PR lines"
rm -f "$ORCHY_HOME/reports/b-a3.md" "$ORCHY_HOME/leads/b-a3.log"; printf 'phase 2\n' | tee "$ORCHY_HOME/reports/b-a4.progress" > "$ORCHY_HOME/reports/b-a5.progress"
timeout 30 python3 -I -c 'import contextlib, io, json, os, sys, runpy
p, d = sys.argv[1:3]; t = os.path.join(d, "b-a4.progress"); done = []; buf = io.StringIO()
def hook(ev, a):
    if ev == "open" and not done and a[0] == t: os.unlink(t); os.mkfifo(t); done.append(1)
sys.addaudithook(hook); sys.argv = [p, d]
with contextlib.redirect_stdout(buf): runpy.run_path(p, run_name="__main__")
g = json.loads(buf.getvalue())["progress"]; sys.exit(0 if done and "b-a4" not in g and "b-a5" in g else 1)' "$K/scripts/orchy/reports.py" "$ORCHY_HOME/reports" \
  || ox_fail "a .progress swapped for a FIFO between its check and its open stalled the reader, or was read"; rm -f "$ORCHY_HOME/reports/b-a"[45].progress
# a report name that is a directory holds no descriptor open: the real report after eighty of them still reads under a low limit
for i in $(seq 10 89); do mkdir "$ORCHY_HOME/reports/b-a$i.md"; done; printf 'PR #7 \n' > "$ORCHY_HOME/reports/b-a9.md"
printf '%s\n' '{"type":"orchy_invocation","key":"b-a9","lane":"b","cmd":"launch","at":"2026-01-01T00:00:00Z"}' '{"type":"system","subtype":"init","session_id":"11111111-2222-4333-8444-555555555555"}' > "$ORCHY_HOME/leads/b-a9.log"
( ulimit -n 40; "$ORCHY" receipt --json --offline b ) | jq -e '[.lanes[] | select(.lane == "b") | .prs] == [[7]]' >/dev/null || ox_fail "report names that are directories ran the receipt out of descriptors"
rm -rf "$ORCHY_HOME/reports/b-a"[1-8][0-9].md "$ORCHY_HOME/reports/b-a9.md" "$ORCHY_HOME/leads/b-a9.log"
awk '1; !d && /"type":"orchy_invocation"/ {print "{\"type\":\"thread.started\",\"thread_id\":{\"x\":1}}"; d=1}' "$ORCHY_HOME/leads/c-a1.log" > "$T/l" && cp "$T/l" "$ORCHY_HOME/leads/c-a1.log"; o=$("$ORCHY" receipt --offline cl) || ox_fail "receipt cl"; grep -qF 'Codex, whose tokens are not counted' <<<"$o" && grep -qF 'foreign review rounds 2' <<<"$o" || ox_fail "receipt: $o"

# The public-text ban: both rosters' names, read even with no codex CLI on PATH; a roster that cannot be read refuses.
printf 'run it on cx-e\n' > "$T/bad.md"; o=$("$ORCHY" check-text "$T/bad.md" 2>&1) && ox_fail "check-text passed a Codex roster name"
rc=0; o=$(MOCK_XU_FAIL=list "$ORCHY" check-text "$ORCHY_HOME/briefs/_codex.md" 2>&1) || rc=$?; [ $rc = 2 ] || ox_fail "check-text with an unreadable Codex roster: $o"
mkdir -p "$T/nocx" "$T/codex-accounts/zz-real"; for m in "$HERE"/tests/mocks/orchy/*; do case ${m##*/} in codex|codex-usage) ;; *) ln -s "$m" "$T/nocx/";; esac; done
ln -s "$HERE/bin/codex-usage" "$T/nocx/codex-usage"; np="$T/nocx:$(dirname "$(command -v jq)"):$(dirname "$(command -v git)"):/usr/bin:/bin"
PATH="$np" bash -c '! command -v codex' >/dev/null || ox_fail "a codex CLI is on the no-codex PATH"
printf 'run it on zz-real\n' > "$T/bad2.md"; rc=0; o=$(PATH="$np" "$ORCHY" check-text "$T/bad2.md" 2>&1) || rc=$?; [ $rc = 1 ] || ox_fail "check-text without codex on PATH: $o"
# a NUL byte hides nothing from the text gates, and gitleaks takes no rules from the caller's working directory
mkdir -p "$ORCHY_HOME/page"; printf 'x\0y\nrun it on cx-e\n' > "$T/nul.md"; for c in check-text check-public; do rc=0; "$ORCHY" $c "$T/nul.md" >/dev/null 2>&1 || rc=$?; [ $rc = 1 ] || ox_fail "$c passed a roster name behind a NUL byte (exit $rc)"; done
printf 'key = %s\n' "AKIA""QYLPMN5HHHFPZAM2" > "$T/sec.md"; for v in GITLEAKS_CONFIG GITLEAKS_CONFIG_TOML; do rc=0; o=$(env "$v=x" "$ORCHY" check-public "$T/sec.md" 2>&1) || rc=$?
  [ $rc = 1 ] && grep -q '^SECRET' <<<"$o" || ox_fail "$v waived check-public's secret check: $o"; done; : > .gitleaks.toml; rc=0; o=$("$ORCHY" check-public "$T/sec.md" 2>&1) || rc=$?; rm -f .gitleaks.toml; [ $rc = 1 ] && grep -q '^SECRET' <<<"$o" || ox_fail "a .gitleaks.toml in the working directory waived the secret check: $o"

# The whole diff at the pinned head, for the read before a merge while a Codex lead is live.
S5=5555555555555555555555555555555555555555; jq -n --arg s "$S5" '{title: "t", body: "b", headRefOid: $s, baseRefName: "dev"}' > "$MOCK_DIR/pr-5.json"
printf 'diff --git a/x.sh b/x.sh\n+++ b/x.sh\n+echo every-line-shown\n' > "$MOCK_DIR/diff-$S5.txt"
jq -n '{files: [{filename: "x.sh"}], commits: [{commit: {message: "fix: x"}}], total_commits: 1}' > "$MOCK_DIR/cmp-$S5.json"
o=$("$ORCHY" scan 5 "$S5" --full) || ox_fail "scan --full: $o"; grep -qx -- "-- diff dev...$S5" <<<"$o" && grep -qx '+echo every-line-shown' <<<"$o" || ox_fail "scan --full printed no diff: $o"
o=$("$ORCHY" scan 5 "$S5"); ! grep -q 'every-line-shown' <<<"$o" || ox_fail "a plain scan printed the diff"
printf 'diff --git a/t.ts b/t.ts\n--- a/t.ts\n+++ b/t.ts\n@@ -1 +1,2 @@\n+++i; it.skip(x)\n' > "$MOCK_DIR/diff-$S5.txt"; o=$("$ORCHY" scan 5 "$S5")
grep -qx '  ADDED: +++i; it.skip(x)' <<<"$o" || ox_fail "an added line that starts with ++ was not read as added: $o"
printf 'diff --git a/t.ts b/t.ts\n--- a/t.ts\n+++ b/t.ts\n@@ -1 +1,2 @@\n+\377 it.skip(y)\n' > "$MOCK_DIR/diff-$S5.txt"; o=$(LC_ALL=C.UTF-8 "$ORCHY" scan 5 "$S5")
LC_ALL=C grep -aqF 'ADDED: +' <<<"$o" || ox_fail "an invalid byte hid an added line from the scan: $o"
B0=ba5e000000000000000000000000000000000000; n0=$(wc -l < "$MOCK_DIR/gh.log"); "$ORCHY" scan 5 "$S5" >/dev/null
[ "$(tail -n +$((n0 + 1)) "$MOCK_DIR/gh.log" | grep -cF "compare/$B0...$S5")" = 2 ] || ox_fail "the scan's two compare reads did not name one base commit"
printf '%s\n' "$B0" ba5e000000000000000000000000000000000001 > "$MOCK_DIR/baseoids-5.txt"; o=$("$ORCHY" scan 5 "$S5" 2>&1) && ox_fail "a scan passed while its base moved"
rm -f "$MOCK_DIR/baseoids-5.txt"; grep -qx "SCAN FAILED: #5's base moved during the scan" <<<"$o" || ox_fail "a base that moved during the scan: $o"
printf 'diff --git a/x.sh b/x.sh\n+++ b/x.sh\n@@ -0,0 +1 @@\n+run it on cx-e\0x\n' > "$MOCK_DIR/diff-$S5.txt"; o=$("$ORCHY" scan 5 "$S5")
grep -q ' leaks=1$' <<<"$o" || ox_fail "a NUL byte joined a roster name to the next word in the scan: $o"
printf 'diff --git a/t.ts b/t.ts\n--- a/t.ts\n+++ b/t.ts\n@@ -1 +1,2 @@\n+x /*\0*/ it.skip(z)\n' > "$MOCK_DIR/diff-$S5.txt"; o=$("$ORCHY" scan 5 "$S5")
grep -q ' added=1 ' <<<"$o" || ox_fail "a weakening match after a NUL on an added line was missed: $o"
cp "$ORCHY_HOME/orchy.json" "$T/o.bak"; jq '.scan.gate_files = "("' "$T/o.bak" > "$ORCHY_HOME/orchy.json"; rc=0; o=$("$ORCHY" scan 5 "$S5" --quick 2>&1) || rc=$?
cp "$T/o.bak" "$ORCHY_HOME/orchy.json"; [ $rc = 2 ] && grep -q '^SCAN FAILED: grep could not run a pattern' <<<"$o" || ox_fail "a scan pattern grep cannot run passed the scan: $o"
rc=0; "$ORCHY" scan 5 "$S5" --base --quick --base dev >/dev/null 2>&1 || rc=$?; [ $rc = 2 ] || ox_fail "scan took --quick for a base name"
jq '.baseRefName = "rel"' "$MOCK_DIR/pr-5.json" > "$T/p5" && cp "$T/p5" "$MOCK_DIR/pr-5.json"; o=$("$ORCHY" scan 5 "$S5" 2>&1) && ox_fail "a scan against rel passed"
grep -qx 'SCAN FAILED: #5 targets rel, not dev' <<<"$o" && "$ORCHY" scan 5 "$S5" --base rel | grep -q '^#5 files=' || ox_fail "a scan read a PR against a base it does not land on: $o"
printf 'rel\ndev\n' > "$MOCK_DIR/bases-5.txt"; o=$("$ORCHY" scan 5 "$S5" --base rel 2>&1) && ox_fail "a retargeted scan passed"; rm -f "$MOCK_DIR/bases-5.txt"
grep -qx 'SCAN FAILED: #5 was retargeted to dev during the scan' <<<"$o" || ox_fail "a PR retargeted during the scan: $o"

# Bypass: no sandbox, so no host note, and the flag that says so.
jq '.leads.codex.permission_mode = "bypass"' "$ORCHY_HOME/orchy.json" > "$T/o.json" && cp "$T/o.json" "$ORCHY_HOME/orchy.json"
"$ORCHY" launch --harness codex c-a3 cl cx-e >/dev/null 2>&1 && ox_fail "a launch on spent cx-e"
"$ORCHY" stop c-a2 >/dev/null; "$ORCHY" launch --harness codex c-a3 cl cx-a >/dev/null || ox_fail "bypass launch"; read -r p3 _ < "$ORCHY_HOME/leads/c-a3.started"; ox_env c-a3 >/dev/null
tail -1 "$MOCK_DIR/cx.log" | grep -qF -- '--dangerously-bypass-approvals-and-sandbox --add-dir' && ! grep -q '^\[Host note' "$MOCK_DIR/cx.prompt.$p3" || ox_fail "bypass: $(tail -1 "$MOCK_DIR/cx.log")"
echo "smoke-orchy-codex: ok"
