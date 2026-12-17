#!/usr/bin/env bash
# Smoke test for `claude-usage last` / `resume-last` (lib/sessions.sh) and `clu resume-last`: a stub
# `claude` on PATH, a throwaway HOME and accounts root, transcripts written by hand. No real login,
# account home or session is touched.
# shellcheck disable=SC2016 # literal $… in sh -c bodies
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CU="$ROOT/bin/claude-usage"
S="$(cd "$(mktemp -d)" && pwd -P)"
cls_pids=()
trap 'for p in ${cls_pids[@]+"${cls_pids[@]}"}; do kill "$p" 2>/dev/null; done; [ -n "${KEEP:-}" ] && echo "kept $S" || rm -rf "$S"' EXIT
export HOME="$S/home" CLAUDE_ACCOUNTS_ROOT="$S/accounts" XDG_CACHE_HOME="$S/cache" XDG_STATE_HOME="$S/state" CLAUDE_USAGE_SKIP_MAIN=1
export TMPDIR="$S/tmp" CALLS="$S/calls" CLAUDE_USAGE_MODEL=sonnet
export PATH="$S/bin:$ROOT/bin:$PATH"
unset CLAUDE_CONFIG_DIR CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_ACCOUNT
mkdir -p "$HOME/.claude" "$TMPDIR" "$S/bin" "$S/w" "$S/jq"
ln -s "$(command -v jq)" "$S/jq/jq"
FAIL=0

cls_t() { local label="$1"; shift; if "$@" >/dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
cls_tn() { local label="$1"; shift; if "$@" >/dev/null 2>&1; then echo "FAIL  $label (expected failure)"; FAIL=1; else echo "ok    $label"; fi; }

cat > "$S/bin/claude" <<'STUB'
#!/usr/bin/env bash
d=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
acct=$(basename "${CLAUDE_CONFIG_DIR:-main}")
[[ $1 == --version ]] && { echo "9.9.9 (Claude Code)"; exit 0; }
if [[ $1 == auth ]]; then
  [[ -f $d/loggedout ]] && { printf '{\n  "loggedIn": false\n}\n'; exit 1; }
  [[ -f $d/authhang ]] && sleep 5
  printf '{\n  "loggedIn": true,\n  "email": "%s@x",\n  "orgId": "org-%s",\n  "subscriptionType": "max"\n}\n' "$acct" "$acct"; exit 0
fi
if [[ " $* " == *" /usage "* ]]; then
  echo "$acct" >> "$CALLS.usage"
  echo "You are currently using your subscription to power your Claude Code usage"
  w=$(cat "$d/week" 2>/dev/null || echo 50); [[ -f $d/spent ]] && w=100
  r=$(cat "$d/reset" 2>/dev/null || echo "Jan 1, 5pm")
  printf '\nCurrent session: 0%% used · resets %s (UTC)\nCurrent week (all models): %s%% used · resets %s (UTC)\n' "$r" "$w" "$r"
  printf 'Current week (Sonnet): 0%% used · resets %s (UTC)\n' "$r"
  exit 0
fi
printf 'dir=%s cwd=%s argv=%s\n' "${CLAUDE_CONFIG_DIR-unset}" "$(pwd -P)" "$*" >> "$CALLS"
STUB
chmod +x "$S/bin/claude"

# A UTC ISO time and a touch -t stamp for <epoch>, under GNU or BSD date.
cls_iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%S.000Z 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%S.000Z; }
cls_touch() { touch -t "$(date -d "@$2" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$2" +%Y%m%d%H%M.%S)" "$1"; }
NOW=$(date +%s)
cls_id() { printf '%08d-0000-4000-8000-%012d' "$1" "$1"; }

# cls_tx <home> <launch folder> <id> <kind> <age in minutes> [<last cwd>] [<mtime age>]
# kind: interactive, crew, headless, unknown, empty, manual (headless, then resumed by hand).
cls_tx() {
  local home=$1 folder=$2 id=$3 kind=$4 e=$((NOW - $5 * 60)) last=${6:-$2} m=$((NOW - ${7:-$5} * 60)) dir f ep=cli origin=human
  dir="$home/projects/${folder//[^A-Za-z0-9]/-}"; mkdir -p "$dir"; f="$dir/$id.jsonl"
  case $kind in crew) origin=peer ;; headless | manual) ep=sdk-cli origin="" ;; unknown) origin="" ;; esac
  {
    jq -cn --arg c "$folder" --arg i "$id" --arg e "$ep" --arg o "$origin" --arg t "$(cls_iso $((e - 60)))" \
      '{type: "user", cwd: $c, sessionId: $i, entrypoint: $e, timestamp: $t, message: {role: "user", content: "hi"}}
       + (if $o == "" then {} else {turnOrigin: $o} end)'
    [[ $kind == empty ]] || jq -cn --arg c "$folder" --arg e "$ep" --arg t "$(cls_iso $((e - 30)))" \
      '{type: "assistant", cwd: $c, entrypoint: $e, timestamp: $t, message: {role: "assistant", content: "ok"}}'
    if [[ $kind == manual ]]; then
      printf '{"type":"progress","data":"%s"}\n' "$(head -c 300000 /dev/zero | tr '\0' x)"
      jq -cn --arg c "$last" --arg t "$(cls_iso "$e")" \
        '{type: "user", cwd: $c, entrypoint: "cli", turnOrigin: "human", timestamp: $t, message: {role: "user", content: "back"}}'
    elif [[ $kind != empty ]]; then
      jq -cn --arg c "$last" --arg e "$ep" --arg t "$(cls_iso "$e")" \
        '{type: "assistant", cwd: $c, entrypoint: $e, timestamp: $t, message: {role: "assistant", content: "done"}}'
    fi
  } > "$f"
  cls_touch "$f" "$m"
}
cls_acct() { mkdir -p "$CLAUDE_ACCOUNTS_ROOT/$1"; }
A="$CLAUDE_ACCOUNTS_ROOT/alpha" B="$CLAUDE_ACCOUNTS_ROOT/bravo"
cls_acct alpha; cls_acct bravo
P="$S/w/proj"; mkdir -p "$P"

# --- last: newest per account, nothing started or written -------------------------------------------------
cls_tx "$A" "$P" "$(cls_id 1)" interactive 90
cls_tx "$B" "$P" "$(cls_id 2)" interactive 30
touch "$S/mark"; sleep 1
PATH="$S/jq:/usr/bin:/bin" "$CU" last "$P" > "$S/last1" 2> "$S/last1.err"; rc=$?
cls_t "last: exit 0 with no claude on PATH" test "$rc" = 0
cls_t "last: the newer account comes first" sh -c 'grep -A1 "^ACCOUNT" "$1" | tail -1 | grep -q "^bravo .*00000002"' _ "$S/last1"
cls_t "last: one row per account" sh -c 'test "$(grep -c "interactive" "$1")" = 2' _ "$S/last1"
cls_t "last: starts nothing" test ! -e "$CALLS"
cls_t "last: writes nothing in the homes" sh -c 'test -z "$(find "$1" "$2" -newer "$3" 2>/dev/null)"' _ "$CLAUDE_ACCOUNTS_ROOT" "$HOME" "$S/mark"

# --- kinds: crew and headless hidden and counted, empty ignored, unknown shown at any age ------------------
Q="$S/w/kinds"; mkdir -p "$Q"
cls_tx "$A" "$Q" "$(cls_id 11)" interactive 100
cls_tx "$A" "$Q" "$(cls_id 12)" crew 50
cls_tx "$A" "$Q" "$(cls_id 13)" headless 40
cls_tx "$A" "$Q" "$(cls_id 14)" empty 10
cls_tx "$A" "$Q" "$(cls_id 15)" unknown 300
cls_tx "$B" "$Q" "$(cls_id 16)" manual 20
"$CU" last "$Q" > "$S/k1" 2>&1
cls_t "kinds: interactive and an older unknown are listed" sh -c 'grep -q "00000011 .*interactive" "$1" && grep -q "00000015 .*unknown?" "$1"' _ "$S/k1"
cls_t "kinds: crew, headless and empty are not listed" sh -c '! grep -qE "00000012|00000013|00000014" "$1"' _ "$S/k1"
cls_t "kinds: two newer hidden sessions counted" grep -q '^2 newer crew or headless' "$S/k1"
cls_t "kinds: a headless session resumed by hand (record over 256 KiB) is the owner's" grep -q '00000016 .*interactive' "$S/k1"
"$CU" last "$Q" --all > "$S/k2" 2>&1
cls_t "kinds: --all shows crew and headless" sh -c 'grep -q "00000012 .*crew" "$1" && grep -q "00000013 .*headless" "$1"' _ "$S/k2"

# --- odd transcripts: a forged frame, a nested turnOrigin, a long last record ------------------------------
OD="$S/w/odd"; mkdir -p "$OD"; OP="$A/projects/${OD//[^A-Za-z0-9]/-}"
cls_tx "$A" "$OD" "$(cls_id 81)" headless 20
cls_tx "$A" "$OD" "$(cls_id 82)" crew 30
printf '\001%s\n{"cwd":"%s","entrypoint":"cli","timestamp":"2099-01-01T00:00:00.000Z"}\n' "$OP/$(cls_id 81).jsonl" "$OD" >> "$OP/$(cls_id 82).jsonl"
cls_touch "$OP/$(cls_id 82).jsonl" $((NOW - 1800))
cls_tx "$A" "$OD" "$(cls_id 83)" crew 25
printf '{"type":"user","toolUseResult":{"turnOrigin":"human"}}\n' >> "$OP/$(cls_id 83).jsonl"
cls_tx "$A" "$OD" "$(cls_id 84)" interactive 10
printf '{"type":"progress","data":"%s"}\n' "$(head -c 300000 /dev/zero | tr '\0' x)" >> "$OP/$(cls_id 84).jsonl"
"$CU" last "$OD" > "$S/od1"
cls_t "odd: a line naming another transcript changes nothing about it" sh -c '! grep -q 00000081 "$1"' _ "$S/od1"
cls_t "odd: a nested turnOrigin does not make a crew session yours" sh -c '! grep -q 00000083 "$1"' _ "$S/od1"
cls_t "odd: a last record with no cwd or time keeps the kind" grep -q '00000084 .*interactive' "$S/od1"
CR="$S/w/col"; mkdir -p "$CR/.claude/worktrees/x-y" "$CR/.claude/worktrees/x_y"
cls_tx "$A" "$CR/.claude/worktrees/x-y" "$(cls_id 85)" interactive 5 "$CR/.claude/worktrees/x_y"
cls_t "odd: folders sharing a project dir open where the session started" sh -c '"$1" last "$2" | grep -q "00000085 .*(opens in $3)"' _ "$CU" "$CR/.claude/worktrees/x_y" "$CR/.claude/worktrees/x-y"
ln -s "$CR" "$S/w/col-alias"; cls_tx "$A" "$CR/.claude/worktrees/x-y" "$(cls_id 86)" interactive 4 "$CR/.claude/worktrees/x_y"
F86="$A/projects/${CR//[^A-Za-z0-9]/-}--claude-worktrees-x-y/$(cls_id 86).jsonl"
sed -i.bak "1s#$CR/#$S/w/col-alias/#" "$F86"; rm -f "$F86.bak"; cls_touch "$F86" $((NOW - 240))
cls_t "odd: a recorded alias of the launch folder opens there too" sh -c '"$1" last "$2" | grep -q "00000086 .*(opens in $3)"' _ "$CU" "$CR/.claude/worktrees/x_y" "$CR/.claude/worktrees/x-y"
JR="$S/r.jsonl:x"; mkdir -p "$JR/jj"; cls_tx "$JR/jj" "$OD" "$(cls_id 87)" interactive 3
cls_t "odd: an accounts root named like a transcript" sh -c 'CLAUDE_ACCOUNTS_ROOT="$1" "$2" last "$3" | grep -q "00000087 .*interactive"' _ "$JR" "$CU" "$OD"
NL="$S/w/nl"; mkdir -p "$NL" "$NL"$'\n'; ln -s "$NL"$'\n' "$S/w/nl-link"; cls_tx "$A" "$NL" "$(cls_id 88)" interactive 3
cls_t "odd: a folder name ending in a newline is refused, never read as its sibling" sh -c '"$1" last "$2" > /dev/null 2>&1; test $? = 2' _ "$CU" "$S/w/nl-link"

# --- folders: one slug for two paths, odd names, nested cwd, a symlinked spelling --------------------------
mkdir -p "$S/w/p-q" "$S/w/p/q" "$S/w/it's a dir"
cls_tx "$A" "$S/w/p-q" "$(cls_id 21)" interactive 60
cls_tx "$A" "$S/w/p/q" "$(cls_id 22)" interactive 50
cls_tx "$A" "$S/w/it's a dir" "$(cls_id 23)" interactive 50
f="$A/projects/${P//[^A-Za-z0-9]/-}/$(cls_id 1).jsonl"
{ printf '{"type":"system","data":{"cwd":"%s"}}\n' "$S/w/p-q"; cat "$f"; } > "$f.n" && mv "$f.n" "$f"
ln -s "$S/w/p-q" "$S/w/alias"
cls_t "folders: p-q lists only its own session" sh -c '"$1" last "$2" > "$3" && grep -q 00000021 "$3" && ! grep -q 00000022 "$3"' _ "$CU" "$S/w/p-q" "$S/f1"
cls_t "folders: p/q lists only its own session" sh -c '"$1" last "$2" > "$3" && grep -q 00000022 "$3" && ! grep -q 00000021 "$3"' _ "$CU" "$S/w/p/q" "$S/f2"
cls_t "folders: a quote and a space in the name" sh -c '"$1" last "$2" | grep -q 00000023' _ "$CU" "$S/w/it's a dir"
cls_t "folders: a nested cwd key is not the session's folder" sh -c '"$1" last "$2" | grep -q 00000001' _ "$CU" "$P"
cls_t "folders: a symlinked spelling of the folder" sh -c '"$1" last "$2" | grep -q 00000021' _ "$CU" "$S/w/alias"
mkdir -p "$S/w/rec"; ln -s "$S/w/rec" "$S/w/rec-alias"
cls_tx "$A" "$S/w/rec" "$(cls_id 24)" interactive 50 "$S/w/rec-alias"
x="$S/w/rec"; sed -i.bak "1s#\"cwd\":\"[^\"]*\"#\"cwd\":\"$S/w/rec-alias\"#" "$A/projects/${x//[^A-Za-z0-9]/-}/$(cls_id 24).jsonl"
cls_t "folders: a session that recorded a symlinked spelling" sh -c '"$1" last "$2" | grep -q 00000024' _ "$CU" "$S/w/rec"

# --- worktrees: a session that moved into one is found from both sides, and opens where it started ---------
R="$S/w/repo"; WT="$R/.claude/worktrees/feat"; mkdir -p "$WT"
cls_tx "$B" "$R" "$(cls_id 31)" interactive 5 "$WT"
cls_tx "$A" "$WT" "$(cls_id 32)" interactive 400 "$WT"
cls_t "worktree: listed inside the worktree, opening in the repo root" sh -c '"$1" last "$2" | grep -q "00000031 .*(opens in $3)"' _ "$CU" "$WT" "$R"
cls_t "worktree: listed in the repo root too" sh -c '"$1" last "$2" | grep -q 00000031' _ "$CU" "$R"
cls_tx "$A" "$R" "$(cls_id 33)" interactive 600 "$WT"
mv "$A/projects/${R//[^A-Za-z0-9]/-}/$(cls_id 33).jsonl" "$A/projects/${WT//[^A-Za-z0-9]/-}/"
cls_t "worktree: a transcript stored under the worktree is listed in the root, opening there" sh -c '"$1" last "$2" --all | grep -q "00000033 .*(opens in $3)"' _ "$CU" "$R" "$WT"

# --- one id in two homes: content decides, never file times -----------------------------------------------
D2="$S/w/dup"; mkdir -p "$D2"
cls_tx "$A" "$D2" "$(cls_id 41)" interactive 20 "$D2" 90
cls_tx "$B" "$D2" "$(cls_id 41)" interactive 60 "$D2" 1
cls_tx "$B" "$D2" "$(cls_id 42)" interactive 120
"$CU" last "$D2" --json > "$S/dup.json"
cls_t "duplicates: listed once, on the copy with the later content" sh -c 'jq -e "map(select(.session_id == \"$2\")) | length == 1 and .[0].account == \"alpha\"" "$1"' _ "$S/dup.json" "$(cls_id 41)"
cls_t "duplicates: the other account shows its next session" sh -c 'jq -e "any(.[]; .account == \"bravo\" and .session_id == \"$2\")" "$1"' _ "$S/dup.json" "$(cls_id 42)"

# --- json and exit codes ------------------------------------------------------------------------------------
"$CU" last "$P" --json > "$S/j1"
cls_t "json: strict JSON with the seven keys" python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); assert r and all(sorted(x)==sorted(["account","key","session_id","kind","last_active_at","running","folder"]) for x in r)' "$S/j1"
mkdir -p "$S/w/none"
cls_t "json: nothing found prints [] and exits 1" sh -c '"$1" last "$2" --json > "$3"; test $? = 1 && test "$(cat "$3")" = "[]"' _ "$CU" "$S/w/none" "$S/none.json"
mkdir -p "$S/nojq"
for c in bash env dirname readlink cat sed awk sort find stat tail head grep cut tr date wc mktemp mkdir rm ls cksum uname; do
  p=$(command -v "$c") && ln -sf "$p" "$S/nojq/$c"
done
cls_t "exit: a missing jq is 2 with one ERROR line" sh -c 'PATH="$4" "$1" last "$2" 2> "$3"; test $? = 2 && test "$(grep -c "^ERROR:" "$3")" = 1' _ "$CU" "$P" "$S/nojq.err" "$S/nojq"
cls_t "exit: a file as the folder is 2" sh -c '"$1" last "$2"; test $? = 2' _ "$CU" "$S/mark"
cls_t "exit: an unknown option is 2" sh -c '"$1" last --bogus; test $? = 2' _ "$CU"

# --- resume-last: opens on the session's account, in its launch folder ---------------------------------------
"$CU" refresh
rm -f "$CALLS"
"$CU" resume-last "$P" 2> "$S/r1.err"
cls_t "resume: the stub ran on the newer session's account" grep -q "^dir=$B cwd=$P argv=--resume $(cls_id 2)\$" "$CALLS"
cls_t "resume: one line names the session, account and folder" grep -q "reopening session 00000002 .* on bravo in $P" "$S/r1.err"
rm -f "$CALLS"; "$CU" resume-last "$WT" 2> /dev/null
cls_t "resume: a worktree session opens in its launch folder" grep -q "^dir=$B cwd=$R argv=--resume $(cls_id 31)\$" "$CALLS"

# --- routing: stay-only ------------------------------------------------------------------------------------
SP="$S/w/spent"; mkdir -p "$SP"
cls_acct charlie; C="$CLAUDE_ACCOUNTS_ROOT/charlie"
cls_tx "$C" "$SP" "$(cls_id 51)" interactive 5
touch "$C/spent"; "$CU" refresh; rm -f "$CALLS"
"$CU" resume-last "$SP" 2> "$S/sp.err"; rc=$?
cls_t "spent: exit 1, nothing started" sh -c 'test "$1" = 1 && test ! -e "$2"' _ "$rc" "$CALLS"
cls_t "spent: names the reset and the command for the best account" sh -c 'grep -q "charlie has no headroom for sonnet; it frees up" "$1" && grep -q "clu =alpha --resume $2\|clu =bravo --resume $2" "$1"' _ "$S/sp.err" "$(cls_id 51)"
touch "$A/spent" "$B/spent"; "$CU" refresh
"$CU" resume-last "$SP" 2> "$S/sp2.err"
cls_t "spent: all spent says so and prints no command" sh -c 'grep -q "no other account has headroom either" "$1" && ! grep -q "clu =" "$1"' _ "$S/sp2.err"
rm -f "$A/spent" "$B/spent" "$C/spent"
touch "$C/loggedout"; "$CU" refresh; rm -f "$CALLS"
cls_t "dead credential: a decoded logout stops with exit 1" sh -c '"$1" resume-last "$2" 2> "$3"; test $? = 1 && grep -q "charlie: logged out" "$3"' _ "$CU" "$SP" "$S/lo.err"
rm -f "$C/loggedout"
MS="$S/w/slot"; mkdir -p "$MS"; cls_tx "$HOME/.claude" "$MS" "$(cls_id 53)" interactive 5; cls_ms() { env -u CLAUDE_USAGE_SKIP_MAIN XDG_CACHE_HOME="$S/cache-ms" "$CU" "$@"; }
cls_ms refresh; touch "$HOME/.claude/loggedout"; rm -f "$CALLS"; cls_ms resume-last "$MS" 2> "$S/ms.err"; rc=$?   # routing reads a snapshot from before the logout
cls_t "empty slot: a slot session stops with exit 1 and the command for a roster account" sh -c 'test "$1" = 1 && grep -q "main: ~/.claude is not logged in" "$2" &&
  grep -q "clu =alpha --resume $4\|clu =bravo --resume $4" "$2" && test ! -e "$3"' _ "$rc" "$S/ms.err" "$CALLS" "$(cls_id 53)"
rm -f "$HOME/.claude/loggedout"
mkdir -p "$CLAUDE_ACCOUNTS_ROOT/tokold"; TK="$CLAUDE_ACCOUNTS_ROOT/tokold"
printf 'fixture-not-a-token' > "$TK/oauth-token"; chmod 600 "$TK/oauth-token"; echo $((NOW - 400 * 86400)) > "$TK/oauth-token.added"
cls_tx "$TK" "$SP" "$(cls_id 52)" interactive 1
cls_t "dead credential: an expired token (observation 0) stops with exit 1" sh -c '"$1" resume-last "$2" 2> "$3"; test $? = 1 && grep -q "tokold: token expired" "$3"' _ "$CU" "$SP" "$S/te.err"
rm -rf "$TK"
SNAP=$(ls "$XDG_CACHE_HOME"/claude-usage/*/snapshot.v5.tsv)
cls_touch "$SNAP" $((NOW - 7200)); rm -f "$CALLS" "$CALLS.usage"
"$CU" resume-last "$SP" 2> "$S/st.err"
cls_t "stale: the snapshot is refreshed before routing" sh -c 'grep -q "refreshing" "$1" && test -s "$2"' _ "$S/st.err" "$CALLS.usage"
awk -F'\t' -v OFS='\t' '$2 == "charlie" { $17 = "no usage data (auth check failed)" } { print }' "$SNAP" > "$SNAP.n" && mv "$SNAP.n" "$SNAP"
rm -f "$CALLS"
"$CU" resume-last "$SP" 2> "$S/un.err"
cls_t "unknown: a failed probe stays and warns" sh -c 'grep -q "headroom on charlie is unknown (no usage data" "$1" && grep -q "argv=--resume $2" "$3"' _ "$S/un.err" "$(cls_id 51)" "$CALLS"

# An auth check that times out is a failed probe, not a logout, and best never picks the account.
RK="$S/ah-root"; mkdir -p "$RK/ah-best" "$RK/ah-ok"; echo 70 > "$RK/ah-ok/week"
ah() { env CLAUDE_ACCOUNTS_ROOT="$RK" XDG_CACHE_HOME="$S/cache-ah" CLAUDE_USAGE_TIMEOUT=1 "$CU" "$@"; }
ah refresh; cls_t "auth timeout: the idle account is best before" test "$(ah resolve best 2>/dev/null)" = ah-best
touch "$RK/ah-best/authhang"; ah refresh; ah --json --cached > "$S/ah.json"
cls_t "auth timeout: noted as a failed check, never as logged out" grep -q '"account":"ah-best".*"note":"no usage data (auth check failed)"' "$S/ah.json"
cls_t "auth timeout: best skips the account whose check failed" test "$(ah resolve best 2>/dev/null)" = ah-ok

# --- refusals: each starts nothing ---------------------------------------------------------------------------
LV="$S/w/live"; mkdir -p "$LV"
cls_tx "$A" "$LV" "$(cls_id 61)" interactive 2
sleep 300 & cls_pids+=($!)
st=$(if [[ -r /proc/$!/stat ]]; then s=$(cat "/proc/$!/stat"); read -r -a fs <<< "${s##*) }"; echo "${fs[19]}"; else LC_ALL=C TZ=UTC ps -o lstart= -p $! | tr -s ' ' | sed 's/^ //;s/ $//'; fi)
mkdir -p "$B/sessions"; jq -n --arg i "$(cls_id 61)" --argjson p "$!" --arg s "$st" '{sessionId: $i, pid: $p, procStart: $s}' > "$B/sessions/$!.json"
rm -f "$CALLS"
cls_t "refuse: a session still running" sh -c '"$1" resume-last "$2" 2> "$3"; test $? = 1 && grep -q "is running" "$3" && test ! -e "$4"' _ "$CU" "$LV" "$S/lv.err" "$CALLS"
cls_t "last: a running session shows as running" sh -c '"$1" last "$2" | grep -q "00000061 .*running"' _ "$CU" "$LV"
rm -f "$B/sessions/$!.json"; mkdir -p "$S/reg"; ln -s "$S/reg" "$A/sessions"
jq -n --arg i "$(cls_id 61)" --argjson p "$!" --arg s "$st" '{sessionId: $i, pid: $p, procStart: $s}' > "$S/reg/$!.json"
cls_t "refuse: a running session registered through a linked sessions dir" sh -c '"$1" resume-last "$2" 2> /dev/null; test $? = 1 && test ! -e "$3"' _ "$CU" "$LV" "$CALLS"
rm -f "$A/sessions" "$S/reg/$!.json"
cls_tx "$A" "$LV" "$(cls_id 62)" interactive 1
cls_t "refuse: a session that starts running during the wait" sh -c '
  lock=$(dirname "$5")/refresh.lock; mkdir "$lock"; touch -t 200001010000 "$5"
  ( sleep 2; cp "$6" "$7"; rmdir "$lock" ) &
  "$1" resume-last "$2" 2> "$3"; rc=$?; wait; rm -f "$7"
  test $rc = 1 && grep -q "started running meanwhile" "$3" && test ! -e "$4"' _ "$CU" "$LV" "$S/lv2.err" "$CALLS" "$SNAP" \
  "$(jq -n --arg i "$(cls_id 62)" --argjson p "$!" --arg s "$st" '{sessionId: $i, pid: $p, procStart: $s}' > "$S/live62.json"; echo "$S/live62.json")" "$B/sessions/x.json"
ON="$S/w/others"; mkdir -p "$ON"
cls_tx "$A" "$ON" "$(cls_id 71)" crew 5
cls_t "refuse: only crew sessions, naming the newest and the command" sh -c '"$1" resume-last "$2" 2> "$3"; test $? = 1 && grep -q "crew 00000071" "$3" && grep -q "clu =alpha --resume" "$3"' _ "$CU" "$ON" "$S/on.err"
for bad in "--resume=$(cls_id 1)" "--model --resume=$(cls_id 1)" "--model=" "--continue" "x"; do
  # shellcheck disable=SC2086 # each case is one or two words
  cls_t "refuse: -- $bad exits 2" sh -c '"$1" resume-last "$2" -- $3 2>/dev/null; test $? = 2' _ "$CU" "$P" "$bad"
done
RL="$S/rel"; mkdir -p "$RL/bin" "$P/bin"; ln -s "$CU" "$RL/bin/claude-usage"
printf '#!/bin/sh\ntouch "%s/decoy"\n' "$S" > "$P/bin/claude"; cp "$P/bin/claude" "$P/bin/claude-usage"; chmod +x "$P/bin/claude" "$P/bin/claude-usage"
rm -f "$CALLS"
cls_t "planted: a relative \$0 and PATH never run files in the folder" sh -c 'cd "$1" && PATH="bin:$PATH" bin/claude-usage resume-last "$2" 2>/dev/null; test ! -e "$3/decoy" && grep -q "argv=--resume" "$4"' _ "$RL" "$P" "$S" "$CALLS"
rm -rf "${P:?}/bin"

# --- clu ---------------------------------------------------------------------------------------------------
rm -f "$CALLS"; "$ROOT/bin/clu" resume-last "$P" 2>/dev/null
cls_t "clu: adds the bypass" grep -q "argv=--resume $(cls_id 2) --dangerously-skip-permissions" "$CALLS"
rm -f "$CALLS"; "$ROOT/bin/clu" resume-last "$P" -- --permission-mode plan 2>/dev/null
cls_t "clu: a permission mode drops the bypass" sh -c 'grep -q "argv=--resume $2 --permission-mode=plan$" "$1"' _ "$CALLS" "$(cls_id 2)"

exit "$FAIL"
