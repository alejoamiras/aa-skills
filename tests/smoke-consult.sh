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
# Removes the run dirs listed in $S/made that sit right under TROOT with a codex- or kimi- name, then the fixture.
cs_cleanup() {
  local d p
  [ -n "${TROOT:-}" ] && [ -f "$S/made" ] && while IFS= read -r d; do
    p=$(cd "$d" 2> /dev/null && pwd -P) || continue
    case ${p#"$TROOT"/} in "$p" | */*) ;; codex-* | kimi-*) rm -rf "$p" ;; esac
  done < "$S/made"
  rm -rf "$S"
}
trap '[ -n "${KEEP:-}" ] && echo "kept $S" || cs_cleanup' EXIT
SK="$S/home/.claude/skills"
P="$S/prompt.md"
FAIL=0
ENV_BIN=$(command -v env) || { echo "FAIL  fixture setup: env is not on PATH"; exit 1; }

cs_t() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
cs_key() { sed -n "s/^$1=//p" "$2" | tail -n 1; }
cs_made() { sed -nE 's/^(CODEX|CLAUDE|KIMI)_DIR=//p' "$S/o" >> "$S/made"; }
cs_count() { local f n=0; for f in "$1/$2-"*; do [ -e "$f" ] && n=$((n + 1)); done; echo "$n"; }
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

# claude is reached through a link to a link, as a roster account's skill link is.
{ mkdir -p "$S/bin" "$S/calls" "$S/mode" "$SK" "$S/home/.agents/skills" "$S/tmp" "$S/state" "$S/plain" "$S/repo" "$S/out" &&
  ln -s "$ROOT/skills/codex" "$SK/codex" && ln -s "$ROOT/skills/kimi" "$SK/kimi" &&
  ln -s "$ROOT/skills/claude" "$S/home/.agents/skills/claude" && ln -s "$S/home/.agents/skills/claude" "$SK/claude" &&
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
[[ $1 == --version ]] && { echo version >> "$s/calls/codex.version"; echo "codex-cli 0.169.0"; exit 0; }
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
# The codex and kimi scripts make their run dirs with mktemp -d -t, which on macOS puts them in the per-user temp dir
# ahead of TMPDIR: TROOT is where it puts one here, and the run dirs this smoke makes there are removed at exit.
TROOT=$(cs_call mktemp -d -t probe-XXXXXXXX) && rmdir "$TROOT" && TROOT=$(cd "${TROOT%/*}" && pwd -P) ||
  { echo "FAIL  fixture setup: where mktemp -d -t puts a dir"; exit 1; }

# cs_consult <skill> <cwd> <run's log> <turn N's log> <files after the run> <files after two follow-ups> <capture> <flag>
# A run and two follow-ups (the id by "" from the dir, then by value): each turn's exit, trailer, files and numbering,
# the follow-ups' memo line, and the last turn's prompt as the CLI got it (<capture>) with the id after <flag>.
# Sets D, the run's dir, ID, its session id, and KEYS, the trailer's keys; fails when the run names no dir in the fixture.
cs_consult() {
  local k="$1" x="$SK/$1/scripts" n sid rc p
  KEYS="$(printf '%s' "$k" | tr '[:lower:]' '[:upper:]')_DIR SESSION_ID RESPONSE_FILE LOG_FILE"
  [ "$k" = kimi ] && KEYS="$KEYS FILES_CHANGED"
  cs_call "$x/run-$k.sh" "$P" "$2" > "$S/o" 2> "$S/e"; rc=$?; cs_made
  D=$(cs_key "${KEYS%% *}" "$S/o") ID=$(cs_key SESSION_ID "$S/o")
  p=$([ -n "$D" ] && cd "$D" 2> /dev/null && pwd -P)
  [[ $p == "$S/tmp/"?* || $p == "$TROOT/"?* ]] ||
    { echo "FAIL  $k run: its trailer's dir '$D' is under neither TMPDIR nor TROOT; $k's checks that need one are skipped"; FAIL=1; return 1; }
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
# arguments), no stdout, no new dir or follow-up, and no prompt reaching the CLI (run-codex.sh asks its version first).
cs_refusals() {
  local k="$1" x="$SK/$1/scripts" n rc root="$TROOT"
  [ "$k" = claude ] && root="$S/tmp"
  n=$(cs_count "$root" "$k")
  rm -f "$S/calls/"*
  cs_call "$x/run-$k.sh" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "$k refuses no arguments" sh -c '[ "$0" -ne 0 ] && [ ! -s "$1" ] && [ ! -e "$2" ]' "$rc" "$S/o" "$S/calls/$k.argv"
  cs_call "$x/run-$k.sh" "$S/missing.md" "$S/plain" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "$k run refuses a missing prompt file, and makes no dir" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && grep -q "^ERROR: prompt file not found: " "$2" &&
    [ "$3" -eq "$4" ] && [ ! -e "$5" ]' "$rc" "$S/o" "$S/e" "$(cs_count "$root" "$k")" "$n" "$S/calls/$k.argv"
  cs_call "$x/resume-$k.sh" "$3" "$P" "$2" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "$k resume refuses an id its dir does not record" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && grep -q "^ERROR: session id mismatch: " "$2" &&
    [ ! -e "$3/followup-3.md" ] && [ ! -e "$4" ]' "$rc" "$S/o" "$S/e" "$2" "$S/calls/$k.argv"
  cs_call "$x/resume-$k.sh" "not an id" "$P" "$2" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "$k resume refuses a malformed id" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && grep -q "^ERROR: session id does not look like .*: not an id$" "$2" &&
    [ ! -e "$3/followup-3.md" ] && [ ! -e "$4" ]' "$rc" "$S/o" "$S/e" "$2" "$S/calls/$k.argv"
  mkdir "$S/nosid-$k"
  cs_call "$x/resume-$k.sh" "" "$P" "$S/nosid-$k" > "$S/o" 2> "$S/e"; rc=$?
  cs_t "$k resume refuses no id when its dir records none" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && grep -q "^ERROR: no session id supplied and no " "$2" &&
    [ -z "$(ls "$3")" ] && [ ! -e "$4" ]' "$rc" "$S/o" "$S/e" "$S/nosid-$k" "$S/calls/$k.argv"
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
  cs_call "$SK/$1/scripts/run-$1.sh" "$P" "$S/repo" > "$S/o" 2> "$S/e"; rc=$?; cs_made
  cs_mode "$1" ""
  cs_t "$1 run: $4 exits $3, the trailer still last" sh -c '[ "$0" -eq "$1" ] && [ "$(tail -n "$2" "$3" | sed "s/=.*//" | tr "\n" " ")" = "$4 " ]' \
    "$rc" "$3" "${#keys[@]}" "$S/o" "$KEYS"
}

# --- codex -------------------------------------------------------------------------
if cs_consult codex "$S/plain" log.jsonl log.jsonl "codex_home log.jsonl model prompt.md response.md sandbox session_id" \
  "codex_home followup-1.md followup-2.md log.jsonl model prompt.md response-1.md response-2.md response.md sandbox session_id" \
  codex.stdin resume; then
  cs_t "codex run: the prompt is the memo line, a blank line and the prompt" cmp -s "$S/sent.md" "$D/prompt.md"
  cs_refusals codex "$D" 0c0dec00-0000-4000-8000-0000000000ff
fi
cs_failed codex silent 1 "an exit 0 with no answer"
cs_mode codex image
cs_call "$SK/codex/scripts/image-codex.sh" "$P" "$S/out" low gpt-5.6-luna "$S/ref.png" > "$S/o" 2> "$S/e"; rc=$?; cs_made
cs_mode codex ""
cs_t "codex image: exit 0, its six-line trailer last, the saved image named" sh -c '[ "$0" -eq 0 ] && [ "$(tail -n 6 "$1" | sed "s/=.*//" | tr "\n" " ")" = "CODEX_DIR SESSION_ID RESPONSE_FILE LOG_FILE OUT_DIR IMAGE_FILES " ] &&
  [ "$(sed -n "s/^IMAGE_FILES=//p" "$1")" = "$2/image-1.png" ] && [ "$(head -n 1 "$3")" = "You are a subagent. Don'\''t run memo." ]' "$rc" "$S/o" "$S/out" "$S/calls/codex.stdin"

# --- claude ------------------------------------------------------------------------
if cs_consult claude "$S/plain" log.json log-N.json "account cwd log.json model prompt.md prompt.original.md response.md role sandbox session_id stderr.log" \
  "account cwd followup-1.md followup-2.md log-1.json log-2.json log.json model prompt.md prompt.original.md response-1.md response-2.md response.md role sandbox session_id stderr-1.log stderr-2.log stderr.log" \
  claude.stdin --resume; then
  cs_t "claude run: the prompt opens with the memo line, then the reviewer framing, and ends with the prompt" sh -c '[ "$(head -n 1 "$0")" = "You are a subagent. Don'\''t run memo." ] &&
    sed -n 2p "$0" | grep -q "^You are being consulted as an independent reviewer" && [ "$(tail -n 2 "$0")" = "$(cat "$1")" ]' "$D/prompt.md" "$P"
  cs_refusals claude "$D" 0c0dec00-0000-4000-8000-0000000000ff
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
cs_mode kimi write
cs_call "$SK/kimi/scripts/run-kimi.sh" "$P" "$S/repo" > "$S/o" 2> "$S/e"; rc=$?; cs_made
cs_mode kimi ""
cs_t "kimi run: a write in the cwd is reported as FILES_CHANGED=DETECTED" sh -c '[ "$0" -eq 0 ] && [ "$(tail -n 1 "$1")" = FILES_CHANGED=DETECTED ]' "$rc" "$S/o"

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
