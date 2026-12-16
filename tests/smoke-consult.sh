#!/usr/bin/env bash
# Smoke test for the codex, claude and kimi skills' consult scripts (run-*.sh, resume-*.sh, image-codex.sh), each run
# through a skills dir linked the way install.sh links it, under env -i with a temp HOME, TMPDIR and XDG_STATE_HOME. Consult
# dirs land under the fixture HOME's .cache/consult, never in TMPDIR.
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
U=0c0dec00-0000-4000-8000-0000000000ff
FAIL=0
ENV_BIN=$(command -v env) || { echo "FAIL  fixture setup: env is not on PATH"; exit 1; }

cs_t() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
cs_key() { sed -n "s/^$1=//p" "$2" | tail -n 1; }
# git stops at the fixture and reads no system config, so a fixture made inside some checkout never reaches it.
cs_call() {
  "$ENV_BIN" -i HOME="$S/home" PATH="$S/bin" TMPDIR="$S/tmp" XDG_STATE_HOME="$S/state" GIT_CEILING_DIRECTORIES="$S" GIT_CONFIG_NOSYSTEM=1 \
    LC_ALL=C "$@"
}
cs_mode() { printf '%s' "$2" > "$S/mode/$1"; }
cs_files() { [ "$(ls "$1" | tr '\n' ' ')" = "$2 " ]; }
CR="$S/home/.cache/consult"
cs_dirs() { ls "$CR" 2> /dev/null | wc -l; }
# cs_placed <stdout> <key> <call>: silent when the dir the trailer's <key> names is a real dir directly under the fixture's
# consult root, where every script must put it on every platform; otherwise a FAIL line naming <call>.
cs_placed() {
  local d
  d=$(cs_key "$2" "$1")
  [[ $d == "$CR/"?* && ${d%/*} == "$CR" && $(cd "$d" 2> /dev/null && pwd -P) == "$d" ]] && return 0
  echo "FAIL  $3: its trailer's dir '$d' is not one under the fixture's consult root"; FAIL=1; return 1
}
# cs_turn <stdout> <exit> <keys> <dir> <id> <response> <log> <answer>: exit 0, stdout ending in exactly those keys in that
# order, the dir a directory, and the id, response and log as given, the response holding the answer.
cs_turn() {
  local keys
  read -r -a keys <<< "$3"
  [ "$2" -eq 0 ] && [ "$(tail -n "${#keys[@]}" "$1" | sed 's/=.*//' | tr '\n' ' ')" = "$3 " ] && [ -d "$4" ] &&
    [ "$(cs_key "${3%% *}" "$1")" = "$4" ] && [ "$(cs_key SESSION_ID "$1")" = "$5" ] &&
    [ "$(cs_key RESPONSE_FILE "$1")" = "$4/$6" ] && [ "$(cs_key LOG_FILE "$1")" = "$4/$7" ] && grep -qx "$8" "$4/$6"
}

# claude is reached through a link to a link, as a roster account's skill link is.
{ mkdir -p "$S/bin" "$S/calls" "$S/mode" "$SK" "$S/home/.agents/skills" "$S/tmp" "$S/state" "$S/plain" "$S/repo" "$S/out" &&
  ln -s "$ROOT/skills/codex" "$SK/codex" && ln -s "$ROOT/skills/kimi" "$SK/kimi" &&
  ln -s "$ROOT/skills/claude" "$S/home/.agents/skills/claude" && ln -s "$S/home/.agents/skills/claude" "$SK/claude" &&
  printf png > "$S/ref.png" && printf 'Review this.\nSecond line.\n' > "$P" && { printf "You are a subagent. Don't run memo.\n\n"; cat "$P"; } > "$S/sent.md"; } ||
  { echo "FAIL  fixture setup: dirs, skill links and the prompt"; exit 1; }
for c in bash cat head tail grep tr sort wc mktemp mkdir cp find awk diff git jq basename dirname ls rm touch readlink; do
  p=$(command -v "$c") && [[ $p == /* ]] && ln -s "$p" "$S/bin/$c" || { echo "FAIL  fixture setup: $c is not on PATH"; exit 1; }
done
# Optional: run-claude.sh falls back to /proc on Linux, and stock macOS has it.
p=$(command -v uuidgen) && ln -s "$p" "$S/bin/uuidgen"

# Each stub finds the fixture from its own path, since env -i leaves it nothing else.
cat > "$S/bin/codex" << 'STUB' || { echo "FAIL  fixture setup: the codex stub"; exit 1; }
#!/usr/bin/env bash
s="${BASH_SOURCE[0]%/bin/*}"
v=$(cat "$s/mode/codex-version" 2> /dev/null)
[[ $1 == --version ]] && { echo "${v:-0.169.0}" >> "$s/calls/codex.version"; echo "codex-cli ${v:-0.169.0}"; exit 0; }
printf '%s\n' "$@" > "$s/calls/codex.argv"
ir=no
for a in "$@"; do [[ $a == --ignore-rules ]] && ir=yes; done
printf '%s %s\n' "$ir" "$2" >> "$s/calls/codex.calls"
pwd -P > "$s/calls/codex.cwd"
export -p > "$s/calls/codex.env"
cat > "$s/calls/codex.stdin"
sid=0c0dec00-0000-4000-8000-000000000001 out="" dir="" prev=""
for a in "$@"; do
  case $prev in resume) sid=$a ;; -o) out=$a ;; -C) dir=$a ;; esac
  prev=$a
done
m=$(cat "$s/mode/codex" 2> /dev/null)
[[ $m == silent ]] && exit 0
printf '{"type":"thread.started","thread_id":"%s"}\n' "$sid"
[[ $m == fail ]] && exit 1
[[ $m == unsupported ]] && { echo '{"type":"error","message":"The model is not supported when using Codex with a ChatGPT account."}'; exit 1; }
if [[ $m == image ]]; then printf png > "$dir/image-1.png" && echo SAVED_PATH=image-1.png > "$out"; else echo "codex answer" > "$out"; fi
STUB
cat > "$S/bin/claude" << 'STUB' || { echo "FAIL  fixture setup: the claude stub"; exit 1; }
#!/usr/bin/env bash
s="${BASH_SOURCE[0]%/bin/*}"
printf '%s\n' "$@" > "$s/calls/claude.argv"
export -p > "$s/calls/claude.env"
printf '%s' "${CLAUDE_CODE_EFFORT_LEVEL-unset}" > "$s/calls/claude.effort"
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
pwd -P > "$s/calls/kimi.pwd"
export -p > "$s/calls/kimi.env"
: > "$s/calls/kimi.argv"
printf '%s' "${KIMI_MODEL_THINKING_EFFORT-unset}" > "$s/calls/kimi.effort"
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
# Sets D, the run's dir, ID, its session id, and KEYS, the trailer's keys; fails when the run names no dir in the fixture.
cs_consult() {
  local k="$1" x="$SK/$1/scripts" n sid rc
  KEYS="$(printf '%s' "$k" | tr '[:lower:]' '[:upper:]')_DIR SESSION_ID RESPONSE_FILE LOG_FILE"
  [ "$k" = kimi ] && KEYS="$KEYS FILES_CHANGED"
  cs_call "$x/run-$k.sh" "$P" "$2" > "$S/o" 2> "$S/e"; rc=$?
  D=$(cs_key "${KEYS%% *}" "$S/o") ID=$(cs_key SESSION_ID "$S/o")
  cs_placed "$S/o" "${KEYS%% *}" "$k run (its other checks skipped)" || return 1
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

# cs_refusals <skill> <dir of a run with two follow-ups> <an id that dir does not record>: exit 2, no stdout, no new dir or
# follow-up, and no prompt reaching the CLI (run-codex.sh asks its version first).
cs_refusals() {
  local k="$1" x="$SK/$1/scripts" n rc
  n=$(cs_dirs)
  rm -f "$S/calls/"*
  cs_call "$x/run-$k.sh" "$S/missing.md" "$S/plain" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "$k run refuses a missing prompt file, and makes no dir" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && grep -q "^ERROR: prompt file not found: " "$2" &&
    [ "$(ls "$3" | wc -l)" -eq "$4" ] && [ ! -e "$5" ]' "$rc" "$S/o" "$S/e" "$CR" "$n" "$S/calls/$k.argv"
  cs_call "$x/resume-$k.sh" "$3" "$P" "$2" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "$k resume refuses an id its dir does not record" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && grep -q "^ERROR: session id mismatch: " "$2" &&
    [ ! -e "$3/followup-3.md" ] && [ ! -e "$4" ]' "$rc" "$S/o" "$S/e" "$2" "$S/calls/$k.argv"
  cs_call "$x/resume-$k.sh" "not an id" "$P" "$2" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "$k resume refuses a malformed id" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && grep -q "^ERROR: session id does not look like .*: not an id$" "$2" &&
    [ ! -e "$3/followup-3.md" ] && [ ! -e "$4" ]' "$rc" "$S/o" "$S/e" "$2" "$S/calls/$k.argv"
  mkdir -m 700 "$CR/$k-nosid000"
  cs_call "$x/resume-$k.sh" "" "$P" "$CR/$k-nosid000" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "$k resume refuses no id when its dir records none" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && grep -q "^ERROR: no session id supplied and no " "$2" &&
    [ -z "$(ls "$3")" ] && [ ! -e "$4" ]' "$rc" "$S/o" "$S/e" "$CR/$k-nosid000" "$S/calls/$k.argv"
  rmdir "$CR/$k-nosid000"
  cp "$P" "$2/followup-3.md"
  cs_call "$x/resume-$k.sh" "" "$2/followup-3.md" "$2" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "$k resume refuses its turn's own followup file as the prompt, and leaves it" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] &&
    grep -qx "ERROR: the prompt file is this run'\''s own followup-3.md" "$2" && cmp -s "$3" "$4" && [ ! -e "$5" ]' \
    "$rc" "$S/o" "$S/e" "$P" "$2/followup-3.md" "$S/calls/$k.argv"
  rm -f "$2/followup-3.md"
}

# cs_no_lib <tree>: each of the seven scripts in <tree>/skills exits 2 with one stderr line naming lib/consult.sh by its
# relative path, no stdout and no CLI call at all.
cs_no_lib() {
  local f rc
  for f in codex/scripts/run-codex.sh codex/scripts/resume-codex.sh codex/scripts/image-codex.sh claude/scripts/run-claude.sh \
    claude/scripts/resume-claude.sh kimi/scripts/run-kimi.sh kimi/scripts/resume-kimi.sh; do
    rm -f "$S/calls/"*
    cs_call "$1/skills/$f" "$P" "$S/plain" > "$S/o" 2> "$S/e"; rc=$?
    [ "$rc" -eq 2 ] && [ ! -s "$S/o" ] && [ -z "$(ls "$S/calls")" ] && [ "$(wc -l < "$S/e")" -eq 1 ] &&
      grep -qx "ERROR: lib/consult.sh is missing, unreadable, a symlink or not yours: these scripts run from a clone of the repository" "$S/e" ||
      return 1
  done
}

# cs_failed <skill> <mode> <exit> <what>: a run whose CLI does <what> exits <exit> and still ends stdout with the trailer.
cs_failed() {
  local rc keys
  read -r -a keys <<< "$KEYS"
  cs_mode "$1" "$2"
  cs_call "$SK/$1/scripts/run-$1.sh" "$P" "$S/repo" > "$S/o" 2> "$S/e"; rc=$?
  cs_mode "$1" ""
  cs_placed "$S/o" "${KEYS%% *}" "$1 run: $4"
  cs_t "$1 run: $4 exits $3, the trailer still last" sh -c '[ "$0" -eq "$1" ] && [ "$(tail -n "$2" "$3" | sed "s/=.*//" | tr "\n" " ")" = "$4 " ]' \
    "$rc" "$3" "${#keys[@]}" "$S/o" "$KEYS"
}

# --- codex -------------------------------------------------------------------------
rm -f "$S/calls/codex.calls"
if cs_consult codex "$S/plain" log.jsonl log.jsonl "codex_home cwd log.jsonl model prompt.md response.md sandbox session_id" \
  "codex_home cwd followup-1.md followup-2.md log.jsonl model prompt.md response-1.md response-2.md response.md sandbox session_id" \
  codex.stdin resume; then
  cs_t "codex run: the prompt is the memo line, a blank line and the prompt" cmp -s "$S/sent.md" "$D/prompt.md"
  cs_t "codex: the run and both resumes pass --ignore-rules, and the resume runs from the cwd the run recorded" sh -c '
    [ "$(cut -d" " -f1 "$0" | tr "\n" " ")" = "yes yes yes " ] && [ "$(cut -d" " -f2 "$0" | tr "\n" " ")" = "--json resume resume " ] &&
    [ "$(cat "$1")" = "$2" ] && [ "$(cat "$3/cwd")" = "$2" ]' "$S/calls/codex.calls" "$S/calls/codex.cwd" "$S/plain" "$D"
  CXD="$D"
  cs_refusals codex "$D" "$U"
fi
cs_failed codex silent 1 "an exit 0 with no answer"
# model|version below the floor|floor|fallback the refusal names; each passed as the 5th argument, so no row rests on a default
while IFS='|' read -r m below floor older; do
  a=(high read-only "$m")
  rm -f "$S/calls/"*
  cs_mode codex-version "$below"
  cs_call "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain" ${a[@]+"${a[@]}"} > "$S/o" 2> "$S/e"; rc=$?
  cs_t "codex run refuses $m on CLI $below, naming the floor and the fallback, before any prompt" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] &&
    grep -qxF "ERROR: $4 needs Codex CLI >= $5 (found $6): update the Codex CLI to >= $5, or pass $7" "$2" && [ ! -e "$3" ]' \
    "$rc" "$S/o" "$S/e" "$S/calls/codex.argv" "$m" "$floor" "$below" "$older"
  rm -f "$S/calls/"*
  cs_mode codex-version "$floor"
  cs_call "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain" ${a[@]+"${a[@]}"} > "$S/o" 2> "$S/e"; rc=$?
  cs_t "codex run: $m runs on CLI $floor" sh -c '[ "$0" -eq 0 ] && [ "$(cat "$1")" = "$4" ] && [ "$(grep -A 1 -xF -- -m "$2" | tail -n 1)" = "$3" ]' \
    "$rc" "$S/calls/codex.version" "$S/calls/codex.argv" "$m" "$floor"
done << 'ROWS'
gpt-6.2-sol|0.165.0|0.166.0|gpt-6.1-sol (CLI >= 0.159.1; below that, gpt-6-astra)
gpt-6.2-astra|0.165.0|0.166.0|gpt-6-astra
gpt-6.3-astra|0.177.0|0.177.1|gpt-6.2-astra (CLI >= 0.166.0; below that, gpt-6-astra)
ROWS
# The last row's run left a dir that records gpt-6.3-astra.
D63=$(cs_key CODEX_DIR "$S/o")
rm -f "$S/calls/"*
cs_mode codex-version 0.177.0
cs_call "$SK/codex/scripts/resume-codex.sh" "" "$P" "$D63" > "$S/o" 2> "$S/e"; rc=$?
cs_t "codex resume refuses its recorded gpt-6.3-astra on CLI 0.177.0, before any follow-up" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] &&
  grep -qxF "ERROR: gpt-6.3-astra needs Codex CLI >= 0.177.1 (found 0.177.0): update the Codex CLI to >= 0.177.1, or pass gpt-6.2-astra (CLI >= 0.166.0; below that, gpt-6-astra)" "$2" &&
  [ ! -e "$3/followup-1.md" ] && [ ! -e "$4" ]' "$rc" "$S/o" "$S/e" "$D63" "$S/calls/codex.argv"
cs_call "$SK/codex/scripts/resume-codex.sh" "" "$P" "$D63" high gpt-6.2-astra > "$S/o" 2> "$S/e"; rc=$?
cs_t "codex resume: a named gpt-6.2-astra runs on CLI 0.177.0 in that dir" sh -c '[ "$0" -eq 0 ] && [ "$(grep -A 1 -xF -- -m "$1" | tail -n 1)" = gpt-6.2-astra ]' \
  "$rc" "$S/calls/codex.argv"
cs_mode codex-version 0.177.1
cs_mode codex unsupported
cs_call "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain" high read-only gpt-6.3-astra > "$S/o" 2> "$S/e"; rc=$?
cs_t "codex run: a 400 at the floor names the rollout and the fallback" sh -c '[ "$0" -eq 1 ] && grep -qxF "HINT: Codex CLI 0.177.1 meets gpt-6.3-astra'\''s floor (0.177.1), so this account cannot run it yet: it is outside the model'\''s staged rollout, or its plan lacks the model. Pass gpt-6.2-astra instead." "$1"' \
  "$rc" "$S/e"
cs_call "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain" high read-only gpt-6.2-sll > "$S/o" 2> "$S/e"; rc=$?
cs_t "codex run: a 400 on an unknown slug points at the slug, not a rollout" sh -c '[ "$0" -eq 1 ] && grep -q "^HINT: this CLI and account cannot run gpt-6.2-sll. .*the slug" "$1"' "$rc" "$S/e"
cs_call "$SK/codex/scripts/resume-codex.sh" "" "$P" "$D63" > "$S/o" 2> "$S/e"; rc=$?
cs_t "codex resume: a 400 at the floor names the rollout and the fallback" sh -c '[ "$0" -eq 1 ] && grep -qxF "HINT: Codex CLI 0.177.1 meets gpt-6.3-astra'\''s floor (0.177.1), so this account cannot run it yet: it is outside the model'\''s staged rollout, or its plan lacks the model. Pass gpt-6.2-astra instead." "$1"' "$rc" "$S/e"
cs_mode codex fail
cs_call "$SK/codex/scripts/resume-codex.sh" "" "$P" "$D63" high gpt-6.2-astra > "$S/o" 2> "$S/e"; rc=$?
cs_t "codex resume: a later failure without the 400 prints no hint from an earlier turn's" sh -c '[ "$0" -eq 1 ] && ! grep -q "^HINT:" "$1"' "$rc" "$S/e"
cs_mode codex ""
chmod 200 "$D63/log.jsonl"
cs_call "$SK/codex/scripts/resume-codex.sh" "" "$P" "$D63" high gpt-6.2-astra > "$S/o" 2> "$S/e"; rc=$?
chmod 600 "$D63/log.jsonl"
cs_t "codex resume: a log it cannot read does not stop the turn" sh -c '[ "$0" -eq 0 ] && grep -qx "codex answer" "$(sed -n "s/^RESPONSE_FILE=//p" "$1")"' "$rc" "$S/o"
(cd "$CR" && cs_call "$SK/codex/scripts/resume-codex.sh" "" "$P" "${D63##*/}" high gpt-6.2-astra) > "$S/o" 2> "$S/e"; rc=$?
cs_t "codex resume: a relative codex-dir still names that dir after the cd into its tree" sh -c '[ "$0" -eq 0 ] && grep -qxF "CODEX_DIR=$1" "$2" &&
  grep -qx "codex answer" "$(sed -n "s/^RESPONSE_FILE=//p" "$2")"' "$rc" "$D63" "$S/o"
cs_mode codex-version 0.177.0
n=$(ls "$S/tmp" | wc -l)
cs_call CODEX_MODEL=gpt-6.3-astra "$SK/codex/scripts/resume-codex.sh" "$U" "$P" > "$S/o" 2> "$S/e"; rc=$?
cs_t "codex resume: a UUID alone on CODEX_MODEL=gpt-6.3-astra is refused on CLI 0.177.0, making no dir" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] &&
  grep -q "^ERROR: gpt-6.3-astra needs Codex CLI >= 0.177.1 (found 0.177.0)" "$2" && [ "$(ls "$3" | wc -l)" -eq "$4" ]' "$rc" "$S/o" "$S/e" "$S/tmp" "$n"
cs_mode codex-version ""
cs_mode codex image
cs_call "$SK/codex/scripts/image-codex.sh" "$P" "$S/out" > "$S/o" 2> "$S/e"; rc=$?
cs_placed "$S/o" CODEX_DIR "codex image"
cs_t "codex image: exit 0, its six-line trailer last, the saved image named" sh -c '[ "$0" -eq 0 ] && [ "$(tail -n 6 "$1" | sed "s/=.*//" | tr "\n" " ")" = "CODEX_DIR SESSION_ID RESPONSE_FILE LOG_FILE OUT_DIR IMAGE_FILES " ] &&
  [ "$(sed -n "s/^IMAGE_FILES=//p" "$1")" = "$2/image-1.png" ] && [ "$(head -n 1 "$3")" = "You are a subagent. Don'\''t run memo." ]' "$rc" "$S/o" "$S/out" "$S/calls/codex.stdin"
cs_call "$SK/codex/scripts/image-codex.sh" "$P" "$S/out" low gpt-5.6-luna "$S/ref.png" > "$S/o" 2> "$S/e"; rc=$?
cs_mode codex ""
cs_placed "$S/o" CODEX_DIR "codex image with a reference"
cs_t "codex image: a reference image reaches the CLI after -i" sh -c '[ "$0" -eq 0 ] && [ "$(grep -A 1 -xF -- -i "$1" | tail -n 1)" = "$2" ]' "$rc" "$S/calls/codex.argv" "$S/ref.png"
mkdir -p "$S/home/.codex/sessions/2026" &&
  printf '{"type":"session_meta","payload":{"id":"%s","cwd":"%s"}}\n' "$U" "$S/plain" > "$S/home/.codex/sessions/2026/rollout-0-$U.jsonl"
cs_call "$SK/codex/scripts/resume-codex.sh" "$U" "$P" > "$S/o" 2> "$S/e"; rc=$?
cs_placed "$S/o" CODEX_DIR "codex resume into a fresh dir"
cs_t "codex resume: a UUID alone resumes in a fresh dir on the home that holds its rollout, from the session's cwd" sh -c '[ "$0" -eq 0 ] &&
  [ "$(sed -n "s/^SESSION_ID=//p" "$1")" = "$2" ] && [ "$(cat "$(sed -n "s/^CODEX_DIR=//p" "$1")/codex_home")" = "$3" ] && [ "$(cat "$4")" = "$5" ]' \
  "$rc" "$S/o" "$U" "$S/home/.codex" "$S/calls/codex.cwd" "$S/plain"
# A .codex entry in the cwd's tree or at its clone's root would configure Codex from the repository: refused before any
# prompt and before a dir exists.
# cs_nocodex <label> <ERROR: line's start> <call...>: exit 2, no stdout, that one ERROR: line, no prompt sent, no new dir.
cs_nocodex() {
  local label=$1 err=$2 n rc
  shift 2
  n=$(cs_dirs)
  rm -f "$S/calls/"*
  cs_call "$@" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "$label" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && [ "$(wc -l < "$2")" -eq 1 ] && grep -q "^ERROR: $3" "$2" && [ ! -e "$4" ] &&
    [ "$(ls "$5" | wc -l)" -eq "$6" ]' "$rc" "$S/o" "$S/e" "$err" "$S/calls/codex.argv" "$CR" "$n"
}
GI=(-c user.name=s -c user.email=s@s.invalid)
{ cs_call git init -q "$S/cx" && cs_call git -C "$S/cx" "${GI[@]}" commit -q --allow-empty -m i &&
  cs_call git -C "$S/cx" worktree add -q "$S/cx/wt" 2> /dev/null && mkdir -p "$S/cx/sub" "$S/cx/.codex"; } ||
  { echo "FAIL  fixture setup: a clone with a linked worktree"; exit 1; }
cs_nocodex "codex run refuses a cwd below a .codex at its tree's top" "$S/cx holds a .codex entry" \
  "$SK/codex/scripts/run-codex.sh" "$P" "$S/cx/sub"
cs_nocodex "codex run refuses a linked worktree whose clone's root holds a .codex" "$S/cx, the clone's root, holds a .codex entry" \
  "$SK/codex/scripts/run-codex.sh" "$P" "$S/cx/wt"
cs_nocodex "codex image refuses an out dir below a .codex at its tree's top" "$S/cx holds a .codex entry" \
  "$SK/codex/scripts/image-codex.sh" "$P" "$S/cx/sub/new"
cs_t "codex image: that refusal creates no out dir" test ! -e "$S/cx/sub/new"
cs_foreign() {
  local k rc
  for k in codex claude kimi; do
    mkdir -m 700 "$S/$k-outside1" && { [ "$k" = kimi ] && printf session_0c0dec01 || printf '%s' "$U"; } > "$S/$k-outside1/session_id" || return 1
    rm -f "$S/calls/"*
    cs_call "$SK/$k/scripts/resume-$k.sh" "" "$P" "$S/$k-outside1" > "$S/o" 2> "$S/e"; rc=$?
    [ "$rc" -eq 2 ] && grep -q "^ERROR: not a $k consult dir" "$S/e" && [ ! -e "$S/calls/$k.argv" ] || return 1
  done
  mkdir -m 700 "$CR/codex-linked00" && printf '%s' "$U" > "$CR/codex-linked00/session_id" && ln -s "$S/plain" "$CR/codex-linked00/cwd" || return 1
  cs_call "$SK/codex/scripts/resume-codex.sh" "" "$P" "$CR/codex-linked00" > "$S/o" 2> "$S/e"; rc=$?
  rm -r "${CR:?}/codex-linked00"
  [ "$rc" -eq 2 ] && grep -q "^ERROR: not a codex consult dir" "$S/e" && [ ! -e "$S/calls/codex.argv" ]
}
cs_t "resumes refuse a dir outside the consult root, and one holding a link" cs_foreign
rm -f "$S/calls/"*
cs_call "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain" high danger-full-access > "$S/o" 2> "$S/e"; rc=$?
cs_t "codex run refuses a sandbox that is not read-only, workspace-write or approve-for-me, before any CLI call" sh -c '[ "$0" -eq 2 ] &&
  [ ! -s "$1" ] && grep -q "^ERROR: sandbox must be " "$2" && [ -z "$(ls "$3")" ]' "$rc" "$S/o" "$S/e" "$S/calls"
cs_call "$SK/codex/scripts/image-codex.sh" "$P" "$S/plain/.Codex/assets" > "$S/o" 2> "$S/e"; rc=$?
cs_t "codex image refuses an out dir through a .codex in any case, and creates none" sh -c '[ "$0" -eq 2 ] && [ ! -e "$1" ]' "$rc" "$S/plain/.Codex"
mkdir -p "$S/dd/sub/.codex" "$S/u/.codex" "$S/al-clean" "$S/dirty/x" && ln -s "$S/al-clean" "$S/al" && cs_call git init -q "$S/u/.codex" ||
  { echo "FAIL  fixture setup: image out dirs"; exit 1; }
cs_call "$SK/codex/scripts/image-codex.sh" "$P" "$S/dd/new/../sub/assets" > "$S/o" 2> "$S/e"; rc=$?
cs_t "codex image refuses a .. in the out dir, and creates nothing" sh -c '[ "$0" -eq 2 ] && [ ! -e "$1/new" ] && [ ! -e "$1/sub/assets" ]' "$rc" "$S/dd"
rm -f "$S/calls/"*
(cd "$S/u/.codex" && cs_call "$SK/codex/scripts/image-codex.sh" "$P" assets) > "$S/o" 2> "$S/e"; rc=$?
cs_t "codex image refuses a relative out dir inside a repository named .codex" sh -c '[ "$0" -eq 2 ] && [ ! -e "$1" ] && [ ! -e "$2" ]' "$rc" \
  "$S/u/.codex/assets" "$S/calls/codex.argv"
mkdir -p "$S/cl" "$S/lk" "$S/nl/out" "$S/nl/out"$'\n' && ln -s "$S/cl" "$S/lk/.CoDeX" && ln -s "$S/nl/out"$'\n' "$S/nl/alias" &&
  mkdir -m 700 "$CR/codex-nlcwd000" && printf '%s' "$U" > "$CR/codex-nlcwd000/session_id" && : > "$CR/codex-nlcwd000/codex_home" &&
  printf '%s' "$S/nl/out"$'\n' > "$CR/codex-nlcwd000/cwd" ||
  { echo "FAIL  fixture setup: aliased out dirs"; exit 1; }
cs_call "$SK/codex/scripts/image-codex.sh" "$P" "$S/lk/.CoDeX/assets" > "$S/o" 2> "$S/e"; rc=$?
cs_t "codex image refuses an out path typed through a .codex alias, whatever it points to" sh -c '[ "$0" -eq 2 ] && [ ! -e "$1" ]' "$rc" "$S/cl/assets"
cs_nocodex "codex run refuses a cwd holding a newline" "a path holding a newline" "$SK/codex/scripts/run-codex.sh" "$P" "$S/nl/out"$'\n'
cs_nocodex "codex image refuses an out dir holding a newline as typed" "a path holding a newline" "$SK/codex/scripts/image-codex.sh" "$P" "$S/nl/out"$'\n/assets'
cs_nocodex "codex image refuses an out dir holding a newline once resolved" "a path holding a newline" "$SK/codex/scripts/image-codex.sh" "$P" "$S/nl/alias/assets"
cs_t "codex image: those refusals create no out dir" sh -c '[ ! -e "$0/assets" ] && [ ! -e "$1/assets" ]' "$S/nl/out"$'\n' "$S/nl/out"
cs_nocodex "codex resume refuses a recorded cwd holding a newline" "a path holding a newline" "$SK/codex/scripts/resume-codex.sh" "" "$P" "$CR/codex-nlcwd000"
rm -r "${CR:?}/codex-nlcwd000"
mkdir -m 700 "$CR/kimi-nlsib000" "$CR/kimi-nlsib000"$'\n' || { echo "FAIL  fixture setup: a resume dir and its newline sibling"; exit 1; }
cs_call "$SK/kimi/scripts/resume-kimi.sh" session_nl "$P" "$CR/kimi-nlsib000"$'\n' > "$S/o" 2> "$S/e"; rc=$?
cs_t "kimi resume refuses a dir holding a newline, and writes nothing into the dir without it" sh -c '[ "$0" -eq 2 ] &&
  [ "$(wc -l < "$1")" -eq 1 ] && grep -q "^ERROR: a path holding a newline" "$1" && [ -z "$(ls -A "$2")" ]' "$rc" "$S/e" "$CR/kimi-nlsib000"
rm -r "${CR:?}/kimi-nlsib000" "${CR:?}/kimi-nlsib000"$'\n'
# A git that repoints the out dir's link while the tree is checked: the launch stays on the path that was checked.
cs_relink() {
  local c
  mkdir -p "$S/rl/bin" && ln -s "$S/calls" "$S/rl/calls" && ln -s "$S/mode" "$S/rl/mode" &&
    for c in "$S/bin/"*; do ln -s "$c" "$S/rl/bin/${c##*/}"; done && rm "$S/rl/bin/git" &&
    printf '#!%s\ncase "$*" in *--show-toplevel*) n=$(($(cat %s 2> /dev/null || echo 0) + 1)); echo $n > %s; [ $n = 2 ] && %s -sfn %s %s ;; esac\nexec %s "$@"\n' \
      "$(readlink "$S/bin/bash")" "$S/rl.n" "$S/rl.n" "$(command -v ln)" "$S/dirty/x" "$S/al" "$(readlink "$S/bin/git")" > "$S/rl/bin/git" &&
    chmod 755 "$S/rl/bin/git" || return 1
  rm -f "$S/calls/"*
  cs_call PATH="$S/rl/bin" "$SK/codex/scripts/image-codex.sh" "$P" "$S/al" > "$S/o" 2> "$S/e"
  [ "$(cat "$S/rl.n")" = 2 ] && [ "$(cs_arg "$S/calls/codex.argv" -C)" = "$S/al-clean" ]
}
cs_imgdir() {
  local d rc
  cs_mode codex image
  cs_call "$SK/codex/scripts/image-codex.sh" "$P" "$S/out" > "$S/o" 2> "$S/e" && grep -qx -- --ignore-rules "$S/calls/codex.argv" || { cs_mode codex ""; return 1; }
  cs_mode codex ""
  d=$(cs_key CODEX_DIR "$S/o") && [[ ${d##*/} == codex-img-* ]] || return 1
  # An image dir records no cwd: its revision takes the cwd from the session's rollout.
  printf '{"type":"session_meta","payload":{"id":"x","cwd":"%s"}}\n' "$S/out" > "$S/home/.codex/sessions/2026/rollout-2-$(cat "$d/session_id").jsonl"
  cs_call "$SK/codex/scripts/resume-codex.sh" "" "$P" "$d" > "$S/o" 2> "$S/e"; rc=$?
  rm -f "$S/home/.codex/sessions/2026/rollout-2-"*
  [ "$rc" -eq 0 ] && [ "$(cs_key CODEX_DIR "$S/o")" = "$d" ]
}
cs_t "codex image: the run passes --ignore-rules, and its dir resumes it" cs_imgdir
if [ -n "${CXD:-}" ]; then
  cp -R "$CXD" "$CR/codex-nocwd000" && rm -f "$CR/codex-nocwd000/cwd" || { echo "FAIL  fixture setup: a codex dir with no cwd"; exit 1; }
  cs_nocodex "codex resume refuses a dir that records no cwd when its session's rollout has none" "$CR/codex-nocwd000 records no cwd" \
    "$SK/codex/scripts/resume-codex.sh" "" "$P" "$CR/codex-nocwd000"
  # A dir made before cwds were recorded resumes from its session's own cwd, and records it.
  RO="$S/home/.codex/sessions/2026/rollout-1-$(cat "$CXD/session_id").jsonl"
  printf '{"type":"session_meta","payload":{"id":"x","cwd":"%s"}}\n' "$S/plain" > "$RO"
  cs_call "$SK/codex/scripts/resume-codex.sh" "" "$P" "$CR/codex-nocwd000" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "codex resume: a dir that records no cwd resumes from its session's cwd, and records it" sh -c '[ "$0" -eq 0 ] &&
    [ "$(cat "$1")" = "$2" ] && [ "$(cat "$3/cwd")" = "$2" ]' "$rc" "$S/calls/codex.cwd" "$S/plain" "$CR/codex-nocwd000"
  rm -f "$RO"
  # A relative PATH entry may not find a binary inside the recorded tree once the resume enters it: here the bash that
  # the codex stub's #!/usr/bin/env asks for.
  mkdir -p "$S/plain/bin" && printf '#!/bin/sh\ntouch "%s/calls/tree-bash-ran"\nexec /bin/bash "$@"\n' "$S" > "$S/plain/bin/bash" &&
    chmod 755 "$S/plain/bin/bash" || { echo "FAIL  fixture setup: a bash inside the recorded tree"; exit 1; }
  cs_call PATH="bin:$S/bin" "$SK/codex/scripts/resume-codex.sh" "" "$P" "$CXD" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "codex resume: a relative PATH entry runs nothing from the recorded tree" sh -c '[ "$0" -eq 0 ] && [ ! -e "$1" ]' "$rc" "$S/calls/tree-bash-ran"
  rm -r "${S:?}/plain/bin"
  mkdir "$S/plain/.codex"
  cs_nocodex "codex resume refuses a recorded cwd that has since gained a .codex" "$S/plain holds a .codex entry" \
    "$SK/codex/scripts/resume-codex.sh" "" "$P" "$CXD"
  rmdir "$S/plain/.codex"
fi

# --- claude ------------------------------------------------------------------------
if cs_consult claude "$S/plain" log.json log-N.json "account cwd log.json model prompt.md prompt.original.md response.md role sandbox session_id stderr.log" \
  "account cwd followup-1.md followup-2.md log-1.json log-2.json log.json model prompt.md prompt.original.md response-1.md response-2.md response.md role sandbox session_id stderr-1.log stderr-2.log stderr.log" \
  claude.stdin --resume; then
  cs_t "claude run: the prompt opens with the memo line, then the reviewer framing, and ends with the prompt" sh -c '[ "$(head -n 1 "$0")" = "You are a subagent. Don'\''t run memo." ] &&
    sed -n 2p "$0" | grep -q "^You are being consulted as an independent reviewer" && [ "$(tail -n 2 "$0")" = "$(cat "$1")" ]' "$D/prompt.md" "$P"
  cs_refusals claude "$D" "$U"
  CLD="$D"
fi
cs_failed claude error 1 "a result with is_error true"

# --- kimi --------------------------------------------------------------------------
if cs_consult kimi "$S/repo" log.txt log-N.txt "cwd log.txt prompt.md response.md session_id" \
  "cwd followup-1.md followup-2.md log-1.txt log-2.txt log.txt prompt.md response-1.md response-2.md response.md session_id" \
  kimi.prompt --session; then
  cs_t "kimi run: the prompt is the memo line, a blank line and the prompt" cmp -s "$S/sent.md" "$D/prompt.md"
  cs_t "kimi resume: a turn that changes nothing in a git cwd is FILES_CHANGED=none" grep -qx FILES_CHANGED=none "$S/o"
  cs_refusals kimi "$D" session_other
fi
cs_failed kimi blocked 3 "a blocked turn"
# cs_kimi_cwd: run-kimi.sh given a link to $S/plain, and resume-kimi.sh making a fresh dir from inside that link, record
# the physical cwd (the fresh dir its id too), so "" resumes of both still run in $S/plain once the link is repointed.
cs_kimi_cwd() {
  local r f
  ln -s plain "$S/link" && cs_call "$SK/kimi/scripts/run-kimi.sh" "$P" "$S/link" > "$S/o" 2> "$S/e" &&
    cs_placed "$S/o" KIMI_DIR "kimi run in a linked cwd" || return 1
  r=$(cs_key KIMI_DIR "$S/o")
  (cd "$S/link" && cs_call PWD="$S/link" "$SK/kimi/scripts/resume-kimi.sh" session_fresh "$P") > "$S/o" 2> "$S/e" &&
    cs_placed "$S/o" KIMI_DIR "kimi resume into a fresh dir" || return 1
  f=$(cs_key KIMI_DIR "$S/o")
  rm "$S/link" && ln -s repo "$S/link" &&
    (cd "$S/repo" && cs_call "$SK/kimi/scripts/resume-kimi.sh" "" "$P" "$r") > "$S/o" 2> "$S/e" && [ "$(cat "$S/calls/kimi.pwd")" = "$S/plain" ] &&
    (cd "$S/repo" && cs_call "$SK/kimi/scripts/resume-kimi.sh" "" "$P" "$f") > "$S/o" 2> "$S/e" &&
    [ "$(cs_key SESSION_ID "$S/o")" = session_fresh ] && [ "$(cat "$S/calls/kimi.pwd")" = "$S/plain" ]
}
cs_t "kimi: a run and a fresh-dir resume record the physical cwd and the id, so \"\" resumes stay there when a link moves" cs_kimi_cwd
mkdir -m 700 "$CR/kimi-bare0000"
(cd "$S/plain" && cs_call "$SK/kimi/scripts/resume-kimi.sh" session_bare "$P" "$CR/kimi-bare0000") > "$S/o" 2> "$S/e"; rc=$?
cs_t "kimi resume: a supplied dir that records nothing runs in the caller's cwd and is given no id or cwd" sh -c '[ "$0" -eq 0 ] &&
  [ "$(ls "$1" | tr "\n" " ")" = "followup-1.md log-1.txt response-1.md " ] && [ "$(cat "$2")" = "$3" ]' "$rc" "$CR/kimi-bare0000" "$S/calls/kimi.pwd" "$S/plain"
cs_t "kimi resume: a cwd in no repo is FILES_CHANGED=unknown, wherever the fixture sits" grep -qx FILES_CHANGED=unknown "$S/o"
cs_mode kimi write
cs_call "$SK/kimi/scripts/run-kimi.sh" "$P" "$S/repo" max kimi-code/k3 > "$S/o" 2> "$S/e"; rc=$?
cs_mode kimi ""
cs_placed "$S/o" KIMI_DIR "kimi run with a model"
cs_t "kimi run: a model reaches the CLI after -m; a write in the cwd is FILES_CHANGED=DETECTED" sh -c '[ "$0" -eq 0 ] &&
  [ "$(tail -n 1 "$1")" = FILES_CHANGED=DETECTED ] && [ "$(grep -A 1 -xF -- -m "$2" | tail -n 1)" = kimi-code/k3 ]' "$rc" "$S/o" "$S/calls/kimi.argv"

# --- defaults ----------------------------------------------------------------------
# What each script sends when the caller names no model or effort, and the order in which overrides win.
# cs_def <call…>: one case, run fresh, so no capture an earlier call left can pass for it; its exit goes to $S/rc
cs_def() { local rc=0; rm -f "$S/calls/"*; cs_call "$@" > "$S/o" 2> "$S/e" || rc=$?; echo "$rc" > "$S/rc"; }
cs_ok() { [ "$(cat "$S/rc")" = 0 ]; }
cs_arg() { grep -A 1 -xF -- "$2" "$1" | tail -n 1; }
cs_t "codex image: the launch stays on the out dir that was checked when its link moves" cs_relink
# cs_codex <model> <effort>: the last codex call ran with exactly that model and reasoning effort.
cs_codex() { cs_ok && [ "$(cs_arg "$S/calls/codex.argv" -m)" = "$1" ] && grep -qx "model_reasoning_effort=$2" "$S/calls/codex.argv"; }
# cs_claude <model> <effort>: the last claude call got that model, and that effort as flag and environment.
cs_claude() { cs_ok && [ "$(cs_arg "$S/calls/claude.argv" --model)" = "$1" ] && [ "$(cs_arg "$S/calls/claude.argv" --effort)" = "$2" ] &&
  [ "$(cat "$S/calls/claude.effort")" = "$2" ]; }
# cs_claude_empty <effort>: the last claude call got an empty --model, and that effort.
cs_claude_empty() { grep -qxF -- --model "$S/calls/claude.argv" && cs_claude "" "$1"; }
# The defaults the repository's table gives; the overrides below are names no table holds, so each case tells them apart.
cs_tbl() { "$ROOT/lib/models.sh" "$1"; }
CM=$(cs_tbl codex.consult.model) CE=$(cs_tbl codex.consult.effort) IM=$(cs_tbl codex.image.model) IE=$(cs_tbl codex.image.effort) &&
  LM=$(cs_tbl claude.consult.model) LE=$(cs_tbl claude.consult.effort) KE=$(cs_tbl kimi.consult.effort) || { echo "FAIL  fixture setup: read the table"; exit 1; }
cs_def "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain"
cs_t "defaults: codex run sends the table's codex.consult model and effort" cs_codex "$CM" "$CE"
cs_def CODEX_MODEL= "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain" "" "" ""
cs_t "defaults: an empty effort, sandbox, model and CODEX_MODEL fall through to the defaults" cs_codex "$CM" "$CE"
cs_def CODEX_MODEL=gpt-env-1 "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain"
cs_t "defaults: CODEX_MODEL overrides the model alone, the effort stays the table's" cs_codex gpt-env-1 "$CE"
cs_def "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain" low read-only gpt-arg-1
cs_t "defaults: an explicit effort and model win" cs_codex gpt-arg-1 low
cs_def "$SK/codex/scripts/resume-codex.sh" "$U" "$P"
cs_t "defaults: a UUID-only codex resume sends the table's model and effort" cs_codex "$CM" "$CE"
if [ -n "${CXD:-}" ]; then
  printf gpt-recorded-1 > "$CXD/model"
  cs_def CODEX_MODEL=gpt-env-1 "$SK/codex/scripts/resume-codex.sh" "" "$P" "$CXD"
  cs_t "defaults: a codex resume's recorded model beats CODEX_MODEL" cs_codex gpt-recorded-1 "$CE"
fi
cs_mode codex image
cs_def "$SK/codex/scripts/image-codex.sh" "$P" "$S/out"
cs_mode codex ""
cs_t "defaults: codex image sends the table's codex.image model and effort" cs_codex "$IM" "$IE"
cs_def "$SK/claude/scripts/run-claude.sh" "$P" "$S/plain"
cs_t "defaults: claude run sends the table's claude.consult model and effort" cs_claude "$LM" "$LE"
(cd "$S/plain" && cs_def "$SK/claude/scripts/resume-claude.sh" "$U" "$P")
cs_t "defaults: a claude resume with no recorded model sends the table's" cs_claude "$LM" "$LE"
if [ -n "${CLD:-}" ]; then
  printf claude-recorded-1 > "$CLD/model"
  cs_def "$SK/claude/scripts/resume-claude.sh" "" "$P" "$CLD"
  cs_t "defaults: a claude resume's recorded model beats the default" cs_claude claude-recorded-1 "$LE"
  cs_def CLAUDE_MODEL=claude-env-1 "$SK/claude/scripts/resume-claude.sh" "" "$P" "$CLD"
  cs_t "defaults: CLAUDE_MODEL beats a claude resume's recorded model" cs_claude claude-env-1 "$LE"
  : > "$CLD/model"
  cs_def "$SK/claude/scripts/resume-claude.sh" "" "$P" "$CLD"
  cs_t "defaults: an existing empty claude record still sends an empty --model" cs_claude_empty "$LE"
fi
cs_def "$SK/kimi/scripts/run-kimi.sh" "$P" "$S/repo"
cs_t "defaults: kimi run exports the table's kimi.consult effort" sh -c '[ "$(cat "$1")" = 0 ] && [ "$(cat "$0")" = "$2" ]' "$S/calls/kimi.effort" "$S/rc" "$KE"
cs_def "$SK/kimi/scripts/resume-kimi.sh" session_fresh "$P"
cs_t "defaults: kimi resume exports the table's kimi.consult effort" sh -c '[ "$(cat "$1")" = 0 ] && [ "$(cat "$0")" = "$2" ]' "$S/calls/kimi.effort" "$S/rc" "$KE"

# --- the table -------------------------------------------------------------------------
# A copied tree, lib/ beside skills/ as in a clone: what a call that names nothing sends is its table's, and a table that
# cannot give a value stops the call before any CLI runs, codex --version included.
{ mkdir -p "$S/mt/skills" "$S/mt/lib" && cp -R "$ROOT/skills/codex" "$ROOT/skills/claude" "$S/mt/skills/" &&
  cp "$ROOT/lib/consult.sh" "$ROOT/lib/director.sh" "$ROOT/lib/models.sh" "$S/mt/lib/" &&
  jq '.defaults.codex.consult = {model: "gpt-9.9-sentinel", effort: "minimal"}' "$ROOT/lib/models.json" > "$S/mt/lib/models.json"; } ||
  { echo "FAIL  fixture setup: the table's tree"; exit 1; }
MT="$S/mt/skills"
# cs_nothing <line>: exit 2, that one stderr line, no stdout, no CLI call, and no dir made under TMPDIR since cs_tmp
cs_tmp() { TMPN=$(ls -A "$S/tmp" | wc -l); }
cs_nothing() { [ "$(cat "$S/rc")" = 2 ] && [ ! -s "$S/o" ] && [ "$(wc -l < "$S/e")" -eq 1 ] && grep -qxF -- "$1" "$S/e" && [ -z "$(ls -A "$S/calls")" ] &&
  [ "$(ls -A "$S/tmp" | wc -l)" -eq "$TMPN" ]; }
cs_def "$MT/codex/scripts/run-codex.sh" "$P" "$S/plain"
cs_t "table: a call that names nothing sends the table's model and effort" cs_codex gpt-9.9-sentinel minimal
mv "$S/bin/jq" "$S/jq.off" || { echo "FAIL  fixture setup: hide jq"; exit 1; }
cs_tmp; cs_def "$MT/codex/scripts/run-codex.sh" "$P" "$S/plain"
cs_t "table: with no jq, a call that needs a default names the fix and starts nothing" cs_nothing \
  "ERROR: jq is needed to read the default codex.consult.effort from lib/models.json: install jq, or pass the model and effort explicitly"
cs_def "$MT/codex/scripts/run-codex.sh" "$P" "$S/plain" high read-only gpt-6.2-sol
cs_t "table: with no jq, a call that names its effort and model runs" cs_codex gpt-6.2-sol high
mv "$S/jq.off" "$S/bin/jq" || { echo "FAIL  fixture setup: restore jq"; exit 1; }
mv "$S/mt/lib/models.json" "$S/mt/models.off" || { echo "FAIL  fixture setup: hide the table"; exit 1; }
cs_tmp; cs_def "$MT/codex/scripts/run-codex.sh" "$P" "$S/plain"
cs_t "table: with none, a call that needs a default starts nothing" cs_nothing "ERROR: lib/models.json is missing, a link, unreadable or not yours"
# The effort is named, so each resume reaches its model lookup.
cs_tmp; cs_def "$MT/codex/scripts/resume-codex.sh" "$U" "$P" "" high
cs_t "table: with none, a UUID-only codex resume that names its effort starts nothing and makes no dir" cs_nothing "ERROR: lib/models.json is missing, a link, unreadable or not yours"
cs_tmp; cs_def "$MT/claude/scripts/resume-claude.sh" "$U" "$P" "" xhigh
cs_t "table: with none, a UUID-only claude resume that names its effort starts nothing and makes no dir" cs_nothing "ERROR: lib/models.json is missing, a link, unreadable or not yours"
if [ -n "${CLD:-}" ]; then
  : > "$CLD/model"
  cs_def "$MT/claude/scripts/resume-claude.sh" "" "$P" "$CLD" xhigh
  cs_t "table: with none, an existing empty claude record and a named effort still send an empty --model" cs_claude_empty xhigh
fi
mv "$S/mt/models.off" "$S/mt/lib/models.json" || { echo "FAIL  fixture setup: restore the table"; exit 1; }
mv "$S/mt/lib/director.sh" "$S/mt/director.off" || { echo "FAIL  fixture setup: hide lib/director.sh"; exit 1; }
cs_tmp; cs_def "$MT/claude/scripts/run-claude.sh" "$P" "$S/plain"
cs_t "library: without lib/director.sh a review starts nothing, since it could not tell a Gemini worker's" cs_nothing \
  "ERROR: lib/director.sh is missing, unreadable, a symlink or not yours"
mv "$S/mt/director.off" "$S/mt/lib/director.sh" || { echo "FAIL  fixture setup: restore lib/director.sh"; exit 1; }

# --- usage -------------------------------------------------------------------------
# cs_usage <script> [first argument]: exit 2, one stderr line that is the script's usage, no stdout, CLI call or new dir.
cs_usage() {
  local n rc
  n=$(cs_dirs)
  rm -f "$S/calls/"*
  cs_call "$SK/$1" "${@:2}" > "$S/o" 2> "$S/e"; rc=$?
  [ "$rc" -eq 2 ] && [ ! -s "$S/o" ] && [ "$(wc -l < "$S/e")" -eq 1 ] && grep -q "^usage: ${1##*/} <" "$S/e" &&
    [ -z "$(ls "$S/calls")" ] && [ "$(cs_dirs)" -eq "$n" ]
}
for f in codex/scripts/run-codex.sh codex/scripts/resume-codex.sh codex/scripts/image-codex.sh claude/scripts/run-claude.sh \
  claude/scripts/resume-claude.sh kimi/scripts/run-kimi.sh kimi/scripts/resume-kimi.sh; do
  cs_t "${f##*/} refuses no arguments with its usage line alone" cs_usage "$f"
done
for f in "codex/scripts/resume-codex.sh $U" "claude/scripts/resume-claude.sh $U" "kimi/scripts/resume-kimi.sh session_fresh" \
  "codex/scripts/image-codex.sh $P"; do
  g=${f%% *}
  cs_t "${g##*/} refuses its first argument alone with its usage line alone" cs_usage "$g" "${f#* }"
done

# --- the consult root and the cwd ---------------------------------------------------
# A restart empties the temp dir: a run's dir, aged as if idle, still resumes, and the turn renews its age.
cs_restart() {
  local d rc
  cs_call "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain" > "$S/o" 2> "$S/e" || return 1
  d=$(cs_key CODEX_DIR "$S/o") && [ -n "$d" ] && find "$S/tmp" -mindepth 1 -delete && touch -t 202001010000 "$d" || return 1
  cs_call "$SK/codex/scripts/resume-codex.sh" "" "$P" "$d" > "$S/o" 2> "$S/e"; rc=$?
  [ "$rc" -eq 0 ] && [ -s "$d/response-1.md" ] && [ -n "$(find "$d" -prune -mtime -1)" ]
}
cs_t "root: a run resumes after the temp dir is emptied, and the turn renews the dir's age" cs_restart
# cs_retry: a retried follow-up overwrites its followup-N.md, adding no entry to the dir; only the touch renews its age.
cs_retry() {
  { mkdir "$S/retry" && echo old > "$S/retry/followup-1.md" && touch -t 202001010000 "$S/retry"; } || return 1
  bash -c '. "$0/lib/consult.sh" && consult_followup "$1" "$2"' "$ROOT" "$S/retry" "$P" && [ -n "$(find "$S/retry" -prune -mmin -60)" ]
}
cs_t "lib: a retried follow-up, which overwrites its file, still renews the dir's age" cs_retry
# cs_marks: with ls reporting a mark after the mode, a 700 dir passes only with no mark or an SELinux context's dot.
cs_marks() {
  local m ok=""
  mkdir -p "$S/marks/bin" "$S/marks/d" && chmod 700 "$S/marks/d" || return 1
  for m in ' ' . + '?' %; do
    printf '#!/bin/sh\necho "drwx------%s 2 u u 6 x $3"\n' "$m" > "$S/marks/bin/ls" && chmod +x "$S/marks/bin/ls" || return 1
    PATH="$S/marks/bin:$PATH" bash -c '. "$0/lib/consult.sh" && consult_private "$1"' "$ROOT" "$S/marks/d" && ok="${ok}[${m}]"
  done
  [ "$ok" = "[ ][.]" ]
}
cs_t "lib: a private dir passes with no mark or a context dot, never with an ACL, an unreadable one or another mark" cs_marks
cs_t "root: no script makes anything under TMPDIR" sh -c '[ -z "$(ls -A "$0")" ]' "$S/tmp"
# cs_refused <label> [env assignment…]: a codex run exits 2 with one ERROR: line and no stdout.
cs_refused() {
  local rc label="$1"
  shift
  cs_call "$@" "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "root: $label is refused with exit 2, one ERROR: line and no trailer" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] &&
    [ "$(grep -c "^ERROR: " "$2")" -eq 1 ]' "$rc" "$S/o" "$S/e"
}
{ mkdir -p "$S/h-link/.cache" "$S/h-group/.cache/consult" "$S/h-out" "$S/bin-mk" && chmod 700 "$S/h-out" && chmod 750 "$S/h-group/.cache/consult" &&
  ln -s "$S/h-out" "$S/h-link/.cache/consult" && for c in "$S/bin/"*; do ln -s "$c" "$S/bin-mk/${c##*/}"; done &&
  rm "$S/bin-mk/mktemp" && printf '#!%s\ncase "$*" in *"/.cache/consult/"*) exit 1 ;; esac\nexec %s "$@"\n' "$(readlink "$S/bin/bash")" \
    "$(readlink "$S/bin/mktemp")" > "$S/bin-mk/mktemp" && chmod 755 "$S/bin-mk/mktemp"; } || { echo "FAIL  fixture setup: the refused roots"; exit 1; }
cs_refused "a consult root that is a link" HOME="$S/h-link"
cs_refused "a consult root with group access" HOME="$S/h-group"
cs_refused "a relative HOME" HOME=rel
cs_refused "a mktemp that fails under the root" PATH="$S/bin-mk"
cs_t "root: the link's target and the group-readable root stay empty" sh -c '[ -z "$(ls -A "$0")" ] && [ -z "$(ls -A "$1")" ]' "$S/h-out" \
  "$S/h-group/.cache/consult"
# The prune lists only real dirs named as consult_dir names them and idle past the window, and removes only those.
# cs_aged <seconds> <path>...: sets each path's mtime that many seconds back, with GNU or BSD date.
cs_aged() {
  local t s
  t=$(($(date +%s) - $1)) && shift && s=$(date -d "@$t" +%Y%m%d%H%M.%S 2> /dev/null || date -r "$t" +%Y%m%d%H%M.%S) &&
    touch -t "$s" "$@"
}
cs_prune() {
  local h="$S/h-prune" r out w=$((30 * 86400))
  r="$h/.cache/consult"
  { mkdir -p "$r" "$S/prune-out" && chmod 700 "$r" &&
    mkdir "$r/codex-AAAAAAAA" "$r/kimi-BBBBBBBB" "$r/gemini-DDDDDDDD" "$r/keep" "$r/backup-12345678" "$r/codex-AAAA" &&
    ln -s "$S/prune-out" "$r/codex-CCCCCCCC" && cs_aged $((w + 3600)) "$r/codex-AAAAAAAA" "$r/keep" "$r/backup-12345678" \
    "$r/codex-AAAA" "$S/prune-out" && cs_aged $((w - 3600)) "$r/gemini-DDDDDDDD"; } || return 1
  out=$(HOME="$h" bash -c '. "$0/lib/consult.sh" && consult_prune 30 0' "$ROOT") && [ "$out" = "$r/codex-AAAAAAAA" ] &&
    [ -d "$r/codex-AAAAAAAA" ] && out=$(HOME="$h" bash -c '. "$0/lib/consult.sh" && consult_prune 30 1' "$ROOT") &&
    [ "$out" = "$r/codex-AAAAAAAA" ] && [ ! -e "$r/codex-AAAAAAAA" ] && [ -d "$r/kimi-BBBBBBBB" ] && [ -d "$r/keep" ] &&
    [ -d "$r/gemini-DDDDDDDD" ] && [ -d "$r/backup-12345678" ] && [ -d "$r/codex-AAAA" ] && [ -L "$r/codex-CCCCCCCC" ] &&
    [ -d "$S/prune-out" ] && [ -z "$(HOME="$S/none" bash -c '. "$0/lib/consult.sh" && consult_prune 30 1' "$ROOT")" ]
}
cs_t "lib: the prune lists, and with its flag removes, only a consult dir idle past the window: never one just inside it, another name or a link" cs_prune
# cs_acl_add <dir>: adds an ACL entry that leaves the mode bits at 700 and puts ls's + mark after them (Linux or macOS).
cs_acl_add() { setfacl -m "u:$(id -un):---" "$1" 2> /dev/null || chmod +a "$(id -un) deny delete" "$1" 2> /dev/null; }
# cs_acl <name> <mark>: a root carrying an ACL, plus on macOS an extended attribute when mark is @, which ls then prints
# in place of +, is refused, and nothing is made in it.
cs_acl() {
  local h="$S/h-$1"
  mkdir -p "$h/.cache/consult" && chmod 700 "$h/.cache/consult" && cs_acl_add "$h/.cache/consult" || return 1
  if [ "$2" = @ ]; then xattr -w com.example.smoke 1 "$h/.cache/consult" || return 1; fi
  case $(ls -ld "$h/.cache/consult") in "drwx------$2"*) ;; *) return 1 ;; esac
  HOME="$h" bash -c '. "$0/lib/consult.sh" && consult_dir codex' "$ROOT" > "$S/o" 2> "$S/e"
  [ $? -eq 2 ] && [ ! -s "$S/o" ] && grep -q '^ERROR: .*no ACL' "$S/e" && [ -z "$(ls -A "$h/.cache/consult")" ]
}
if mkdir "$S/acl-probe" && cs_acl_add "$S/acl-probe"; then
  cs_t "lib: a consult root carrying an ACL is refused, and nothing is made in it" cs_acl acl +
  if [ "$(uname -s)" = Darwin ]; then
    cs_t "lib: on macOS, a root carrying an ACL and an extended attribute (ls prints @) is refused too" cs_acl acl-xattr @
  fi
else
  echo "skip  lib: a consult root carrying an ACL (neither setfacl nor chmod +a sets one here)"
fi
n=$(cs_dirs)
mkdir "$S/gone" && (cd "$S/gone" && rmdir "$S/gone" && cs_call "$SK/kimi/scripts/resume-kimi.sh" session_gone "$P") > "$S/o" 2> "$S/e"; rc=$?
cs_t "kimi resume: from a removed cwd, exit 2 saying so and no new consult dir" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] &&
  grep -q "^ERROR: the current directory cannot be resolved" "$2" && [ "$(ls "$3" | wc -l)" -eq "$4" ]' "$rc" "$S/o" "$S/e" "$CR" "$n"

# --- CDPATH ------------------------------------------------------------------------
# cs_cdpath: with CDPATH naming a dir that holds decoys of the same names, a relative cwd (run-claude.sh, run-kimi.sh),
# out-dir (image-codex.sh) or claude-dir (resume-claude.sh) still names the caller's own.
cs_cdpath() {
  local c="CDPATH=$S/cdp"
  [ -n "${CLD:-}" ] && mkdir -p "$S/cdp/plain" "$S/cdp/out" "$S/cdp/${CLD##*/}" && cs_mode codex image || return 1
  (cd "$S" && cs_call "$c" "$SK/claude/scripts/run-claude.sh" "$P" plain) > "$S/o" 2> "$S/e" && cs_placed "$S/o" CLAUDE_DIR "CDPATH: claude run" &&
    [ "$(cat "$(cs_key CLAUDE_DIR "$S/o")/cwd")" = "$S/plain" ] &&
    (cd "$S" && cs_call "$c" "$SK/kimi/scripts/run-kimi.sh" "$P" plain) > "$S/o" 2> "$S/e" && cs_placed "$S/o" KIMI_DIR "CDPATH: kimi run" &&
    [ "$(cat "$(cs_key KIMI_DIR "$S/o")/cwd")" = "$S/plain" ] &&
    (cd "$S" && cs_call "$c" "$SK/codex/scripts/image-codex.sh" "$P" out) > "$S/o" 2> "$S/e" && cs_placed "$S/o" CODEX_DIR "CDPATH: codex image" &&
    [ "$(cs_key OUT_DIR "$S/o")" = "$S/out" ] &&
    (cd "$CR" && cs_call "$c" "$SK/claude/scripts/resume-claude.sh" "" "$P" "${CLD##*/}") > "$S/o" 2> "$S/e" &&
    [ "$(cs_key CLAUDE_DIR "$S/o")" = "$CLD" ]
}
cs_t "CDPATH: a relative cwd, out-dir or claude-dir names the caller's own dir, never a CDPATH entry" cs_cdpath
cs_mode codex ""

# --- the consult marker --------------------------------------------------------------
# cs_env <cli>: the CLI's last start was marked as a consult's and carried no Claude Code session's identity.
cs_env() {
  grep -q '^declare -x AGENT_CONSULT="1"$' "$S/calls/$1.env" && ! grep -Eq '^declare -x (CLAUDE_PID|CLAUDE_CODE_MESSAGING)' "$S/calls/$1.env" &&
    rm "$S/calls/$1.env"
}
cs_marked() {
  local -a id=(CLAUDE_PID=4242 CLAUDE_CODE_MESSAGING_SOCKET=/x CLAUDE_CODE_MESSAGING_TOKEN=t)
  local k d
  cs_mode kimi "" && cs_mode codex "" && rm -f "$S/calls/"*.env
  for k in codex claude kimi; do
    d="$S/plain" && [ "$k" = kimi ] && d="$S/repo"
    cs_call "${id[@]}" "$SK/$k/scripts/run-$k.sh" "$P" "$d" > "$S/o" 2> /dev/null && cs_env "$k" &&
      d=$(cs_key "$(printf '%s' "$k" | tr '[:lower:]' '[:upper:]')_DIR" "$S/o") &&
      cs_call "${id[@]}" "$SK/$k/scripts/resume-$k.sh" "" "$P" "$d" > /dev/null 2>&1 && cs_env "$k" || return 1
  done
  cs_mode codex image && cs_call "${id[@]}" "$SK/codex/scripts/image-codex.sh" "$P" "$S/out" > /dev/null 2>&1 && cs_env codex
}
cs_t "marker: each CLI, run, resumed or making an image, starts marked as a consult's, without a Claude Code session's identity" cs_marked
cs_mode codex ""

# --- under a Gemini worker ----------------------------------------------------------
# Each script runs as a command of a fake agy started the way the Gemini engine starts it (tests/fixtures/fake-director.sh),
# in a worker's environment: its shims first on PATH, the subscription home as HOME, its markers and a canary API key.
if [[ ! -r /proc/$$/stat ]] || ! command -v python3 > /dev/null || ! command -v setsid > /dev/null; then
  echo "skip  gemini worker: Linux with python3 and setsid only"
else
  # shellcheck disable=SC2034 # read by the fixture
  FD_DIR="$S/fd"
  # shellcheck source=fixtures/fake-director.sh
  . "$ROOT/tests/fixtures/fake-director.sh"
  GH="$S/home/.gemini-accounts/sub"
  { fd_init && mkdir -p "$GH"; } || { echo "FAIL  fixture setup: the fake agy and the subscription home"; exit 1; }
  # cs_gw <prefix> <grant> <agy's flag or ""> <name=value or script>...: stdout and stderr in <prefix>.out and .err. With
  # CS_CLEAR set, the script's own environment lacks GEMINI_WORKER, which agy's still holds.
  cs_gw() {
    local p=$1 g=$2 f=$3
    shift 3
    rm -f "$S/calls/"*
    GEMINI_WORKER=1 CREW_WORKER=1 GEMINI_WORKER_ID=gw.canary AGENT_MAY_START=$g fd_run agyfd "$p" ${f:+"$f"} -- \
      "$ENV_BIN" -i HOME="$GH" PATH="$ROOT/skills/gemini/shims:$S/bin" TMPDIR="$S/tmp" XDG_STATE_HOME="$S/state" \
      GIT_CEILING_DIRECTORIES="$S" GIT_CONFIG_NOSYSTEM=1 LC_ALL=C ${CS_CLEAR:-GEMINI_WORKER=1} CREW_WORKER=1 GEMINI_WORKER_ID=gw.canary \
      AGENT_MAY_START="$g" GEMINI_API_KEY=canary-gemini-key "$@"
  }
  # cs_gw_env <cli>: it ran in the home above the subscription home, without the shims or the key, marked as a consult
  # and still as the worker's, so stopping the worker ends it.
  cs_gw_env() {
    local e="$S/calls/$1.env"
    grep -qxF "declare -x HOME=\"$S/home\"" "$e" && ! grep -q '^declare -x PATH=.*skills/gemini/shims' "$e" &&
      ! grep -q GEMINI_API_KEY "$e" && grep -qx 'declare -x AGENT_CONSULT="1"' "$e" && grep -qx 'declare -x GEMINI_WORKER_ID="gw.canary"' "$e"
  }
  # cs_gw_refused <prefix> <exit> <message>: exit 2, one ERROR line holding the message, no trailer and no CLI started.
  cs_gw_refused() {
    [ "$2" = 2 ] && [ ! -s "$1.out" ] && grep -q "^ERROR: .*$3" "$1.err" && [ -z "$(ls "$S/calls")" ]
  }
  cs_gw "$S/gw1" gemini,consult --dangerously-skip-permissions "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain"; RC=$?
  D=$(cs_key CODEX_DIR "$S/gw1.out")
  cs_t "gemini worker: granted consult, a review runs Codex in the home above the subscription home, past the shims and without the key" \
    sh -c '[ "$0" = 0 ] && [ "${1%/*}" = "$2" ] && [ -d "$1" ] && grep -qx "codex answer" "$1/response.md"' "$RC" "$D" "$CR"
  cs_t "gemini worker: that Codex run is marked a consult and still the worker's" cs_gw_env codex
  cs_gw "$S/gw2" consult --dangerously-skip-permissions "$SK/codex/scripts/resume-codex.sh" "" "$P" "$D"; RC=$?
  cs_t "gemini worker: granted consult, the review resumes the same way" sh -c '[ "$0" = 0 ] && [ -f "$1/response-1.md" ]' "$RC" "$D"
  cs_t "gemini worker: the resumed Codex is marked the same way" cs_gw_env codex
  cs_gw "$S/gw3" consult --dangerously-skip-permissions CLAUDE_CONSULT_ROLE=worker "$SK/claude/scripts/run-claude.sh" "$P" "$S/plain"; RC=$?
  cs_t "gemini worker: granted consult, the Claude research worker runs the same way" \
    sh -c '[ "$0" = 0 ] && [ "$(sed -n "s/^CLAUDE_DIR=//p" "$1")" != "" ]' "$RC" "$S/gw3.out"
  cs_t "gemini worker: that Claude run is marked the same way" cs_gw_env claude
  cs_gw "$S/gw4" gemini,writer-codex --dangerously-skip-permissions "$SK/claude/scripts/resume-claude.sh" "" "$P" "$S/plain"; RC=$?
  cs_t "gemini worker: a grant without consult refuses a review before anything runs" \
    cs_gw_refused "$S/gw4" "$RC" "starts only what its grant names (AGENT_MAY_START: gemini,writer-codex), not consult"
  cs_gw "$S/gw5" consult "" "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain"; RC=$?
  cs_t "gemini worker: granted consult under an agy whose flags prove rung 0, a review is refused" \
    cs_gw_refused "$S/gw5" "$RC" "launch flags prove rung 3; they prove rung 0"
  cs_gw "$S/gw6" consult --dangerously-skip-permissions AGENT_CONSULT=1 "$SK/claude/scripts/run-claude.sh" "$P" "$S/plain"; RC=$?
  cs_t "gemini worker: a review started below a review is refused, granted or not" cs_gw_refused "$S/gw6" "$RC" "a consult or review leg starts nothing"
  CS_CLEAR=CREW_WORKER=1 cs_gw "$S/gw7" gemini --dangerously-skip-permissions "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain"; RC=$?
  cs_t "gemini worker: a review whose own environment lost GEMINI_WORKER is still refused without consult" \
    cs_gw_refused "$S/gw7" "$RC" "not consult"
  CS_CLEAR=CREW_WORKER=1 cs_gw "$S/gw8" consult --dangerously-skip-permissions "$SK/claude/scripts/resume-claude.sh" "" "$P" \
    "$(cs_key CLAUDE_DIR "$S/gw3.out")"; RC=$?
  cs_t "gemini worker: granted, the Claude run resumes from an environment that lost GEMINI_WORKER, handled the same way" \
    sh -c '[ "$0" = 0 ] && grep -qx "claude answer" "$1"' "$RC" "$(cs_key RESPONSE_FILE "$S/gw8.out")"
  cs_t "gemini worker: that resumed Claude is marked the same way" cs_gw_env claude
fi

# --- the library -------------------------------------------------------------------
# A skill dir copied out of the clone reaches whatever sits three levels up. Another user's file there is refused too,
# which this smoke cannot show without a second uid.
{ mkdir -p "$S/copy/skills" && cp -R "$ROOT/skills/codex" "$ROOT/skills/claude" "$ROOT/skills/kimi" "$S/copy/skills/"; } ||
  { echo "FAIL  fixture setup: a copied skills tree"; exit 1; }
cs_t "library: in a copied tree with no lib/consult.sh, each script refuses alone" cs_no_lib "$S/copy"
{ mkdir "$S/copy/lib" && ln -s "$ROOT/lib/consult.sh" "$S/copy/lib/consult.sh"; } || { echo "FAIL  fixture setup: a linked library"; exit 1; }
cs_t "library: a lib/consult.sh that is a symlink is refused the same way" cs_no_lib "$S/copy"
{ rm "$S/copy/lib/consult.sh" && mkdir "$S/copy/lib/consult.sh"; } || { echo "FAIL  fixture setup: a library that is a dir"; exit 1; }
cs_t "library: a lib/consult.sh that is a directory is refused the same way" cs_no_lib "$S/copy"
{ rmdir "$S/copy/lib/consult.sh" && cp "$ROOT/lib/consult.sh" "$S/copy/lib/" && chmod 000 "$S/copy/lib/consult.sh"; } ||
  { echo "FAIL  fixture setup: an unreadable library"; exit 1; }
# uid 0 reads a mode 000 file, so only another uid can show the refusal.
if [ "$(id -u)" -eq 0 ]; then
  echo "skip  library: an unreadable lib/consult.sh (running as uid 0)"
else
  cs_t "library: an unreadable lib/consult.sh is refused the same way" cs_no_lib "$S/copy"
fi

exit "$FAIL"
