#!/usr/bin/env bash
# Smoke test for the codex, claude and kimi skills' consult scripts (run-*.sh, resume-*.sh, image-codex.sh) on the
# fixture in tests/fixtures/consult.sh; smoke-consult-worker.sh runs them under a Gemini worker, a consult and a writer.
# shellcheck disable=SC2016 # literal $… in sh -c bodies
# shellcheck source=fixtures/consult.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/consult.sh"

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
  cs_t "codex: the run and both resumes pass --ignore-rules, and the resume runs in the cwd the run recorded" sh -c '
    [ "$(cut -d" " -f1 "$0" | tr "\n" " ")" = "yes yes yes " ] && [ "$(cut -d" " -f2 "$0" | tr "\n" " ")" = "--json resume resume " ] &&
    [ "$(cat "$1")" = "$2" ] && [ "$(cat "$3/cwd")" = "$2" ] && [ "$(sed -n 2,4p "$4" | tr "\n" " ")" = "-C $2 resume " ]' \
    "$S/calls/codex.calls" "$S/calls/codex.cwd" "$S/plain" "$D" "$S/calls/codex.argv"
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
cs_t "codex image: the run is read-only and names its approvals: no escalation, no auto-reviewer" sh -c '[ "$0" -eq 0 ] &&
  [ "$(grep -A 1 -xF -- --sandbox "$1" | tail -n 1)" = read-only ] &&
  [ "$(grep -A 1 -xF -- -c "$1" | grep -E "^approval" | tr "\n" " ")" = "approval_policy=\"never\" approvals_reviewer=\"user\" " ]' "$rc" "$S/calls/codex.argv"
XS=0c0dec00-0000-4000-8000-000000000001
cs_t "codex image: exit 0, the six-line trailer last, the id read past a diagnostic, the named image copied from generated_images" sh -c '[ "$0" -eq 0 ] &&
  [ "$(tail -n 6 "$1" | sed "s/=.*//" | tr "\n" " ")" = "CODEX_DIR SESSION_ID RESPONSE_FILE LOG_FILE OUT_DIR IMAGE_FILES " ] && grep -qx "SESSION_ID=$5" "$1" &&
  [ "$(sed -n "s/^IMAGE_FILES=//p" "$1")" = "$2/image-1.png" ] && cmp -s "$2/image-1.png" "$4/generated_images/$5/exec-1.png" &&
  [ "$(head -n 1 "$3")" = "You are a subagent. Don'\''t run memo." ]' "$rc" "$S/o" "$S/out" "$S/calls/codex.stdin" "$S/home/.codex" "$XS"
cs_call "$SK/codex/scripts/image-codex.sh" "$P" "$S/out" low gpt-5.6-luna "$S/ref.png" > "$S/o" 2> "$S/e"; rc=$?
cs_mode codex ""
cs_placed "$S/o" CODEX_DIR "codex image with a reference"
cs_t "codex image: a reference image reaches the CLI after -i" sh -c '[ "$0" -eq 0 ] && [ "$(grep -A 1 -xF -- -i "$1" | tail -n 1)" = "$2" ]' "$rc" "$S/calls/codex.argv" "$S/ref.png"
# --- image copies: each case has its own out dir, and one that plants files its own Codex home ---------------------
# cs_img <out dir> <codex home, "" for ~/.codex> <reply> [name=value...]: an image run whose CLI replies <reply>; exit in IRC.
cs_img() {
  local out=$1 home=$2
  printf %s "$3" > "$S/mode/codex-reply" && shift 3 && rm -f "$S/calls/"* || return 1
  cs_call CODEX_HOME="$home" "$@" "$SK/codex/scripts/image-codex.sh" "$P" "$out" > "$S/o" 2> "$S/e"; IRC=$?
  rm -f "$S/mode/codex-reply"
}
TAB=$'\t' ESC=$'\033' IH="$S/ih" GA="$S/ih/a/generated_images/$XS" GB="$S/ih/b/generated_images/$XS" GC="$S/ih/c/generated_images/$XS"
{ mkdir -p "$IH/a" "$IH/b" "$GC" "$IH/c/generated_images/other" "$IH/h/generated_images" "$S/io-b" "$S/nlh" "$S/nlh"$'\n' "$S/catfail" \
  "$S/rmfail" "$IH/lt" "$IH/ls/generated_images" "$IH/real/$XS" && ln -s "$IH/real" "$IH/lt/generated_images" &&
  ln -s "$IH/real/$XS" "$IH/ls/generated_images/$XS" && ln -s "$IH/a" "$IH/a-link" && ln -s "$IH/c" "$IH/c-link" &&
  ln -s "$S/home" "$S/home-link" && mkdir -p "$IH/dash/-" "$S/io-a" && ln -s /dev/null "$S/io-a/null.png" && ln -s "$S/nlh"$'\n' "$S/nlh-link" &&
  printf old > "$S/io-b/hero.png" && printf old > "$S/io-b/hero-v2.png" && ln -s "$S/nowhere" "$S/io-b/logo.png" &&
  printf real > "$S/real.png" && ln -s "$S/real.png" "$GC/exec-link.png" && printf 'png 9' > "$IH/c/generated_images/other/exec-1.png" &&
  printf 'png 0' > "$IH/h/generated_images/exec-1.png" && echo approve-for-me > "$S/home/.agents/codex-sandbox" &&
  printf '#!%s\ncase "$*" in *generated_images*exec-2.png) printf partial; exit 1 ;; esac\nexec %s "$@"\n' "$(readlink "$S/bin/bash")" \
    "$(readlink "$S/bin/cat")" > "$S/catfail/cat" && printf '#!%s\ncase "$*" in */io-e2/*) exit 1 ;; esac\nexec %s "$@"\n' \
    "$(readlink "$S/bin/bash")" "$(readlink "$S/bin/rm")" > "$S/rmfail/rm" && chmod 755 "$S/catfail/cat" "$S/rmfail/rm"; } || { echo "FAIL  fixture setup: image homes and out dirs"; exit 1; }
cs_mode codex image
cs_img "$S/io-a" "$IH/a-link" "IMAGE=exec-2.png AS=second.png
IMAGE=$IH/a/generated_images/$XS/exec-1.png${TAB}AS=first.png
IMAGE=exec-3.png AS=null.png"
rm -f "$S/home/.agents/codex-sandbox"
cs_t "codex image: on an opted-in host still read-only, never escalating; the named images copied byte for byte, in reply order, \
a link to /dev/null passed over" sh -c '[ "$0" -eq 0 ] &&
  [ "$(grep -A 1 -xF -- --sandbox "$1" | tail -n 1)" = read-only ] && ! grep -qx -- --approve-for-me "$1" && grep -qxF "approvals_reviewer=\"user\"" "$1" &&
  grep -qxF "declare -x CODEX_HOME=\"$2/ih/a\"" "$3" &&
  [ "$(sed -n "s/^IMAGE_FILES=//p" "$4")" = "$2/io-a/second.png;$2/io-a/first.png;$2/io-a/null-v2.png" ] &&
  cmp -s "$2/io-a/second.png" "$5/exec-2.png" && cmp -s "$2/io-a/first.png" "$5/exec-1.png" && cmp -s "$2/io-a/null-v2.png" "$5/exec-3.png"' "$IRC" "$S/calls/codex.argv" "$S" "$S/calls/codex.env" "$S/o" "$GA"
cs_img "$S/io-b" "$IH/b" "IMAGE=exec-1.png AS=hero.png
IMAGE=exec-2.png AS=logo.png
IMAGE=exec-3.png AS=photo.jpg
IMAGE=exec-1.png AS=again.png
IMAGE=EXEC-1.PNG AS=alias.png"
cs_t "codex image: a taken name, a dangling link included, gets the next free -vN; a .jpg name keeps image_gen's png; a source, \
in any letter case, is copied once" sh -c '[ "$0" -eq 0 ] && [ "$(cat "$1/hero.png" "$1/hero-v2.png")" = oldold ] && [ -L "$1/logo.png" ] &&
  cmp -s "$1/hero-v3.png" "$2/exec-1.png" && cmp -s "$1/logo-v2.png" "$2/exec-2.png" && cmp -s "$1/photo.png" "$2/exec-3.png" &&
  grep -q "^WARNING: already copied: " "$3" && grep -q "^WARNING: not an image this session saved: IMAGE=EXEC-1.PNG " "$3" &&
  [ "$(ls "$1" | tr "\n" " ")" = "hero-v2.png hero-v3.png hero.png logo-v2.png logo.png photo.png " ]' "$IRC" "$S/io-b" "$GB" "$S/e"
cs_img "$S/io-c" "$IH/c" "IMAGE=$GC/../$XS/exec-1.png AS=a.png
IMAGE=$IH/c-link/generated_images/$XS/exec-1.png AS=f.png
IMAGE=$IH/c/generated_images/other/exec-1.png AS=b.png
IMAGE=exec-link.png AS=c.png
IMAGE=exec-1.png AS=.hidden.png
IMAGE=exec-1.png AS=sub/d.png
IMAGE=exec-1.png AS=notes.txt
IMAGE=exec-1.png${ESC}[2J
IMAGE=exec-1.pngtAS=e.png"
cs_t "codex image: lines naming a .. path, a linked path, another dir, a link, a dotfile, a path, a non-image, no AS or a fake tab \
copy nothing: exit 4" sh -c '[ "$0" -eq 4 ] && [ -z "$(ls -A "$1")" ] && [ "$(grep -c "^WARNING: " "$2")" -eq 9 ] && grep -qx "IMAGE_FILES=" "$4" &&
    grep -qxF "NOTE: 3 image(s) in $3 were not copied" "$2" && ! grep -qF "$5" "$2"' "$IRC" "$S/io-c" "$S/e" "$GC" "$S/o" "$ESC"
RL=""; for k in lt ls; do cs_img "$S/io-$k" "$IH/$k" "IMAGE=exec-1.png AS=k.png"; RL="$RL$IRC $(grep -c " is missing or a link," "$S/e") "; done
cs_t "codex image: a generated_images or session dir that is a link is not read, though the image is there: exit 4" sh -c '
  [ "$0" = "4 1 4 1 " ] && [ -z "$(ls -A "$1")$(ls -A "$2")" ]' "$RL" "$S/io-lt" "$S/io-ls"
printf 1 > "$S/mode/codex-exit" && cs_img "$S/io-d" "" "IMAGE=exec-1.png AS=d.png"; R1=$IRC
rm -f "$S/mode/codex-exit" && cs_img "$S/io-d" "" "IMAGE=exec-1.png AS=d.png
IMAGEGEN_UNAVAILABLE=usage limit"
cs_t "codex image: a failed turn, or one that also says unavailable, copies nothing (exits 1 and 3)" sh -c '[ "$0" -eq 1 ] && [ "$1" -eq 3 ] &&
  [ -z "$(ls -A "$2")" ] && grep -qx "IMAGE_FILES=" "$3"' "$R1" "$IRC" "$S/io-d" "$S/o"
RE="IMAGE=$S/home-link/.codex/generated_images/$XS/exec-1.png AS=ok.png
IMAGE=exec-2.png AS=e.png"
cs_img "$S/io-e" "" "$RE" PATH="$S/catfail:$S/bin" HOME="$S/home-link/"
cs_t "codex image: a copy that fails midway is removed, the others kept; an empty CODEX_HOME is unset; a path through the \
home Codex was given is the session dir" sh -c '[ "$0" -eq 0 ] &&
  [ "$(ls "$1")" = ok.png ] && grep -qx "IMAGE_FILES=$1/ok.png" "$3" && grep -q "^WARNING: copying .* failed: removed it$" "$2" &&
  ! grep -q "^declare -x CODEX_HOME=" "$4"' "$IRC" "$S/io-e" "$S/e" "$S/o" "$S/calls/codex.env"
cs_img "$S/io-e2" "" "$RE" PATH="$S/rmfail:$S/catfail:$S/bin" HOME="$S/home-link/"
cs_t "codex image: a partial copy that cannot be removed is named, and the run still ends with the trailer" sh -c '[ "$0" -eq 0 ] &&
  [ "$(tail -n 1 "$3")" = "IMAGE_FILES=$1/ok.png" ] && grep -qxF "WARNING: copying $4/exec-2.png to $1/e.png failed, and the \
partial copy could not be removed: $1/e.png" "$2"' "$IRC" "$S/io-e2" "$S/e" "$S/o" "$S/home/.codex/generated_images/$XS"
mkdir -p "$S/io-g" && chmod 555 "$S/io-g" && cs_img "$S/io-g" "" "IMAGE=exec-1.png AS=g.png"
if [ -w "$S/io-g" ]; then echo "skip  codex image: an out dir that refuses writes (running as root)"; else
  cs_t "codex image: an out dir that refuses the copy says so, not that the name was taken: exit 4" sh -c '[ "$0" -eq 4 ] &&
    grep -qxF "WARNING: could not create $1/g.png: not copied (the image: $2/exec-1.png)" "$3"' "$IRC" "$S/io-g" \
    "$S/home/.codex/generated_images/$XS" "$S/e"; fi
chmod 755 "$S/io-g"
: > "$S/mode/codex-noid" && cs_img "$S/io-h" "$IH/h" "IMAGE=exec-1.png AS=h.png"
rm -f "$S/mode/codex-noid"
cs_t "codex image: with no session id nothing is looked up, not even a decoy at generated_images' top: exit 4" sh -c '[ "$0" -eq 4 ] &&
  [ -z "$(ls -A "$1")" ] && grep -q "^WARNING: no session id in " "$2"' "$IRC" "$S/io-h" "$S/e"
# A name taken between the slot check and the claim, by a DEBUG trap from BASH_ENV that also turns POSIX mode on
# (POSIXLY_CORRECT makes bash skip BASH_ENV); bash before 5.1 has no process substitution in POSIX mode.
if ((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1] >= 501)); then
  { mkdir -p "$S/io-p" && cat > "$S/race.sh"; } << 'EOF' || { echo "FAIL  fixture setup: the claim race hook"; exit 1; }
set -o posix; set -T
trap '[[ $BASH_COMMAND == "rc=0" && ${f:-} == */p.png ]] && printf taken > "$f"' DEBUG
EOF
  cs_img "$S/io-p" "" "IMAGE=exec-1.png AS=p.png" BASH_ENV="$S/race.sh"
  cs_t "codex image: in POSIX mode a name taken between the check and the claim is kept, and the copy takes the next slot" sh -c '
    [ "$0" -eq 0 ] && [ "$(cat "$1/p.png")" = taken ] && cmp -s "$1/p-v2.png" "$3/exec-1.png" && grep -qx "IMAGE_FILES=$1/p-v2.png" "$4" &&
    ! grep -q "^WARNING: " "$2"' "$IRC" "$S/io-p" "$S/e" "$S/home/.codex/generated_images/$XS" "$S/o"
else
  echo "skip  codex image: a claim race in POSIX mode (bash $BASH_VERSION)"
fi
n=$(cs_dirs)
cs_img "$S/io-f" "$S/nohome" ""; R1=$IRC
cs_img "$S/io-f" "$S/nlh-link" ""
cs_t "codex image: a CODEX_HOME that is no dir, or resolves to a name ending in a newline, exits 2 before any dir is made" sh -c '[ "$0" -eq 2 ] &&
  [ "$1" -eq 2 ] && [ ! -e "$2" ] && [ "$(ls "$3" | wc -l)" -eq "$4" ] && [ ! -e "$5" ]' "$R1" "$IRC" "$S/io-f" "$CR" "$n" "$S/calls/codex.argv"
(cd "$IH/dash" && cs_img "$S/io-m" - "IMAGE=exec-1.png AS=m.png" OLDPWD="$IH/a"; echo "$IRC" > "$S/m.rc")
cs_t "codex image: CODEX_HOME=- is the dir named -, never the previous dir" sh -c '[ "$(cat "$0")" -eq 0 ] &&
  cmp -s "$1/m.png" "$2/generated_images/$3/exec-1.png"' "$S/m.rc" "$S/io-m" "$IH/dash/-" "$XS"
cs_mode codex ""
mkdir -p "$S/home/.codex/sessions/2026" &&
  printf '{"type":"session_meta","payload":{"id":"%s","cwd":"%s"}}\n' "$U" "$S/plain" > "$S/home/.codex/sessions/2026/rollout-0-$U.jsonl"
cs_call "$SK/codex/scripts/resume-codex.sh" "$U" "$P" > "$S/o" 2> "$S/e"; rc=$?
cs_placed "$S/o" CODEX_DIR "codex resume into a fresh dir"
cs_t "codex resume: a UUID alone resumes in a fresh dir on the home that holds its rollout, from the session's cwd" sh -c '[ "$0" -eq 0 ] &&
  [ "$(sed -n "s/^SESSION_ID=//p" "$1")" = "$2" ] && [ "$(cat "$(sed -n "s/^CODEX_DIR=//p" "$1")/codex_home")" = "$3" ] && [ "$(cat "$4")" = "$5" ] &&
  [ "$(grep -A 1 -xF -- -C "$6" | tail -n 1)" = "$5" ]' "$rc" "$S/o" "$U" "$S/home/.codex" "$S/calls/codex.cwd" "$S/plain" "$S/calls/codex.argv"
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
  cs_mode codex image
  cs_call "$SK/codex/scripts/image-codex.sh" "$P" "$S/out" > "$S/o" 2> "$S/e" && grep -qx -- --ignore-rules "$S/calls/codex.argv" || { cs_mode codex ""; return 1; }
  cs_mode codex ""
  IMGD=$(cs_key CODEX_DIR "$S/o") && [[ ${IMGD##*/} == codex-img-* ]] && [ ! -e "$IMGD/sandbox" ]
}
# The settings the last codex call got through -c that decide its sandbox, space-separated.
cs_sbargs() { grep -A 1 -xF -- -c "$S/calls/codex.argv" | grep -E '^(sandbox_mode|approval_policy|approvals_reviewer)=' | tr '\n' ' '; }
cs_t "codex image: the run passes --ignore-rules, and its dir records no sandbox" cs_imgdir
cs_nocodex "codex resume refuses an image run's dir: a new run with the image attached replaces a revision" "not a codex consult dir" \
  "$SK/codex/scripts/resume-codex.sh" "" "$P" "${IMGD:-$CR/codex-img-missing0}"
# cs_rsb <n> <recorded sandbox, or none> <opt-in, or ""> <settings> [<dir name> <record when none>]: a resume of a run's
# dir recording that sandbox, on a machine with or without the opt-in, passes exactly those settings, and leaves the
# record as it was (none: read-only, or the record named).
cs_rsb() {
  local d="$CR/${5:-codex-rsb0000$1}" rc
  mkdir -m 700 "$d" && printf '%s' "$U" > "$d/session_id" && : > "$d/codex_home" && printf '%s' "$S/plain" > "$d/cwd" || return 1
  [ "$2" = none ] || printf '%s' "$2" > "$d/sandbox"
  [ -z "$3" ] || echo approve-for-me > "$S/home/.agents/codex-sandbox"
  rm -f "$S/calls/"*
  cs_call "$SK/codex/scripts/resume-codex.sh" "" "$P" "$d" > "$S/o" 2> "$S/e"; rc=$?
  rm -f "$S/home/.agents/codex-sandbox"
  [ "$rc" -eq 0 ] && [ "$(cs_sbargs)" = "$4 " ] && [ "$(cat "$d/sandbox")" = "$([ "$2" = none ] && echo "${6:-read-only}" || echo "$2")" ]
}
# cs_rrun <sandbox asked> <opt-in, or ""> <flag> <settings>: a run passes that sandbox flag (--sandbox with the sandbox
# asked) and exactly those settings.
cs_rrun() {
  local rc
  [ -z "$2" ] || echo approve-for-me > "$S/home/.agents/codex-sandbox"
  rm -f "$S/calls/"*
  cs_call "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain" "" "$1" > "$S/o" 2> "$S/e"; rc=$?
  rm -f "$S/home/.agents/codex-sandbox"
  [ "$rc" -eq 0 ] && grep -qxF -- "$3" "$S/calls/codex.argv" && [ "$(cs_sbargs)" = "$4" ] &&
    { [ "$3" != --sandbox ] || [ "$(grep -A 1 -xF -- --sandbox "$S/calls/codex.argv" | tail -n 1)" = "$1" ]; }
}
AFM='sandbox_mode="workspace-write" approval_policy="on-request" approvals_reviewer="auto_review"'
NOESC='approval_policy="never" approvals_reviewer="user"'
cs_t "codex run: read-only names its approvals: no escalation, no auto-reviewer" cs_rrun read-only "" --sandbox "$NOESC "
cs_t "codex run: workspace-write names them the same way" cs_rrun workspace-write "" --sandbox "$NOESC "
cs_t "codex run: on an opted-in machine read-only becomes --approve-for-me, with no settings of its own" cs_rrun read-only 1 --approve-for-me ""
cs_t "codex resume: a read-only run's dir resumes read-only" cs_rsb 1 read-only "" "sandbox_mode=\"read-only\" $NOESC"
cs_t "codex resume: a workspace-write run's dir resumes workspace-write" cs_rsb 2 workspace-write "" "sandbox_mode=\"workspace-write\" $NOESC"
cs_t "codex resume: a dir with no record resumes read-only, and now records it" cs_rsb 3 none "" "sandbox_mode=\"read-only\" $NOESC"
cs_t "codex resume: on an opted-in machine a dir with no record resumes as that machine's read-only does, and records it" \
  cs_rsb 0 none 1 "$AFM" codex-rsb0000a approve-for-me
cs_t "codex resume: on an opted-in machine an approve-for-me run's dir resumes with approve-for-me spelled out" cs_rsb 4 approve-for-me 1 "$AFM"
cs_t "codex resume: on an opted-in machine a read-only run's dir resumes upgraded, as a run would" cs_rsb 5 read-only 1 "$AFM"
cs_t "codex resume: without the opt-in an approve-for-me run's dir resumes read-only, and nothing escalates" cs_rsb 6 approve-for-me "" "sandbox_mode=\"read-only\" $NOESC"
mkdir -m 700 "$CR/codex-rsb00007" && printf '%s' "$U" > "$CR/codex-rsb00007/session_id" && printf danger-full-access > "$CR/codex-rsb00007/sandbox" &&
  rm -f "$S/calls/"* || { echo "FAIL  fixture setup: a dir recording an unknown sandbox"; exit 1; }
cs_call "$SK/codex/scripts/resume-codex.sh" "" "$P" "$CR/codex-rsb00007" > "$S/o" 2> "$S/e"; rc=$?
cs_t "codex resume: a dir recording any other sandbox is refused before the CLI runs" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] &&
  grep -q "^ERROR: .*records no sandbox this script runs: danger-full-access" "$2" && [ ! -e "$3" ]' "$rc" "$S/o" "$S/e" "$S/calls/codex.argv"
# An empty record, and one that is no regular file, are refused too. The smoke holds the FIFO open, so a write to it
# cannot block the run, and nothing outlives the smoke.
mkdir -m 700 "$CR/codex-rsb00008" "$CR/codex-rsb00009" && printf '%s' "$U" > "$CR/codex-rsb00008/session_id" &&
  printf '%s' "$U" > "$CR/codex-rsb00009/session_id" && : > "$CR/codex-rsb00008/sandbox" && mkfifo "$CR/codex-rsb00009/sandbox" ||
  { echo "FAIL  fixture setup: dirs recording an empty or a FIFO sandbox"; exit 1; }
rm -f "$S/calls/"*
cs_call "$SK/codex/scripts/resume-codex.sh" "" "$P" "$CR/codex-rsb00008" > "$S/o" 2> "$S/e"; rc=$?
cs_t "codex resume: a dir with an empty sandbox record is refused before the CLI runs" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] &&
  grep -q "^ERROR: .*records no sandbox this script runs: nothing readable" "$2" && [ ! -e "$3" ]' "$rc" "$S/o" "$S/e" "$S/calls/codex.argv"
exec 7<> "$CR/codex-rsb00009/sandbox"
cs_call "$SK/codex/scripts/resume-codex.sh" "" "$P" "$CR/codex-rsb00009" > "$S/o" 2> "$S/e"; rc=$?
exec 7>&-
cs_t "codex resume: a dir whose sandbox record is a FIFO is refused before the CLI runs" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] &&
  grep -q "^ERROR: .*records no sandbox this script runs: nothing readable" "$2" && [ ! -e "$3" ]' "$rc" "$S/o" "$S/e" "$S/calls/codex.argv"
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
# The Gemini consult scripts and their admission, on the bash this job runs: stock 3.2 on macOS.
for f in run-gemini.sh resume-gemini.sh fetch-gemini.sh consult-lib.sh; do
  cs_t "gemini: $f parses" bash -n "$ROOT/skills/gemini/scripts/$f"
done
# cs_admit <kind> [name=value...]: consult-lib.sh's gc_admit under set -euo pipefail, as the scripts run it, unmarked
# unless given; detached where fd_run exists, so no session or consult running this smoke lends it a mark. A refusal's
# cause depends on the platform, so only its shape is pinned.
if [ "$(uname -s)" = Linux ] && command -v python3 > /dev/null && command -v setsid > /dev/null; then
  # shellcheck disable=SC2034 # read by the fixture
  FD_DIR="$S/fd"
  # shellcheck source=fixtures/fake-director.sh
  . "$ROOT/tests/fixtures/fake-director.sh"
  fd_init || { echo "FAIL  fixture setup: the fake directors"; exit 1; }
fi
cs_admit() {
  local k=$1
  shift
  set -- "$ENV_BIN" -u AGENT_CONSULT -u AGENT_WRITER -u GEMINI_WORKER -u CREW_WORKER -u AGENT_MAY_START ${@+"$@"} bash -c \
    'set -euo pipefail; . "$0"; gc_admit "$1"; echo admitted' "$ROOT/skills/gemini/scripts/consult-lib.sh" "$k"
  if declare -F fd_run > /dev/null; then
    (unset AGENT_CONSULT AGENT_WRITER GEMINI_WORKER CREW_WORKER AGENT_MAY_START && fd_run plain "$S/adm" -- "$@")
  else
    "$@" < /dev/null > "$S/adm.out" 2> "$S/adm.err"
  fi
}
cs_admit_refused() { [ "$1" -eq 2 ] && [ ! -s "$S/adm.out" ] && [ "$(grep -c '' "$S/adm.err")" -eq 1 ] && grep -q '^ERROR: ' "$S/adm.err"; }
cs_admit consult; rc=$?
cs_t "gemini: gc_admit consult admits an unmarked caller" sh -c '[ "$0" -eq 0 ] && [ "$(cat "$1")" = admitted ] && [ ! -s "$2" ]' "$rc" "$S/adm.out" "$S/adm.err"
cs_admit consult AGENT_CONSULT=1; rc=$?
cs_t "gemini: gc_admit consult refuses a consult" cs_admit_refused "$rc"
cs_admit gemini CREW_WORKER=1; rc=$?
cs_t "gemini: gc_admit gemini refuses a crew worker with no director and no grant" cs_admit_refused "$rc"
cs_admit bogus; rc=$?
cs_t "gemini: gc_admit refuses an unknown kind" eval 'cs_admit_refused "$rc" && grep -q "unknown kind: bogus" "$S/adm.err"'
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
