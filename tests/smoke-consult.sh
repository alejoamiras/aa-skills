#!/usr/bin/env bash
# Smoke test for the codex, claude and kimi skills' consult scripts (run-*.sh, resume-*.sh, image-codex.sh), each run
# through a skills dir linked the way install.sh links it, under env -i with a temp HOME, TMPDIR and XDG_STATE_HOME.
# PATH holds stub codex, claude and kimi beside the named system tools alone: no caller variable, real CLI,
# codex-usage or claude-usage is reachable, so no login or account is.
# shellcheck disable=SC2016 # literal $… in sh -c bodies
set -uo pipefail
unset CDPATH
export LC_ALL=C

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
S="$(mktemp -d)" && S="$(cd "$S" && pwd -P)" || { echo "FAIL  fixture setup: a temp dir"; exit 1; }
trap '[ -n "${KEEP:-}" ] && echo "kept $S" || rm -rf "$S"' EXIT
SK="$S/home/.claude/skills"
P="$S/prompt.md"
FAIL=0
ENV_BIN=$(command -v env) || { echo "FAIL  fixture setup: env is not on PATH"; exit 1; }

cs_t() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
cs_key() { sed -n "s/^$1=//p" "$2" | tail -n 1; }
# KIMI_MODEL, and the image call's reference image, keep every argument array non-empty: bash 3.2 under set -u refuses
# to expand an empty one.
cs_call() { "$ENV_BIN" -i HOME="$S/home" PATH="$S/bin" TMPDIR="$S/tmp" XDG_STATE_HOME="$S/state" KIMI_MODEL=kimi-code/k3 LC_ALL=C "$@"; }
cs_mode() { printf '%s' "$2" > "$S/mode/$1"; }
cs_files() { [ "$(ls "$1" | tr '\n' ' ')" = "$2 " ]; }
# cs_turn <stdout> <exit> <keys> <dir> <id> <response> <log> <answer>: exit 0, stdout ending in exactly those keys in that
# order, the dir a directory, and the id, response and log as given, the response holding the answer.
cs_turn() {
  local keys
  read -r -a keys <<< "$3"
  [ "$2" -eq 0 ] && [ "$(tail -n "${#keys[@]}" "$1" | sed 's/=.*//' | tr '\n' ' ')" = "$3 " ] && [ -d "$4" ] &&
    [ "$(cs_key "${3%% *}" "$1")" = "$4" ] && [ "$(cs_key SESSION_ID "$1")" = "$5" ] &&
    [ "$(cs_key RESPONSE_FILE "$1")" = "$4/$6" ] && [ "$(cs_key LOG_FILE "$1")" = "$4/$7" ] && grep -qx "$8" "$4/$6"
}

{ mkdir -p "$S/bin" "$S/calls" "$S/mode" "$SK" "$S/tmp" "$S/state" "$S/plain" "$S/repo" "$S/out" &&
  ln -s "$ROOT/skills/codex" "$SK/codex" && ln -s "$ROOT/skills/claude" "$SK/claude" && ln -s "$ROOT/skills/kimi" "$SK/kimi" &&
  printf png > "$S/ref.png" && printf 'Review this.\nSecond line.\n' > "$P" && { printf "You are a subagent. Don't run memo.\n\n"; cat "$P"; } > "$S/sent.md"; } ||
  { echo "FAIL  fixture setup: dirs, skill links and the prompt"; exit 1; }
for c in bash cat head tail grep tr sort wc mktemp mkdir cp find awk diff git jq basename dirname; do
  p=$(command -v "$c") && [[ $p == /* ]] && ln -s "$p" "$S/bin/$c" || { echo "FAIL  fixture setup: $c is not on PATH"; exit 1; }
done
# Optional: run-claude.sh falls back to /proc on Linux, and stock macOS has it.
p=$(command -v uuidgen) && ln -s "$p" "$S/bin/uuidgen"

# Each stub finds the fixture from its own path, since env -i leaves it nothing else.
cat > "$S/bin/codex" << 'STUB' || { echo "FAIL  fixture setup: the codex stub"; exit 1; }
#!/usr/bin/env bash
s="${BASH_SOURCE[0]%/bin/*}"
[[ $1 == --version ]] && { echo "codex-cli 0.169.0"; exit 0; }
printf '%s\n' "$@" > "$s/calls/codex.argv"
cat > "$s/calls/codex.stdin"
sid=0c0dec00-0000-4000-8000-000000000001 out="" dir="" prev=""
for a in "$@"; do
  case $prev in resume) sid=$a ;; -o) out=$a ;; -C) dir=$a ;; esac
  prev=$a
done
m=$(cat "$s/mode/codex" 2> /dev/null)
[[ $m == silent ]] && exit 0
printf '{"type":"thread.started","thread_id":"%s"}\n' "$sid"
if [[ $m == image ]]; then printf png > "$dir/image-1.png" && echo SAVED_PATH=image-1.png > "$out"; else echo "codex answer" > "$out"; fi
STUB
cat > "$S/bin/claude" << 'STUB' || { echo "FAIL  fixture setup: the claude stub"; exit 1; }
#!/usr/bin/env bash
s="${BASH_SOURCE[0]%/bin/*}"
printf '%s\n' "$@" > "$s/calls/claude.argv"
cat > "$s/calls/claude.stdin"
sid="" prev=""
for a in "$@"; do
  [[ $prev == --session-id || $prev == --resume ]] && sid=$a
  prev=$a
done
err=false
[[ $(cat "$s/mode/claude" 2> /dev/null) == error ]] && err=true
printf '{"type":"result","session_id":"%s","result":"claude answer","is_error":%s}\n' "$sid" "$err"
STUB
cat > "$S/bin/kimi" << 'STUB' || { echo "FAIL  fixture setup: the kimi stub"; exit 1; }
#!/usr/bin/env bash
s="${BASH_SOURCE[0]%/bin/*}"
: > "$s/calls/kimi.argv"
sid=session_0c0dec01 prev=""
for a in "$@"; do
  case $a in --prompt=*) printf '%s\n' "${a#--prompt=}" > "$s/calls/kimi.prompt" ;; *) printf '%s\n' "$a" >> "$s/calls/kimi.argv" ;; esac
  [[ $prev == --session ]] && sid=$a
  prev=$a
done
echo "kimi answer"
echo "To resume this session: kimi -r $sid" >&2
case $(cat "$s/mode/kimi" 2> /dev/null) in write) echo x > stray.txt ;; blocked) exit 3 ;; esac
exit 0
STUB
{ chmod 755 "$S/bin/codex" "$S/bin/claude" "$S/bin/kimi" && cs_call git init -q "$S/repo"; } ||
  { echo "FAIL  fixture setup: the stubs and the kimi repo"; exit 1; }

# cs_consult <skill> <cwd> <run's log> <turn N's log> <files after the run> <files after two follow-ups> <capture> <flag>
# A run and two follow-ups (the id by "" from the dir, then by value): each turn's exit, trailer, files and numbering,
# the follow-ups' memo line, and the last turn's prompt as the CLI got it (<capture>) with the id after <flag>.
# Sets D, the run's dir, ID, its session id, and KEYS, the trailer's keys.
cs_consult() {
  local k="$1" x="$SK/$1/scripts" n sid rc
  KEYS="$(printf '%s' "$k" | tr '[:lower:]' '[:upper:]')_DIR SESSION_ID RESPONSE_FILE LOG_FILE"
  [ "$k" = kimi ] && KEYS="$KEYS FILES_CHANGED"
  cs_call "$x/run-$k.sh" "$P" "$2" > "$S/o" 2> "$S/e"; rc=$?
  D=$(cs_key "${KEYS%% *}" "$S/o") ID=$(cs_key SESSION_ID "$S/o")
  cs_t "$k run: exit 0, the trailer last, response.md and $3 in a new dir" cs_turn "$S/o" "$rc" "$KEYS" "$D" "$ID" response.md "$3" "$k answer"
  cs_t "$k run: a session id, and exactly the run's files" sh -c '[ -n "$0" ] && [ "$(ls "$1" | tr "\n" " ")" = "$2 " ]' "$ID" "$D" "$5"
  for n in 1 2; do
    sid=""
    [ "$n" = 2 ] && sid="$ID"
    cs_call "$x/resume-$k.sh" "$sid" "$P" "$D" > "$S/o" 2> "$S/e"; rc=$?
    cs_t "$k resume $n: exit 0, the trailer last, response-$n.md and ${4//N/$n} in the run's dir and session" \
      cs_turn "$S/o" "$rc" "$KEYS" "$D" "$ID" "response-$n.md" "${4//N/$n}" "$k answer"
    cs_t "$k resume $n: followup-$n.md is the memo line, a blank line and the prompt" cmp -s "$S/sent.md" "$D/followup-$n.md"
  done
  cs_t "$k resume: the CLI got that prompt and the run's id after $8" sh -c 'cmp -s "$0" "$1" && [ "$(grep -A 1 -xF -- "$3" "$2" | tail -n 1)" = "$4" ]' \
    "$S/sent.md" "$S/calls/$7" "$S/calls/$k.argv" "$8" "$ID"
  cs_t "$k resume: exactly the run's and the two follow-ups' files" cs_files "$D" "$6"
}

# cs_refusals <skill> <dir of a run with two follow-ups> <an id that dir does not record>: exit 2 (any non-zero with no
# arguments), no stdout, no new dir or follow-up, and no CLI call.
cs_refusals() {
  local k="$1" x="$SK/$1/scripts" n rc
  n=$(ls "$S/tmp" | wc -l)
  rm -f "$S/calls/"*
  cs_call "$x/run-$k.sh" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "$k refuses no arguments" sh -c '[ "$0" -ne 0 ] && [ ! -s "$1" ] && [ -z "$(ls "$2")" ]' "$rc" "$S/o" "$S/calls"
  cs_call "$x/run-$k.sh" "$S/missing.md" "$S/plain" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "$k run refuses a missing prompt file, and makes no dir" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && grep -q "^ERROR: prompt file not found: " "$2" &&
    [ "$(ls "$3" | wc -l)" -eq "$4" ] && [ -z "$(ls "$5")" ]' "$rc" "$S/o" "$S/e" "$S/tmp" "$n" "$S/calls"
  cs_call "$x/resume-$k.sh" "$3" "$P" "$2" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "$k resume refuses an id its dir does not record" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && grep -q "^ERROR: session id mismatch: " "$2" &&
    [ ! -e "$3/followup-3.md" ] && [ -z "$(ls "$4")" ]' "$rc" "$S/o" "$S/e" "$2" "$S/calls"
  cp "$P" "$2/followup-3.md"
  cs_call "$x/resume-$k.sh" "" "$2/followup-3.md" "$2" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "$k resume refuses its turn's own followup file as the prompt, and leaves it" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] &&
    grep -qx "ERROR: the prompt file is this run'\''s own followup-3.md" "$2" && cmp -s "$3" "$4" && [ -z "$(ls "$5")" ]' \
    "$rc" "$S/o" "$S/e" "$P" "$2/followup-3.md" "$S/calls"
  rm -f "$2/followup-3.md"
}

# cs_failed <skill> <mode> <exit> <what>: a run whose CLI does <what> exits <exit> and still ends stdout with the trailer.
cs_failed() {
  local rc keys
  read -r -a keys <<< "$KEYS"
  cs_mode "$1" "$2"
  cs_call "$SK/$1/scripts/run-$1.sh" "$P" "$S/repo" > "$S/o" 2> "$S/e"; rc=$?
  cs_mode "$1" ""
  cs_t "$1 run: $4 exits $3, the trailer still last" sh -c '[ "$0" -eq "$1" ] && [ "$(tail -n "$2" "$3" | sed "s/=.*//" | tr "\n" " ")" = "$4 " ]' \
    "$rc" "$3" "${#keys[@]}" "$S/o" "$KEYS"
}

# --- codex -------------------------------------------------------------------------
cs_consult codex "$S/plain" log.jsonl log.jsonl "codex_home log.jsonl model prompt.md response.md sandbox session_id" \
  "codex_home followup-1.md followup-2.md log.jsonl model prompt.md response-1.md response-2.md response.md sandbox session_id" \
  codex.stdin resume
cs_t "codex run: the prompt is the memo line, a blank line and the prompt" cmp -s "$S/sent.md" "$D/prompt.md"
cs_refusals codex "$D" 0c0dec00-0000-4000-8000-0000000000ff
cs_failed codex silent 1 "an exit 0 with no answer"
cs_mode codex image
cs_call "$SK/codex/scripts/image-codex.sh" "$P" "$S/out" low gpt-5.6-luna "$S/ref.png" > "$S/o" 2> "$S/e"; rc=$?
cs_mode codex ""
cs_t "codex image: exit 0, its six-line trailer last, the saved image named" sh -c '[ "$0" -eq 0 ] && [ "$(tail -n 6 "$1" | sed "s/=.*//" | tr "\n" " ")" = "CODEX_DIR SESSION_ID RESPONSE_FILE LOG_FILE OUT_DIR IMAGE_FILES " ] &&
  [ "$(sed -n "s/^IMAGE_FILES=//p" "$1")" = "$2/image-1.png" ] && [ "$(head -n 1 "$3")" = "You are a subagent. Don'\''t run memo." ]' "$rc" "$S/o" "$S/out" "$S/calls/codex.stdin"

# --- claude ------------------------------------------------------------------------
cs_consult claude "$S/plain" log.json log-N.json "account cwd log.json model prompt.md prompt.original.md response.md role sandbox session_id stderr.log" \
  "account cwd followup-1.md followup-2.md log-1.json log-2.json log.json model prompt.md prompt.original.md response-1.md response-2.md response.md role sandbox session_id stderr-1.log stderr-2.log stderr.log" \
  claude.stdin --resume
cs_t "claude run: the prompt opens with the memo line, then the reviewer framing, and ends with the prompt" sh -c '[ "$(head -n 1 "$0")" = "You are a subagent. Don'\''t run memo." ] &&
  sed -n 2p "$0" | grep -q "^You are being consulted as an independent reviewer" && [ "$(tail -n 2 "$0")" = "$(cat "$1")" ]' "$D/prompt.md" "$P"
cs_refusals claude "$D" 0c0dec00-0000-4000-8000-0000000000ff
cs_failed claude error 1 "a result with is_error true"

# --- kimi --------------------------------------------------------------------------
cs_consult kimi "$S/repo" log.txt log-N.txt "cwd log.txt prompt.md response.md session_id" \
  "cwd followup-1.md followup-2.md log-1.txt log-2.txt log.txt prompt.md response-1.md response-2.md response.md session_id" \
  kimi.prompt --session
cs_t "kimi run: the prompt is the memo line, a blank line and the prompt" cmp -s "$S/sent.md" "$D/prompt.md"
cs_t "kimi resume: a turn that changes nothing in a git cwd is FILES_CHANGED=none" grep -qx FILES_CHANGED=none "$S/o"
cs_refusals kimi "$D" session_other
cs_failed kimi blocked 3 "a blocked turn"
cs_mode kimi write
cs_call "$SK/kimi/scripts/run-kimi.sh" "$P" "$S/repo" > "$S/o" 2> "$S/e"; rc=$?
cs_mode kimi ""
cs_t "kimi run: a write in the cwd is reported as FILES_CHANGED=DETECTED" sh -c '[ "$0" -eq 0 ] && [ "$(tail -n 1 "$1")" = FILES_CHANGED=DETECTED ]' "$rc" "$S/o"

exit "$FAIL"
