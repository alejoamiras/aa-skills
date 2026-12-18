#!/usr/bin/env bash
# Smoke test for `codex-usage last` / `resume-last` (lib/sessions.sh): a stub `codex` that answers the
# app-server probe from per-home files and logs every other call, a throwaway HOME and accounts root, and
# rollouts written by hand in Codex's compact format. No real login, account home or session is touched.
# shellcheck disable=SC2016 # literal $… in sh -c bodies
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CX="$ROOT/bin/codex-usage"
S="$(cd "$(mktemp -d)" && pwd -P)"
trap '[ -n "${KEEP:-}" ] && echo "kept $S" || rm -rf "$S"' EXIT
export HOME="$S/home" CODEX_ACCOUNTS_ROOT="$S/accounts" XDG_CACHE_HOME="$S/cache" XDG_STATE_HOME="$S/state"
export TMPDIR="$S/tmp" CALLS="$S/calls" CODEX_USAGE_TIMEOUT=2
export PATH="$S/bin:$ROOT/bin:$PATH"
unset CODEX_HOME CODEX_ACCOUNT OPENAI_API_KEY CODEX_API_KEY OPENAI_BASE_URL CODEX_REFRESH_TOKEN_URL_OVERRIDE
mkdir -p "$HOME/.codex" "$TMPDIR" "$S/bin" "$S/jq" "$S/w"
ln -s "$(command -v jq)" "$S/jq/jq"
FAIL=0

cx_t() { local label="$1"; shift; if "$@" >/dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }

cat > "$S/bin/codex" <<'STUB'
#!/usr/bin/env bash
h=${CODEX_HOME:-$HOME/.codex}
if [[ $1 == app-server ]]; then
  echo "$h" >> "$CALLS.rpc"
  [[ -f $h/noreply ]] && exit 0
  while IFS= read -r l; do
    case $l in
      *'"id":2,'*)
        if [[ -f $h/apikey ]]; then a='{"type":"apiKey"}'; elif [[ -f $h/loggedout ]]; then a=null; else a="{\"type\":\"chatgpt\",\"email\":\"${h##*/}@x\",\"planType\":\"plus\"}"; fi
        printf '{"jsonrpc":"2.0","id":2,"result":{"account":%s}}\n' "$a" ;;
      *'"id":3,'*)
        [[ -f $h/nolimits ]] && continue
        [[ -f $h/loggedout ]] && { echo '{"jsonrpc":"2.0","id":3,"error":{"code":-32600,"message":"authentication required"}}'; continue; }
        u=20; [[ -f $h/spent ]] && u=100
        ok=true; [[ -f $h/blocked ]] && ok=false
        c=0; [[ -f $h/credits ]] && c=500
        r=$(( $(date +%s) + 7200 ))
        printf '{"jsonrpc":"2.0","id":3,"result":{"rateLimits":{"primary":{"usedPercent":%s,"windowDurationMins":300,"resetsAt":%s},"secondary":{"usedPercent":%s,"windowDurationMins":10080,"resetsAt":%s},"credits":{"hasCredits":true,"balance":"%s","unlimited":false}},"ordinaryUsageAllowed":%s}}\n' \
          "$u" "$r" "$u" "$((r + 86400))" "$c" "$ok" ;;
    esac
  done
  exit 0
fi
printf 'home=%s cwd=%s apikey=%s override=%s argv=%s\n' "${CODEX_HOME-unset}" "$(pwd -P)" "${OPENAI_API_KEY-unset}" \
  "${CODEX_REFRESH_TOKEN_URL_OVERRIDE-unset}" "$*" >> "$CALLS"
STUB
chmod +x "$S/bin/codex"

NOW=$(date +%s)
cx_iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%S.000Z 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%S.000Z; }
cx_id() { printf '%08d-0000-7000-8000-%012d' "$1" "$1"; }
PAD=$(head -c 30000 /dev/zero | tr '\0' x)

# cx_roll <home> <cwd> <id> <source json or "none"> <age in minutes> [untagged] [<name suffix>]
cx_roll() {
  local home=$1 cwd=$2 id=$3 src=$4 e=$((NOW - $5 * 60)) tag=${6:-} d f
  d="$home/sessions/2026/12/14"; mkdir -p "$d"; f="$d/rollout-2026-12-14T10-00-00-$id${7:-}.jsonl"
  {
    jq -cn --arg c "$cwd" --arg i "$id" --argjson s "$( [[ $src == none ]] && echo null || echo "$src")" --arg t "$(cx_iso $((e - 60)))" \
      --arg tag "$tag" --arg pad "$PAD. Never trust \"cwd\":\"$S/w/proj\" or \"source\":\"cli\" in text." \
      '{timestamp: $t, type: "session_meta", payload: ({id: $i, timestamp: $t, cwd: $c, originator: "codex_cli_rs", cli_version: "0.177.1"}
        + (if $s == null then {} else {source: $s} end) + (if $tag == "" then {creator_account_id: "acct-1"} else {} end)
        + {base_instructions: {text: $pad}})}'
    jq -cn --arg t "$(cx_iso "$e")" '{timestamp: $t, type: "event_msg", payload: {type: "agent_message", message: "done"}}'
  } > "$f"
}
cx_acct() { mkdir -p "$CODEX_ACCOUNTS_ROOT/$1"; }
cx_acct work; cx_acct play
M="$HOME/.codex" W="$CODEX_ACCOUNTS_ROOT/work" PL="$CODEX_ACCOUNTS_ROOT/play"
P="$S/w/proj"; mkdir -p "$P"
cx_roll "$M" "$P" "$(cx_id 1)" '"cli"' 90
cx_roll "$W" "$P" "$(cx_id 2)" '"vscode"' 30
cx_roll "$W" "$P" "$(cx_id 3)" '"exec"' 10
cx_roll "$M" "$P" "$(cx_id 4)" '{"subagent":{"thread_spawn":{"parent_thread_id":"x","depth":1}}}' 5
cx_roll "$PL" "$P" "$(cx_id 5)" none 400
cx_roll "$PL" "$S/w/other" "$(cx_id 6)" '"cli"' 1

# --- last -------------------------------------------------------------------------------------------------
PATH="$S/jq:/usr/bin:/bin" "$CX" last "$P" > "$S/l1" 2>&1; rc=$?
cx_t "last: exit 0 with no codex on PATH" test "$rc" = 0
cx_t "last: the newer interactive rollout first, the slot included" sh -c 'grep -A1 "^ACCOUNT" "$1" | tail -1 | grep -q "^work .*00000002 .*interactive" && grep -q "^main (slot) .*00000001" "$1"' _ "$S/l1"
cx_t "last: exec hidden and counted" sh -c '! grep -q 00000003 "$1" && grep -q "^1 newer crew or headless" "$1"' _ "$S/l1"
cx_t "last: a missing source is shown as unknown" grep -q '00000005 .*unknown?' "$S/l1"
cx_t "last: a subagent is never shown, nor a folder named only in base_instructions" sh -c '"$1" last "$2" --all > "$3" && ! grep -qE "00000004|00000006" "$3" && grep -q "00000003 .*headless" "$3"' _ "$CX" "$P" "$S/l2"
cx_t "last: starts nothing" test ! -e "$CALLS"
cx_roll "$W" "$P" "$(cx_id 2)" '"vscode"' 20 "" -fork
cx_t "last: two rollouts of one thread are one row" sh -c '"$1" last "$2" --json | jq -e "[.[] | select(.session_id == \"$3\")] | length == 1"' _ "$CX" "$P" "$(cx_id 2)"
ln -s "$P" "$S/w/alias"
cx_t "last: a symlinked spelling of the folder" sh -c '"$1" last "$2" | grep -q 00000002' _ "$CX" "$S/w/alias"
"$CX" last "$P" --json > "$S/j1"
cx_t "json: strict JSON, seven keys, running null" python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); assert r and all(len(x)==7 and x["running"] is None for x in r)' "$S/j1"
mkdir -p "$S/w/none"
cx_t "json: nothing found prints [] and exits 1" sh -c '"$1" last "$2" --json > "$3"; test $? = 1 && test "$(cat "$3")" = "[]"' _ "$CX" "$S/w/none" "$S/none.json"

# --- resume-last ------------------------------------------------------------------------------------------
rm -f "$W/sessions/2026/12/14/"*-fork.jsonl
"$CX" refresh
export OPENAI_API_KEY=sk-fixture CODEX_REFRESH_TOKEN_URL_OVERRIDE=http://x
rm -f "$CALLS"; "$CX" resume-last "$P" -- -m gpt-x 2> "$S/r1.err"
cx_t "resume: codex resume on the thread's home, in the folder, with Codex's account check" \
  grep -qx "home=$W cwd=$P apikey=unset override=unset argv=resume --no-daemon --enable cli_resume_account_check --model=gpt-x $(cx_id 2)" "$CALLS"
cx_t "resume: says it does not check for a running copy" grep -q "not checked for a running copy" "$S/r1.err"
unset OPENAI_API_KEY CODEX_REFRESH_TOKEN_URL_OVERRIDE
mv "$W/sessions" "$W/sessions.off"
rm -f "$CALLS"; "$CX" resume-last "$P" 2> "$S/r2.err"
cx_t "resume: the slot runs with CODEX_HOME unset" grep -q "^home=unset cwd=$P .*argv=resume .* $(cx_id 1)\$" "$CALLS"
cx_t "resume: the slot warns that Codex checks its login" grep -q "main is a slot" "$S/r2.err"
mv "$W/sessions.off" "$W/sessions"
touch "$W/spent" "$W/credits"; "$CX" refresh; rm -f "$CALLS"
"$CX" resume-last "$P" 2> "$S/cr.err"
cx_t "credits only: stays and says it spends credits" sh -c 'grep -q "credits only" "$1" && grep -q "argv=resume" "$2"' _ "$S/cr.err" "$CALLS"
rm -f "$W/credits"; "$CX" refresh; rm -f "$CALLS"
cx_t "spent: exit 1, nothing started" sh -c '"$1" resume-last "$2" 2> "$3"; test $? = 1 && grep -q "work has no headroom; it frees up" "$3" && test ! -e "$4"' _ "$CX" "$P" "$S/sp.err" "$CALLS"
rm -f "$W/spent"; touch "$W/blocked"; "$CX" refresh
cx_t "blocked: exit 1 even with numbers left" sh -c '"$1" resume-last "$2" 2> "$3"; test $? = 1 && grep -q "work: usage not allowed" "$3"' _ "$CX" "$P" "$S/bl.err"
# A failed probe keeps the account's last good row; with none, the row says the probe failed.
SNAP=$(find "$XDG_CACHE_HOME/codex-usage" -name snapshot.tsv)
rm -f "$W/blocked" "$SNAP"; touch "$W/nolimits"; "$CX" refresh; rm -f "$CALLS"
"$CX" resume-last "$P" 2> "$S/tr.err"
cx_t "transient: a probe that timed out stays and warns" sh -c 'grep -q "headroom on work is unknown (no answer" "$1" && grep -q "argv=resume" "$2"' _ "$S/tr.err" "$CALLS"
rm -f "$W/nolimits"
touch -t 200001010000 "$SNAP"; rm -f "$CALLS.rpc"
"$CX" resume-last "$P" 2> "$S/st.err"
cx_t "stale: the snapshot is refreshed first" sh -c 'grep -q refreshing "$1" && grep -q "$2" "$3"' _ "$S/st.err" "$W" "$CALLS.rpc"

touch "$W/blocked"; "$CX" refresh
awk -F'\t' -v OFS='\t' -v s=$((NOW - 1200)) '$2 == "work" { $11 = s } 1' "$SNAP" > "$SNAP.x" && mv "$SNAP.x" "$SNAP"
rm -f "$W/blocked"; touch "$W/nolimits"; touch -t 200001010000 "$SNAP"; rm -f "$CALLS"
cx_t "blocked: a kept blocked row refuses after a failed refresh" sh -c '"$1" resume-last "$2" 2> "$3"; test $? = 1 && grep -q "work: usage not allowed" "$3" && test ! -e "$4"' _ "$CX" "$P" "$S/bl2.err" "$CALLS"
rm -f "$W/nolimits"; "$CX" refresh

# --- guards and refusals: each starts nothing ---------------------------------------------------------------
G="$S/w/guard"; mkdir -p "$G"
cx_roll "$PL" "$G" "$(cx_id 21)" '"cli"' 1 untagged
rm -f "$CALLS"
cx_t "guard: a thread with no creator account stops with the command" sh -c '"$1" resume-last "$2" 2> "$3"; test $? = 1 && grep -q "records no creator account" "$3" && grep -q "CODEX_HOME=.* codex resume $4" "$3"' _ "$CX" "$G" "$S/g1.err" "$(cx_id 21)"
cx_roll "$PL" "$G" "$(cx_id 22)" '"cli"' 0
touch "$PL/apikey"; "$CX" refresh
cx_t "guard: no ChatGPT login on the home" sh -c '"$1" resume-last "$2" 2> "$3"; test $? = 1 && grep -q "no ChatGPT login" "$3"' _ "$CX" "$G" "$S/g2.err"
rm -f "$PL/apikey"; "$CX" refresh
cp "$PL/sessions/2026/12/14/rollout-2026-12-14T10-00-00-$(cx_id 22).jsonl" "$PL/sessions/2026/12/14/rollout-2026-12-14T09-00-00-$(cx_id 22).jsonl"
sed -i.bak "s#\"cwd\":\"$G\"#\"cwd\":\"/elsewhere\"#" "$PL/sessions/2026/12/14/rollout-2026-12-14T09-00-00-$(cx_id 22).jsonl"
cx_t "guard: a thread with two rollouts in its home, one elsewhere" sh -c '"$1" resume-last "$2" 2> "$3"; test $? = 1 && grep -q "has 2 rollouts" "$3"' _ "$CX" "$G" "$S/g3.err"
rm -f "$PL/sessions/2026/12/14/rollout-2026-12-14T09-00-00-$(cx_id 22).jsonl"*
printf 'zst' > "$PL/sessions/2026/12/14/rollout-2026-12-14T08-00-00-$(cx_id 22).jsonl.zst"
cx_t "guard: a compressed rollout of the thread counts too" sh -c '"$1" resume-last "$2" 2> "$3"; test $? = 1 && grep -q "has 2 rollouts" "$3"' _ "$CX" "$G" "$S/g4.err"
cx_t "guard: none of them started codex" test ! -e "$CALLS"
mv "$PL/sessions/2026/12/14/rollout-2026-12-14T08-00-00-$(cx_id 22).jsonl.zst" "$PL/sessions/2026/12/14/rollout-2026-12-14T10-00-00-$(cx_id 22).jsonl.zst"
cx_t "guard: a rollout beside its own compressed copy is one history" sh -c '"$1" resume-last "$2" 2>/dev/null; grep -q "argv=resume .* $3\$" "$4"' _ "$CX" "$G" "$(cx_id 22)" "$CALLS"
rm -f "$CALLS"
for bad in "-C /x" "--cd=/x" "--remote x" "--last" "x"; do
  # shellcheck disable=SC2086 # each case is one or two words
  cx_t "refuse: -- $bad exits 2" sh -c '"$1" resume-last "$2" -- $3 2>/dev/null; test $? = 2' _ "$CX" "$P" "$bad"
done
cx_t "refuse: nothing found exits 1" sh -c '"$1" resume-last "$2" 2>/dev/null; test $? = 1' _ "$CX" "$S/w/none"

# --- an empty slot: no row, never picked or launched, refused by name ----------------------------------------------
E="$S/w/empty"; mkdir -p "$E"; cx_roll "$M" "$E" "$(cx_id 31)" '"cli"' 0
touch "$W/spent" "$PL/spent" "$M/spent" "$M/credits"; "$CX" refresh; b=$("$CX" best); touch "$M/loggedout"; rm -f "$CALLS" "$CALLS.rpc"   # the slot alone answers, on credits
CODEX_ACCOUNT=best "$CX" statusline > /dev/null; CODEX_ACCOUNT=best "$CX" list > /dev/null; [ -e "$CALLS.rpc" ] && b="probed|$b"
b="$b|$("$CX" best)|$("$CX" home best)"; "$CX" resume-last "$E" 2> "$S/es.err"; rc=$?   # all read the snapshot from before
cx_t "empty slot: a snapshot from before the logout never picks it, nor reopens a session there; checked once, never by the status line" sh -c '
  case $1 in "main ("*"|work (nothing usable"*"|$2" | "main ("*"|play (nothing usable"*"|$3") ;; *) exit 1 ;; esac
  test "$4" = 1 && grep -q "main: ~/.codex is not logged in" "$5" && ! grep -q "main has headroom" "$5" && test ! -e "$6" && test "$(grep -cx "$7" "$6.rpc")" = 3' \
  _ "$b" "$W" "$PL" "$rc" "$S/es.err" "$CALLS" "$M"
{ "$CX"; "$CX" --json; "$CX" refresh; "$CX" statusline; "$CX" list; } > "$S/e.out" 2>&1; { "$CX" home main; "$CX" show main; } > "$S/en.err" 2>&1
cx_t "empty slot: no row or note; the legend says so; the status line and list name no account" sh -c '! grep -q "main[:\"]\|│ *▶\|active in" "$1" &&
  grep -q "nothing logged into ~/.codex ·" "$1" && grep -q "^codex unknown acct" "$1"' _ "$S/e.out"
cx_t "empty slot: named, it is refused" test "$(grep -cx "main: ~/.codex is not logged in" "$S/en.err")" = 2
rm "$M/loggedout"; "$CX" refresh; awk -F'\t' -v OFS='\t' -v s=$(($(date +%s) - 1200)) '$2 != "main" { $11 = s } 1' "$SNAP" > "$SNAP.x" && mv "$SNAP.x" "$SNAP"
touch "$M/loggedout" "$W/noreply" "$PL/noreply"; "$CX" refresh; rm "$W/noreply" "$PL/noreply"   # the roster keeps readings older than the slot's
cx_t "empty slot: a logout replaces the slot's row even when every other row is an older one kept" sh -c '"$1" --json --cached > "$2" &&
  ! grep -q "\"main\"" "$2" && grep -q "\"account\":\"work\"" "$2"' _ "$CX" "$S/ek.json"
ne() { env CODEX_ACCOUNTS_ROOT="$S/none" XDG_CACHE_HOME="$S/cache-e" "$CX" "$@"; }
rm "$M/loggedout"; ne refresh; b=$(ne --json --cached); touch "$M/loggedout"; ne refresh; b="$b|$(ne --json --cached)"; ne > "$S/ne.out" 2>&1
echo x > "$S/prompt"; rm -f "$CALLS"; CODEX_ACCOUNT=main CODEX_ACCOUNTS_ROOT="$S/none" XDG_CACHE_HOME="$S/cache-e" "$ROOT/skills/codex/scripts/run-codex.sh" "$S/prompt" "$P" low > /dev/null 2> "$S/nc.err"; rc=$?; rm "$M/loggedout"
cx_t "empty slot alone: the refresh replaces its old row with none; the table says why it is empty" sh -c 'case $(printf %s "$1" | tr -d "[:space:]") in "["*\"main\"*"]|[]") ;; *) exit 1 ;; esac
  grep -q "nothing logged into ~/.codex" "$2"' _ "$b" "$S/ne.out"
cx_t "empty slot alone: a consult on main says why it cannot run there, and starts nothing" sh -c 'test "$1" = 2 &&
  grep -qx "main: ~/.codex is not logged in" "$2" && ! grep -q "argv=exec" "$3"' _ "$rc" "$S/nc.err" "$CALLS"
# Another refresher holds the lock until the wait for it starts sleeping, so no snapshot is ever written.
NL="$S/cache-nl/codex-usage/$(printf '%s' "$S/none" | cksum | cut -d' ' -f1)/refresh.lock"; mkdir -p "$NL" "$S/nlbin"
printf '#!/bin/sh\nrmdir "%s" 2> /dev/null\nexec /bin/sleep "$@"\n' "$NL" > "$S/nlbin/sleep" && chmod +x "$S/nlbin/sleep"
touch "$M/loggedout"; PATH="$S/nlbin:$PATH" CODEX_ACCOUNTS_ROOT="$S/none" XDG_CACHE_HOME="$S/cache-nl" "$CX" resume-last "$E" > /dev/null 2> "$S/nl.err"; rc=$?; rm "$M/loggedout"
cx_t "empty slot, its refresh held by another: no snapshot to offer from, and no shell error" sh -c 'test "$1" = 1 && test ! -e "$3/snapshot.tsv" &&
  grep -q "main: ~/.codex is not logged in" "$2" && ! grep -q "snapshot" "$2"' _ "$rc" "$S/nl.err" "${NL%/*}"
touch "$M/noreply"
cx_t "a slot that does not answer keeps its row and note, and resolves by name" sh -c '"$1" | grep -q "main: no answer from codex app-server" && test "$("$1" home main)" = "$2"' _ "$CX" "$M"
rm -f "$M/noreply" "$M/spent" "$M/credits" "$W/spent" "$PL/spent"

exit "$FAIL"
