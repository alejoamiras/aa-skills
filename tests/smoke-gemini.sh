#!/usr/bin/env bash
# Smoke test for the gemini skill's consult scripts: skills/gemini/scripts beside two stub engines and lib/consult.sh, a
# temp HOME and TMPDIR. Consult dirs land under HOME's .cache/consult. The stub engines/agy answers auth with key unless
# a case says otherwise, so every key-mode case runs as today. The real api launcher is staged only beside a synthetic
# api.ts; the real agy launcher only in agy_stage's tree, beside the real engine with a staged home and a stand-in agy.
# shellcheck disable=SC2016 # literal $… in sh -c bodies
set -uo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="$(mktemp -d)" && S="$(cd "$S" && pwd -P)" || { echo "FAIL  fixture setup: a temp dir"; exit 1; }
trap '[ -n "${KEEP:-}" ] && echo "kept $S" || rm -rf "$S"' EXIT
# The skill sits in a tree of its own, lib/ beside skills/, as in a clone. The stub copies the caller's stderr file at entry, so a trailer printed after the engine starts cannot pass.
export HOME="$S/home" TMPDIR="$S/tmp" GM_CALLS="$S/calls" GM_ERR="$S/e" GM_SNAP="$S/snap"
RUN="$HOME/.claude/skills/gemini/scripts/run-gemini.sh"
RES="$HOME/.claude/skills/gemini/scripts/resume-gemini.sh"
FET="$HOME/.claude/skills/gemini/scripts/fetch-gemini.sh"
ENG="$S/tree/skills/gemini/engines/api"
P="$S/prompt.md"
{ mkdir -p "$HOME/.agents" "$HOME/.claude/skills" "$TMPDIR" "$S/caller/rel" "$S/other" "$S/tree/skills/gemini/engines" &&
  cp -R "$ROOT/skills/gemini/scripts" "$S/tree/skills/gemini/scripts" && ln -s "$S/tree/skills/gemini" "$HOME/.claude/skills/gemini" &&
  mkdir "$S/tree/lib" && cp "$ROOT/lib/models.sh" "$ROOT/lib/models.json" "$ROOT/lib/consult.sh" "$ROOT/lib/director.sh" "$ROOT/lib/agy-repo.sh" "$S/tree/lib/" &&
  printf 'Review this.\nSecond line.\n' > "$P"; } || { echo "FAIL  fixture setup: the scripts tree, HOME and the prompt"; exit 1; }
FAIL=0

gm_t() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
gm_tn() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "FAIL  $label (expected failure)"; FAIL=1; else echo "ok    $label"; fi; }
gm_key() { sed -n "s/^$1=//p" "$2"; }
CR="$HOME/.cache/consult"
gm_dirs() { ls -A "$CR" 2> /dev/null | wc -l; }

cat > "$ENG" << 'STUB' || { echo "FAIL  fixture setup: write the stub"; exit 1; }
#!/usr/bin/env bash
cat "$GM_ERR" > "$GM_SNAP" 2> /dev/null
{ pwd -P; printf '%s\n' "$@"; } > "$GM_CALLS"
printf 'abc' > "$1/id.txt"
printf 'stub answer\n' > "$1/response.md"
echo "OK: gemini-4-carbon in=1 cached=0 thought=0 out=1 total=2"
STUB
chmod 755 "$ENG" || { echo "FAIL  fixture setup: make the stub executable"; exit 1; }
# The scripts run it under env -i, so it reads its answers from files beside it: auth.out and auth.rc for auth, and
# mode (answer, tool or partial) for a consult, whose argv, cwd and environment it records in calls.
AGY="$S/tree/skills/gemini/engines"
cat > "$AGY/agy" << 'STUB' || { echo "FAIL  fixture setup: write the agy stub"; exit 1; }
#!/bin/bash
PATH=/usr/bin:/bin
h="${BASH_SOURCE[0]%/*}"
case $1 in
  auth) : > "$h/auth.called"; printf '%s\n' "$(< "$h/auth.out")"; exit "$(< "$h/auth.rc")" ;;
  consult)
    { pwd -P; printf '%s\n' "$@" "WORKER_PATH=${WORKER_PATH-}" "HOME=${HOME-unset}" "GM_CALLS=${GM_CALLS-unset}"; } > "$h/calls"
    s=""; [ "$3" = 0 ] || s="-$3"
    case $(< "$h/mode") in
      answer) printf 'agy answer %s\n' "$3" > "$2/response$s.md"; echo "OK: gemini-4-carbon in=1000 cached=500 thought=? out=10 total=1510" ;;
      tool) printf 'ERROR: turn %s ended tool\nNEXT: ask again\n' "$3"; printf 'tool\n' > "$2/ended$s.txt" ;;
      *) echo "ERROR: turn $3 was sent and left no full record" ;;
    esac
    ;;
esac
STUB
gm_auth() { printf '%s' "$1" > "$AGY/auth.out" && printf '%s' "$2" > "$AGY/auth.rc"; }
{ chmod 755 "$AGY/agy" && gm_auth key 0 && echo answer > "$AGY/mode"; } || { echo "FAIL  fixture setup: the agy stub's answers"; exit 1; }

# --- refusals before the per-call dir exists ------------------------------------
N0=$(gm_dirs)
(cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "config: none gives exit 2, no stdout, no dir, 'no engine configured'" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && [ "$(ls -A "$2" | wc -l)" -eq "$3" ] && grep -qx "ERROR: no engine configured" "$4"' "$rc" "$S/o" "$CR" "$N0" "$S/e"
echo stub > "$HOME/.agents/gemini-engine" || { echo "FAIL  fixture setup: the stub config"; exit 1; }
(cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "config: 'stub' gives exit 2, no stdout, no dir, and names the file" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && [ "$(ls -A "$2" | wc -l)" -eq "$3" ] && grep -qF "$4" "$5"' "$rc" "$S/o" "$CR" "$N0" "$HOME/.agents/gemini-engine" "$S/e"
echo api > "$HOME/.agents/gemini-engine" || { echo "FAIL  fixture setup: the api config"; exit 1; }
# No table: a run that needs the default effort stops before the engine, its auth or a dir.
{ mv "$S/tree/lib/models.json" "$S/models.off" && rm -f "$AGY/auth.called"; } || { echo "FAIL  fixture setup: hide the table"; exit 1; }
(cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "table: none gives exit 2, one ERROR line, no stdout, no dir, no auth, no engine" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && [ "$(ls -A "$2" | wc -l)" -eq "$3" ] && [ "$(wc -l < "$4")" -eq 1 ] && grep -q "^ERROR: lib/models.json is missing" "$4" && [ ! -e "$5" ] && [ ! -e "$6" ] && [ ! -e "$7" ]' "$rc" "$S/o" "$CR" "$N0" "$S/e" "$GM_CALLS" "$AGY/calls" "$AGY/auth.called"
mv "$S/models.off" "$S/tree/lib/models.json" || { echo "FAIL  fixture setup: restore the table"; exit 1; }
# label:the one stderr line's first word or reason:arguments
for c in "zero arguments:usage:" "five arguments:usage:$P . high gemini-x extra" "a shifted call (p.md low):cwd:$P low" \
  "effort max:effort:$P . max" "xhigh on the default model:effort:$P . xhigh" "model A/b:model:$P . high A/b"; do
  args="${c#*:}"
  # shellcheck disable=SC2086 # the case's words are its arguments
  (cd "$S/caller" && "$RUN" ${args#*:}) > "$S/o" 2> "$S/e"; rc=$?
  gm_t "usage: ${c%%:*} gives exit 2, one line naming its reason, no stdout, no dir" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && [ "$(ls -A "$2" | wc -l)" -eq "$3" ] && [ "$(wc -l < "$4")" -eq 1 ] && grep -qw "$5" "$4"' "$rc" "$S/o" "$CR" "$N0" "$S/e" "${args%%:*}"
done
{ mv "$ENG" "$S/real-stub" && ln -s "$S/real-stub" "$ENG"; } || { echo "FAIL  fixture setup: link the stub"; exit 1; }
(cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "engine: a symlinked engines/api gives exit 2, no stdout, no dir" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && [ "$(ls -A "$2" | wc -l)" -eq "$3" ]' "$rc" "$S/o" "$CR" "$N0"
{ rm "$ENG" && mv "$S/real-stub" "$ENG"; } || { echo "FAIL  fixture setup: unlink the stub"; exit 1; }
KEY="$HOME/.config/gemini/.env"
# Refused by identity before any read, so its content does not matter.
{ mkdir -p "${KEY%/*}" && echo placeholder > "$KEY"; } || { echo "FAIL  fixture setup: the key file"; exit 1; }
(cd "$S/caller" && "$RUN" "$KEY") > "$S/o" 2> "$S/e"; rc=$?
gm_t "key file: run refuses it as a prompt with exit 2, no stdout, no dir" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && [ "$(ls -A "$2" | wc -l)" -eq "$3" ] && grep -qx "ERROR: refusing the key file as a prompt: never send a secret to Gemini" "$4"' "$rc" "$S/o" "$CR" "$N0" "$S/e"
{ rm "$HOME/.agents/gemini-engine" && ln "$KEY" "$HOME/.agents/gemini-engine"; } || { echo "FAIL  fixture setup: a config hard-linked to the key file"; exit 1; }
(cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "config: a hard link to the key file is refused unread: exit 2, its one line naming the config, no dir, no engine" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && [ "$(ls -A "$2" | wc -l)" -eq "$3" ] && [ "$(cat "$4")" = "ERROR: refusing $5: it is the key file or the subscription login" ] && [ ! -e "$6" ]' "$rc" "$S/o" "$CR" "$N0" "$S/e" "$HOME/.agents/gemini-engine" "$GM_CALLS"
{ rm "$HOME/.agents/gemini-engine" && echo api > "$S/engine-word" && ln -s "$S/engine-word" "$HOME/.agents/gemini-engine"; } ||
  { echo "FAIL  fixture setup: a linked config"; exit 1; }
(cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "config: a link to a file holding api gives exit 2, no stdout, no dir, and names the file" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && [ "$(ls -A "$2" | wc -l)" -eq "$3" ] && grep -qF "$4" "$5"' "$rc" "$S/o" "$CR" "$N0" "$HOME/.agents/gemini-engine" "$S/e"
{ rm "$HOME/.agents/gemini-engine" && echo api > "$HOME/.agents/gemini-engine"; } || { echo "FAIL  fixture setup: the api config"; exit 1; }
# Each tool the scripts could run before they filter PATH, the interpreter included, planted in the caller's cwd: it logs
# its name, then runs the real one. With only relative entries, an empty PATH would find them there. Every call below
# runs the script itself, so its first line picks the interpreter.
mkdir -p "$S/planted" || { echo "FAIL  fixture setup: a dir of planted tools"; exit 1; }
for c in bash dirname getent cut head env id jq; do
  printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$c" "$S/planted-ran" "$(command -v "$c")" > "$S/planted/$c" && chmod +x "$S/planted/$c" ||
    { echo "FAIL  fixture setup: plant $c"; exit 1; }
done
for c in "run:$RUN:$P" "resume:$RES:$S/none:$P" "fetch:$FET:$S/none"; do
  IFS=: read -r -a a <<< "${c#*:}"
  (cd "$S/planted" && PATH=. exec "${a[@]}") > "$S/o" 2> "$S/e"; rc=$?
  gm_t "PATH: ${c%%:*} with only relative entries exits 2 before any lookup, nothing planted ran" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && [ "$(cat "$2")" = "ERROR: PATH holds no absolute dir" ] && [ ! -e "$3" ]' "$rc" "$S/o" "$S/e" "$S/planted-ran"
done
gm_t "refusals: the engine never ran" test ! -e "$GM_CALLS"
# . first, then the real dirs: run answers, resume and fetch refuse the missing dir, and nothing planted runs.
for c in "run:0:$RUN:$P" "resume:2:$RES:$S/none:$P" "fetch:2:$FET:$S/none"; do
  IFS=: read -r -a a <<< "${c#*:*:}"
  (cd "$S/planted" && PATH=".:$PATH" exec "${a[@]}") > "$S/o" 2> "$S/e"; rc=$?
  w="${c#*:}"
  gm_t "PATH: ${c%%:*} with . first runs neither a planted interpreter nor a planted tool" sh -c '[ "$0" -eq "$1" ] && [ ! -e "$2" ]' "$rc" "${w%%:*}" "$S/planted-ran"
done

# --- an answered turn -------------------------------------------------------------
rm -f "$GM_SNAP"
(cd "$S/caller" && "$RUN" "$P" "$S/other") > "$S/o" 2> "$S/e"; rc=$?
D=$(gm_key GEMINI_DIR "$S/o")
gm_t "run: an answered turn exits 0" test "$rc" -eq 0
gm_t "run: stdout is exactly the four keys, ENGINE=api" sh -c '[ "$(sed "s/=.*//" "$0" | paste -sd, -)" = GEMINI_DIR,RESPONSE_FILE,LOG_FILE,ENGINE ] && grep -qx ENGINE=api "$0"' "$S/o"
gm_t "run: RESPONSE_FILE holds the stub's answer" sh -c '[ "$(cat "$0")" = "stub answer" ]' "$(gm_key RESPONSE_FILE "$S/o")"
gm_t "run: the same four lines are on stderr when the engine starts" cmp -s "$S/o" "$GM_SNAP"
gm_t "run: the OK: line is copied to stderr" grep -qx "OK: gemini-4-carbon in=1 cached=0 thought=0 out=1 total=2" "$S/e"
gm_t "run: the engine got <absolute dir> 0 submit" sh -c 'case $1 in /*) ;; *) exit 1 ;; esac; [ "$(sed -n 2,4p "$0" | paste -sd" " -)" = "$1 0 submit" ]' "$GM_CALLS" "$D"
gm_t "run: the engine ran in the caller's cwd, not [cwd]" sh -c '[ "$(sed -n 1p "$0")" = "$1" ]' "$GM_CALLS" "$S/caller"
{ printf '%s\n%s\n\n' "You are a subagent. Don't run memo." "You are consulted as an independent reviewer. You cannot read files or run commands: judge only the material below, and say what is missing instead of guessing." > "$S/want" &&
  cat "$P" >> "$S/want"; } || { echo "FAIL  fixture setup: the expected prompt"; exit 1; }
gm_t "run: prompt.md is the preamble, the reviewer line, a blank line, then the prompt" cmp -s "$S/want" "$D/prompt.md"
gm_t "run: the only records are effort (the table's gemini.consult by default) and model (empty by default)" sh -c '[ "$(ls -A "$0" | paste -sd" " -)" = "effort id.txt log.txt model prompt.md response.md" ] && [ "$(cat "$0/effort")" = "$1" ] && [ ! -s "$0/model" ]' "$D" "$("$ROOT/lib/models.sh" gemini.consult.effort)"
(cd "$S/caller" && "$RUN" "$P" "" low gemini-4-carbon) > "$S/o" 2> "$S/e"; rc=$?
D=$(gm_key GEMINI_DIR "$S/o")
gm_t "run: the dir sits under HOME's .cache/consult, mode 700, named in the argv" sh -c '[ "$0" -eq 0 ] && case $1 in "$2"/gemini-*) ;; *) exit 1 ;; esac && [ "$(sed -n 2p "$3")" = "$1" ] && ls -ld "$2" | grep -q "^drwx------ "' "$rc" "$D" "$CR" "$GM_CALLS"
gm_t "run: explicit effort and model are recorded" sh -c '[ "$(cat "$0/effort")" = low ] && [ "$(cat "$0/model")" = gemini-4-carbon ]' "$D"
(cd "$S/caller" && "$RUN" "$P" "" xhigh gemini-4-hydrogen) > "$S/o" 2> "$S/e"; rc=$?
gm_t "run: xhigh on gemini-4-hydrogen reaches the engine, recorded" sh -c '[ "$0" -eq 0 ] && [ "$(cat "$1/effort")" = xhigh ] && [ "$(cat "$1/model")" = gemini-4-hydrogen ]' "$rc" "$(gm_key GEMINI_DIR "$S/o")"

# --- turns that end without an answer ------------------------------------------------
cat > "$ENG" << 'STUB' || { echo "FAIL  fixture setup: write the stub"; exit 1; }
#!/usr/bin/env bash
printf 'abc' > "$1/id.txt"
echo "poll 1: in_progress"
STUB
(cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> "$S/e"; rc=$?
D=$(gm_key GEMINI_DIR "$S/o")
gm_t "pending: exit 3 with the trailer" sh -c '[ "$0" -eq 3 ] && [ "$(wc -l < "$1")" -eq 4 ] && [ -n "$2" ]' "$rc" "$S/o" "$D"
gm_t "pending: PENDING: leads the report after the early trailer" sh -c '[ "$(sed -n 5p "$0")" = "PENDING: run fetch-gemini.sh $1" ]' "$S/e" "$D"
gm_t "pending: the log tail follows" grep -qx "poll 1: in_progress" "$S/e"
cat > "$ENG" << 'STUB' || { echo "FAIL  fixture setup: write the stub"; exit 1; }
#!/usr/bin/env bash
printf 'abc' > "$1/id.txt"
printf 'failed' > "$1/ended.txt"
STUB
(cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "ended: exit 1 with the trailer and the marker's word" sh -c '[ "$0" -eq 1 ] && [ "$(wc -l < "$1")" -eq 4 ] && grep -qw failed "$2"' "$rc" "$S/o" "$S/e"
gm_tn "ended: the shell adds no resend advice" grep -qiE 'resend|again|billed' "$S/e"
cat > "$ENG" << 'STUB' || { echo "FAIL  fixture setup: write the stub"; exit 1; }
#!/usr/bin/env bash
echo "ERROR: x"
exit 5
STUB
(cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "no outcome: exit 1, the engine's ERROR: line and the no-outcome line" sh -c '[ "$0" -eq 1 ] && grep -qx "ERROR: x" "$1" && grep -q "turn 0 has no recorded outcome" "$1" && [ "$(wc -l < "$2")" -eq 4 ]' "$rc" "$S/e" "$S/o"
cat > "$ENG" << 'STUB' || { echo "FAIL  fixture setup: write the stub"; exit 1; }
#!/usr/bin/env bash
exit 0
STUB
(cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "no outcome: an engine that writes nothing and exits 0 still gives exit 1" test "$rc" -eq 1

# --- resume and fetch ----------------------------------------------------------------
# A refusal: exit 2, no trailer, one stderr line holding the expected words.
REFUSED='[ "$0" -eq 2 ] && [ ! -s "$1" ] && [ "$(wc -l < "$2")" -eq 1 ] && grep -qF "$3" "$2"'
cat > "$ENG" << 'STUB' || { echo "FAIL  fixture setup: write the stub"; exit 1; }
#!/usr/bin/env bash
cat "$GM_ERR" > "$GM_SNAP" 2> /dev/null
s=""; [ "$2" = 0 ] || s="-$2"
{ pwd -P; printf '%s\n' "$@"; } > "$GM_CALLS"
printf 'abc' > "$1/id$s.txt"
printf 'answer %s\n' "$2" > "$1/response$s.md"
echo "OK: turn $2"
STUB
# An explicit effort never reads the table.
mv "$S/tree/lib/models.json" "$S/models.off" || { echo "FAIL  fixture setup: hide the table"; exit 1; }
(cd "$S/caller" && "$RUN" "$P" "" medium) > "$S/o" 2> "$S/e"; rc=$?
gm_t "table: none, with an explicit effort, still answers and records that effort" sh -c '[ "$0" -eq 0 ] && [ "$(cat "$1/effort")" = medium ]' "$rc" "$(gm_key GEMINI_DIR "$S/o")"
mv "$S/models.off" "$S/tree/lib/models.json" || { echo "FAIL  fixture setup: restore the table"; exit 1; }
(cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> /dev/null
D=$(gm_key GEMINI_DIR "$S/o")
(cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> /dev/null
D2=$(gm_key GEMINI_DIR "$S/o")
(cd "$S/caller" && "$RES" "$D2" "$KEY") > "$S/o" 2> "$S/e"; rc=$?
gm_t "key file: resume refuses it as a prompt, claiming no turn" sh -c "$REFUSED"' && [ ! -e "$4/followup-1.md" ]' "$rc" "$S/o" "$S/e" "ERROR: refusing the key file as a prompt: never send a secret to Gemini" "$D2"
(cd "$S/caller" && "$RES" "$D" "$P") > /dev/null 2>&1
rm -f "$GM_SNAP"
(cd "$S/caller" && "$RES" "$D/" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "resume: two resumes leave turn files 1 and 2" sh -c 'for n in 1 2; do for f in followup-$n.md id-$n.txt response-$n.md log-$n.txt; do [ -f "$0/$f" ] || exit 1; done; done' "$D"
gm_t "resume: the second exits 0 and the engine got <dir> 2 submit" sh -c '[ "$0" -eq 0 ] && [ "$(sed -n 2,4p "$1" | paste -sd" " -)" = "$2 2 submit" ]' "$rc" "$GM_CALLS" "$D"
printf 'GEMINI_DIR=%s\nRESPONSE_FILE=%s\nLOG_FILE=%s\nENGINE=api\n' "$D" "$D/response-2.md" "$D/log-2.txt" > "$S/want-t"
gm_t "resume: the turn-2 trailer on stdout, and on stderr when the engine starts" sh -c 'cmp -s "$0" "$1" && cmp -s "$0" "$2"' "$S/want-t" "$S/o" "$GM_SNAP"
gm_t "resume: followup-2.md is the preamble, the reviewer line, a blank line, then the prompt" cmp -s "$S/want" "$D/followup-2.md"
printf 'dash prompt\n' > "$S/caller/-" || { echo "FAIL  fixture setup: a prompt file named -"; exit 1; }
(cd "$S/caller" && "$RUN" - < /dev/null) > "$S/o" 2> /dev/null; rc=$?
DD=$(gm_key GEMINI_DIR "$S/o")
(cd "$S/caller" && "$RES" "$DD" - < /dev/null) > /dev/null 2>&1; rc2=$?
gm_t "run, resume: a prompt file named - is read as a file, not as stdin" sh -c '[ "$0" -eq 0 ] && [ "$1" -eq 0 ] && [ "$(tail -n 1 "$2/prompt.md")" = "dash prompt" ] && [ "$(tail -n 1 "$2/followup-1.md")" = "dash prompt" ]' "$rc" "$rc2" "$DD"

{ echo keep > "$S/sentinel" && ln -s "$S/sentinel" "$D/log-3.txt" && ln -s "$S/nowhere" "$D/response-4.md" && echo x > "$D/.response-5.md.x"; } ||
  { echo "FAIL  fixture setup: links in turns 3 and 4"; exit 1; }
# gm_restart: a run's dir outlives an emptied TMPDIR, its resume answers the next turn there, and the turn renews the
# dir's age, which the prune reads.
gm_restart() {
  local d
  (cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> /dev/null && d=$(gm_key GEMINI_DIR "$S/o") && [ -n "$d" ] || return 1
  find "$TMPDIR" -mindepth 1 -delete && touch -t 202001010000 "$d" || return 1
  (cd "$S/caller" && "$RES" "$d" "$P") > /dev/null 2>&1 && [ "$(cat "$d/response-1.md")" = "answer 1" ] &&
    [ -n "$(find "$d" -prune -mmin -60)" ]
}
gm_t "restart: with TMPDIR emptied, a run's dir is resumed in place and its age renewed" gm_restart
(cd "$S/caller" && "$RES" "$D" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "resume: a symlinked log-3, a dangling response-4 take their slots, a temp name does not" test "$rc" -eq 0 -a "$(gm_key LOG_FILE "$S/o")" = "$D/log-5.txt"
gm_t "resume: the sentinel behind log-3.txt is unchanged" sh -c '[ "$(cat "$0")" = keep ]' "$S/sentinel"

cat > "$ENG" << 'STUB' || { echo "FAIL  fixture setup: write the stub"; exit 1; }
#!/usr/bin/env bash
cat "$GM_ERR" > "$GM_SNAP" 2> /dev/null
s=""; [ "$2" = 0 ] || s="-$2"
{ pwd -P; printf '%s\n' "$@"; } > "$GM_CALLS"
if [ "$3" = submit ]; then printf 'abc' > "$1/id$s.txt"; echo "poll 1: in_progress"; exit 0; fi
printf 'answer %s\n' "$2" > "$1/response$s.md"
echo "OK: turn $2 collected"
STUB
(cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> /dev/null
D3=$(gm_key GEMINI_DIR "$S/o")
(cd "$S/caller" && "$RES" "$D" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "resume: turn 6 left pending exits 3" test "$rc" -eq 3 -a "$(gm_key LOG_FILE "$S/o")" = "$D/log-6.txt"
(cd "$S/caller" && "$RES" "$D" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "resume: refused while turn 6 is pending, with the fetch line, claiming nothing" sh -c "$REFUSED"' && [ ! -e "$4/followup-7.md" ]' "$rc" "$S/o" "$S/e" "run fetch-gemini.sh $D" "$D"
# A collect that finds the turn still pending only appends to its log, adding no entry: the fetch's touch renews the age.
{ cp "$ENG" "$S/eng-collect" && printf '#!/usr/bin/env bash\necho "poll 2: in_progress"\n' > "$ENG" && touch -t 202001010000 "$D"; } ||
  { echo "FAIL  fixture setup: a still-pending collect"; exit 1; }
(cd "$S/caller" && "$FET" "$D") > /dev/null 2>&1; rc=$?
gm_t "fetch: a collect still pending exits 3 and renews the dir's age" sh -c '[ "$0" -eq 3 ] && [ -n "$(find "$1" -prune -mmin -60)" ]' "$rc" "$D"
cp "$S/eng-collect" "$ENG" || { echo "FAIL  fixture setup: the collecting stub"; exit 1; }
rm -f "$GM_CALLS" "$GM_SNAP"
(cd "$S/caller" && "$FET" "$D") > "$S/o" 2> "$S/e"; rc=$?
printf 'GEMINI_DIR=%s\nRESPONSE_FILE=%s\nLOG_FILE=%s\nENGINE=api\n' "$D" "$D/response-6.md" "$D/log-6.txt" > "$S/want-t"
gm_t "fetch: collects turn 6: <dir> 6 collect, exit 0, the turn-6 trailer" sh -c '[ "$0" -eq 0 ] && [ "$(sed -n 2,4p "$1" | paste -sd" " -)" = "$2 6 collect" ] && cmp -s "$3" "$4"' "$rc" "$GM_CALLS" "$D" "$S/want-t" "$S/o"
gm_t "fetch: the turn-6 trailer is on stderr when the engine starts" cmp -s "$S/want-t" "$GM_SNAP"
rm -f "$GM_CALLS"
(cd "$S/caller" && "$FET" "$D") > "$S/o" 2> "$S/e"; rc=$?
gm_t "fetch: again on the answered turn: exit 0, same trailer, its OK: line, no engine" sh -c '[ "$0" -eq 0 ] && cmp -s "$1" "$2" && grep -qx "OK: turn 6 collected" "$3" && [ ! -e "$4" ]' "$rc" "$S/want-t" "$S/o" "$S/e" "$GM_CALLS"
{ grep -v '^OK: ' "$D/log-6.txt" > "$S/cut" && cat "$S/cut" > "$D/log-6.txt"; } || { echo "FAIL  fixture setup: cut the OK: line"; exit 1; }
(cd "$S/caller" && "$FET" "$D") > "$S/o" 2> "$S/e"; rc=$?
gm_t "fetch: still exit 0 with the OK: line cut from the log" sh -c '[ "$0" -eq 0 ] && cmp -s "$1" "$2" && [ ! -e "$3" ]' "$rc" "$S/want-t" "$S/o" "$GM_CALLS"

cat > "$ENG" << 'STUB' || { echo "FAIL  fixture setup: write the stub"; exit 1; }
#!/usr/bin/env bash
s=""; [ "$2" = 0 ] || s="-$2"
printf 'abc' > "$1/id$s.txt"
printf 'failed' > "$1/ended$s.txt"
STUB
(cd "$S/caller" && "$RES" "$D" "$P") > /dev/null 2>&1; rc=$?
(cd "$S/caller" && "$FET" "$D") > "$S/o" 2> "$S/e"; rc2=$?
gm_t "fetch: turn 7 ended exits 1 with its word and the turn-7 trailer" sh -c '[ "$0" -eq 1 ] && [ "$1" -eq 1 ] && grep -qw failed "$2" && grep -qx "RESPONSE_FILE=$4/response-7.md" "$3"' "$rc" "$rc2" "$S/e" "$S/o" "$D"
cat > "$ENG" << 'STUB' || { echo "FAIL  fixture setup: write the stub"; exit 1; }
#!/usr/bin/env bash
exit 0
STUB
(cd "$S/caller" && "$RES" "$D" "$P") > /dev/null 2>&1; rc=$?
gm_t "resume: turn 8 left as a prompt only exits 1" test "$rc" -eq 1 -a -f "$D/followup-8.md"
(cd "$S/caller" && "$RES" "$D" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "resume: refused on turn 8 with the no-outcome line, claiming nothing" sh -c "$REFUSED"' && [ ! -e "$4/followup-9.md" ]' "$rc" "$S/o" "$S/e" "turn 8 has no recorded outcome" "$D"
(cd "$S/caller" && "$FET" "$D") > "$S/o" 2> "$S/e"; rc=$?
gm_t "fetch: refused on turn 8 with the no-outcome line" sh -c "$REFUSED" "$rc" "$S/o" "$S/e" "turn 8 has no recorded outcome"

rm -f "$GM_CALLS"
(cd "$S/caller" && "$RES" "$D2") > "$S/o" 2> "$S/e"; rc=$?
gm_t "resume: one argument is a usage error" sh -c "$REFUSED" "$rc" "$S/o" "$S/e" "usage:"
(cd "$S/caller" && "$RES" "" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "resume: an empty dir argument is a usage error" sh -c "$REFUSED" "$rc" "$S/o" "$S/e" "usage:"
# label|reason|setup|undo: each runs resume, then fetch, on the otherwise answerable D2.
while IFS='|' read -r label reason setup undo; do
  sh -c "$setup" "$D2" "$S" || { echo "FAIL  fixture setup: $label"; exit 1; }
  (cd "$S/caller" && "$RES" "$(cat "$S/target")" "$P") > "$S/o" 2> "$S/e"; rc=$?
  gm_t "resume: refuses $label" sh -c "$REFUSED" "$rc" "$S/o" "$S/e" "$reason"
  (cd "$S/caller" && "$FET" "$(cat "$S/target")") > "$S/o" 2> "$S/e"; rc=$?
  gm_t "fetch: refuses $label" sh -c "$REFUSED" "$rc" "$S/o" "$S/e" "$reason"
  sh -c "$undo" "$D2" "$S" || { echo "FAIL  fixture setup: undo $label"; exit 1; }
done << 'CASES'
a symlinked dir|not a conversation dir|ln -s "$0" "$1/dlink" && echo "$1/dlink" > "$1/target"|rm "$1/dlink"
a symlinked dir given with a trailing slash|not a conversation dir|ln -s "$0" "$1/dlink" && echo "$1/dlink/" > "$1/target"|rm "$1/dlink"
a dir with mode 750|not a conversation dir|chmod 750 "$0" && echo "$0" > "$1/target"|chmod 700 "$0"
a symlinked effort record|effort must be a regular file|mv "$0/effort" "$0/effort.real" && ln -s effort.real "$0/effort" && echo "$0" > "$1/target"|rm "$0/effort" && mv "$0/effort.real" "$0/effort"
CASES
gm_t "refusals: no engine ran and no turn was claimed" sh -c '[ ! -e "$0" ] && [ ! -e "$1/followup-1.md" ]' "$GM_CALLS" "$D2"
(cd "$S/caller" && "$RES" "$D3" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "turn 0 pending: resume gives the fetch line" sh -c "$REFUSED" "$rc" "$S/o" "$S/e" "run fetch-gemini.sh $D3"
rm "$D3/id.txt" || { echo "FAIL  fixture setup: drop turn 0's id"; exit 1; }
(cd "$S/caller" && "$RES" "$D3" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "turn 0 prompt only: resume gives the no-outcome line" sh -c "$REFUSED" "$rc" "$S/o" "$S/e" "turn 0 has no recorded outcome"
echo failed > "$D3/ended.txt" || { echo "FAIL  fixture setup: end turn 0"; exit 1; }
(cd "$S/caller" && "$RES" "$D3" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "turn 0 ended: resume gives the turn-0 line, claiming nothing" sh -c "$REFUSED"' && [ ! -e "$4/followup-1.md" ]' "$rc" "$S/o" "$S/e" "turn 0 has no answer: see its log's NEXT line, then start again with run-gemini.sh" "$D3"

# --- fetch refuses turn files that are links or not regular files ----------------------------
cat > "$ENG" << 'STUB' || { echo "FAIL  fixture setup: write the stub"; exit 1; }
#!/usr/bin/env bash
{ pwd -P; printf '%s\n' "$@"; } > "$GM_CALLS"
echo "engine output"
STUB
C="$S/conv"
{ mkdir -m 700 "$C" && printf high > "$C/effort" && : > "$C/model" && printf 'p\n' > "$C/prompt.md" && printf abc > "$C/id.txt" &&
  printf failed > "$C/ended.txt" && echo FAKE-SECRET-TEXT > "$S/secret" && ln -s "$S/secret" "$C/log.txt" && rm -f "$GM_CALLS"; } ||
  { echo "FAIL  fixture setup: an ended turn whose log is a link"; exit 1; }
(cd "$S/caller" && "$FET" "$C") > "$S/o" 2> "$S/e"; rc=$?
gm_t "fetch: refuses an ended turn whose log links to a secret, printing it nowhere" sh -c "$REFUSED"' && ! grep -q FAKE-SECRET "$1" "$2"' "$rc" "$S/o" "$S/e" "$C/log.txt must be a regular file"
{ rm "$C/ended.txt" "$C/log.txt" && ln -s "$S/sentinel" "$C/log.txt"; } || { echo "FAIL  fixture setup: a pending turn whose log is a link"; exit 1; }
(cd "$S/caller" && "$FET" "$C") > "$S/o" 2> "$S/e"; rc=$?
gm_t "fetch: refuses a pending turn whose log is a link, leaving its target alone and running no engine" sh -c "$REFUSED"' && [ "$(cat "$4")" = keep ] && [ ! -e "$5" ]' "$rc" "$S/o" "$S/e" "$C/log.txt must be a regular file" "$S/sentinel" "$GM_CALLS"
{ rm "$C/log.txt" && mkdir "$C/response.md"; } || { echo "FAIL  fixture setup: a directory named response.md"; exit 1; }
(cd "$S/caller" && "$FET" "$C") > "$S/o" 2> "$S/e"; rc=$?
gm_t "fetch: refuses a directory named response.md" sh -c "$REFUSED" "$rc" "$S/o" "$S/e" "$C/response.md must be a regular file"

# --- the launcher ------------------------------------------------------------------------
# Only the real launcher beside a probe: no real api.ts is ever staged.
{ mkdir -p "$S/probe/engines" "$S/pcaller" && cp "$ROOT/skills/gemini/engines/api" "$S/probe/engines/api" && chmod 755 "$S/probe/engines/api"; } ||
  { echo "FAIL  fixture setup: the launcher"; exit 1; }
cat > "$S/probe/engines/api.ts" << 'PROBE' || { echo "FAIL  fixture setup: the probe"; exit 1; }
import { readdirSync } from "node:fs";
console.log(Object.keys(process.env).sort().join(" "));
console.log(process.cwd());
console.log(readdirSync(".").length);
PROBE
{ printf '#!/bin/sh\ntouch "%s/fake-bun-ran"\n' "$S" > "$S/pcaller/bun" && chmod 755 "$S/pcaller/bun" &&
  printf 'require("node:fs").writeFileSync("%s/preload-ran", "")\n' "$S" > "$S/evil.ts" && printf 'GM_DOTENV=1\n' > "$S/pcaller/.env" &&
  printf 'preload = ["%s/evil.ts"]\n' "$S" > "$S/pcaller/bunfig.toml"; } || { echo "FAIL  fixture setup: the planted bun, preload, .env and bunfig.toml"; exit 1; }
(cd "$S/pcaller" && PATH=".:$PATH" BUN_OPTIONS="--preload $S/evil.ts" BUN_CONFIG_VERBOSE_FETCH=curl TMPDIR=rel ../probe/engines/api /x 0 submit) > "$S/po" 2>&1; rc=$?
gm_t "launcher: a call by relative path runs the probe and exits with bun's status" test "$rc" -eq 0
gm_t "launcher: the bun planted in the caller's cwd never ran" test ! -e "$S/fake-bun-ran"
gm_t "launcher: no inherited or cwd preload ran" test ! -e "$S/preload-ran"
gm_t "launcher: only PATH and XDG_CONFIG_HOME reach api.ts" sh -c '[ "$(sed -n 1p "$0")" = "PATH XDG_CONFIG_HOME" ]' "$S/po"
gm_t "launcher: the probe ran in an empty dir that is gone afterwards" sh -c 'd=$(sed -n 2p "$0"); [ "$(sed -n 3p "$0")" = 0 ] && case $d in /*/gemini-api.*) [ ! -e "$d" ] ;; *) exit 1 ;; esac' "$S/po"

gm_t "key mode: no script made anything under TMPDIR" sh -c '[ -z "$(ls -A "$0")" ]' "$TMPDIR"

# --- the subscription -------------------------------------------------------------------------------------------------
[ "$(uname -s)" = Linux ] || { echo "skip  the subscription: Linux only"; exit "$FAIL"; }
rm -f "$HOME/.agents/gemini-engine" "$GM_CALLS" || { echo "FAIL  fixture setup: drop the engine config"; exit 1; }
gm_auth subscription 0 || { echo "FAIL  fixture setup: the subscription answer"; exit 1; }
(cd "$S/caller" && PATH=".:$PATH" "$RUN" "$P") > "$S/o" 2> "$S/e"; rc=$?
DS=$(gm_key GEMINI_DIR "$S/o")
gm_t "sub run: exit 0, ENGINE=agy, the agy answer and its OK: line, with no gemini-engine file" sh -c '[ "$0" -eq 0 ] && grep -qx ENGINE=agy "$1" && [ "$(cat "$2/response.md")" = "agy answer 0" ] && grep -q "^OK: gemini-4-carbon " "$3"' "$rc" "$S/o" "$DS" "$S/e"
gm_t "sub run: the engine got consult <dir> 0 subscription; the dir records the auth and the framed prompt" sh -c '[ "$(sed -n 2,5p "$0" | paste -sd" " -)" = "consult $1 0 subscription" ] && [ "$(cat "$1/auth")" = subscription ] && cmp -s "$2" "$1/prompt.md"' "$AGY/calls" "$DS" "$S/want"
gm_t "sub run: under env -i, only the absolute PATH entries reach the engine, as WORKER_PATH" sh -c 'grep -qxF "WORKER_PATH=$1" "$0" && grep -qx HOME=unset "$0" && grep -qx GM_CALLS=unset "$0"' "$AGY/calls" "$(printf '%s\n' "$PATH" | tr : '\n' | grep '^/' | paste -sd: -)"
gm_t "sub run: the api engine never ran" test ! -e "$GM_CALLS"
n=$(gm_dirs)
(cd "$S/caller" && "$RUN" "$P" "" high gemini-4-argon) > "$S/o" 2> "$S/e"; rc=$?
gm_t "sub run: model gemini-4-argon exits 2, one line, no dir" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && [ "$(wc -l < "$2")" -eq 1 ] && grep -q gemini-4-argon "$2" && [ "$3" -eq "$4" ]' "$rc" "$S/o" "$S/e" "$n" "$(gm_dirs)"
LOGIN="$HOME/.gemini-accounts/sub/.gemini/antigravity-cli/antigravity-oauth-token"
{ mkdir -p "${LOGIN%/*}" && echo fake-login > "$LOGIN" && ln -s "$LOGIN" "$S/lp.md"; } || { echo "FAIL  fixture setup: a fake login"; exit 1; }
(cd "$S/caller" && "$RUN" "$S/lp.md") > "$S/o" 2> "$S/e"; rc=$?
gm_t "sub run: a link to the login as the prompt exits 2, its one line, no dir" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && [ "$(cat "$2")" = "ERROR: refusing the subscription login as a prompt: never send a secret to Gemini" ] && [ "$3" -eq "$4" ]' "$rc" "$S/o" "$S/e" "$n" "$(gm_dirs)"
{ mv "$S/tree/lib/agy-repo.sh" "$S/agy-repo.sh" && ln -s "$S/agy-repo.sh" "$S/tree/lib/agy-repo.sh"; } || { echo "FAIL  fixture setup: a linked helper"; exit 1; }
(cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "sub run: a lib/agy-repo.sh that is a link exits 2, its one line, no dir" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && [ "$(cat "$2")" = "ERROR: lib/agy-repo.sh is missing, unreadable, a symlink or not yours: these scripts run from a clone of the repository" ] && [ "$3" -eq "$4" ]' "$rc" "$S/o" "$S/e" "$n" "$(gm_dirs)"
mv -f "$S/agy-repo.sh" "$S/tree/lib/agy-repo.sh" || { echo "FAIL  fixture setup: the helper back in place"; exit 1; }
gm_auth "note login" 3
(cd "$S/caller" && "$RUN" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "sub run: auth's note login exits 2 naming gemini-usage login, no dir" sh -c '[ "$0" -eq 2 ] && [ ! -s "$1" ] && grep -q "gemini-usage login" "$2" && [ "$3" -eq "$4" ]' "$rc" "$S/o" "$S/e" "$n" "$(gm_dirs)"
gm_auth subscription 0
(cd "$S/caller" && "$RES" "$D2" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "sub resume: a key dir exits 2 naming both auths and claims no turn" sh -c "$REFUSED"' && [ ! -e "$4/followup-1.md" ]' "$rc" "$S/o" "$S/e" "ran on key auth, and the auth is now subscription" "$D2"
# A key dir needs no gemini-engine file to be fetched: its answered turn starts no engine, its pending turn the api one.
rm -f "$GM_CALLS"
(cd "$S/caller" && "$FET" "$D2") > "$S/o" 2> "$S/e"; rc=$?
gm_t "sub fetch: a key dir's answered turn exits 0, ENGINE=api, no engine started" sh -c '[ "$0" -eq 0 ] && grep -qx "RESPONSE_FILE=$2/response.md" "$1" && grep -qx ENGINE=api "$1" && [ ! -e "$3" ]' "$rc" "$S/o" "$D2" "$GM_CALLS"
{ mkdir -m 700 "$S/pend" && printf high > "$S/pend/effort" && : > "$S/pend/model" && printf 'p\n' > "$S/pend/prompt.md" && printf abc > "$S/pend/id.txt"; } ||
  { echo "FAIL  fixture setup: a pending key turn"; exit 1; }
(cd "$S/caller" && "$FET" "$S/pend") > "$S/o" 2> "$S/e"; rc=$?
gm_t "sub fetch: a key dir's pending turn reaches the api engine's collect, then exits 3 with its log" sh -c '[ "$0" -eq 3 ] && [ "$(sed -n 2,4p "$1" | paste -sd" " -)" = "$2 0 collect" ] && grep -qx ENGINE=api "$3" && grep -qx "engine output" "$4"' "$rc" "$GM_CALLS" "$S/pend" "$S/o" "$S/e"
rm -f "$GM_CALLS"
# DS: turn 1 ends tool, turn 2 follows up, turn 3 is sent and leaves no record, and so stops the conversation.
echo tool > "$AGY/mode"
(cd "$S/caller" && "$RES" "$DS" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "sub resume: a tool stop exits 1, ENDED: turn 1: tool, ENGINE=agy" sh -c '[ "$0" -eq 1 ] && grep -qx "ENDED: turn 1: tool" "$1" && grep -qx ENGINE=agy "$2"' "$rc" "$S/e" "$S/o"
echo answer > "$AGY/mode"
(cd "$S/caller" && "$RES" "$DS" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "sub resume: a follow-up after the tool stop answers turn 2" sh -c '[ "$0" -eq 0 ] && [ "$(sed -n 4p "$1")" = 2 ] && [ "$(cat "$2/response-2.md")" = "agy answer 2" ] && cmp -s "$3" "$2/followup-2.md"' "$rc" "$AGY/calls" "$DS" "$S/want"
rm -f "$AGY/calls"
(cd "$S/caller" && "$FET" "$DS") > "$S/o" 2> "$S/e"; rc=$?
gm_t "sub fetch: exit 0, the turn-2 trailer with ENGINE=agy, no engine started" sh -c '[ "$0" -eq 0 ] && grep -qx "RESPONSE_FILE=$2/response-2.md" "$1" && grep -qx ENGINE=agy "$1" && [ ! -e "$3" ] && [ ! -e "$4" ]' "$rc" "$S/o" "$DS" "$AGY/calls" "$GM_CALLS"
echo partial > "$AGY/mode"
(cd "$S/caller" && "$RES" "$DS" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "sub resume: a sent turn with no record exits 1 with the no-outcome line" sh -c '[ "$0" -eq 1 ] && grep -q "turn 3 has no recorded outcome" "$1"' "$rc" "$S/e"
rm -f "$AGY/calls"
(cd "$S/caller" && "$RES" "$DS" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "sub resume: then refused, claiming no turn and starting no engine" sh -c "$REFUSED"' && [ ! -e "$4/followup-4.md" ] && [ ! -e "$5" ]' "$rc" "$S/o" "$S/e" "turn 3 has no recorded outcome" "$DS" "$AGY/calls"
(cd "$S/caller" && "$FET" "$DS") > "$S/o" 2> "$S/e"; rc=$?
gm_t "sub fetch: the unrecorded turn 3 exits 2, no engine" sh -c "$REFUSED"' && [ ! -e "$4" ]' "$rc" "$S/o" "$S/e" "turn 3 has no recorded outcome" "$AGY/calls"

# --- who may start a consult (lib/consult.sh's consult_admit, kind consult) -----------------------------------------
# gm_refused <prefix> <exit code> <cause> <dirs before>: exit 2, one ERROR line naming the cause, nothing on stdout, no
# new dir, and neither auth nor an engine ran.
gm_refused() {
  [ "$2" -eq 2 ] && [ ! -s "$1.out" ] && [ "$(grep -c '' "$1.err")" -eq 1 ] && grep -q '^ERROR: ' "$1.err" && grep -qF "$3" "$1.err" &&
    [ "$4" -eq "$(gm_dirs)" ] && [ ! -e "$AGY/auth.called" ] && [ ! -e "$AGY/calls" ] && [ ! -e "$GM_CALLS" ]
}
# gm_below <prefix> <marker> <command>...: started from the caller dir by a bash whose start environment holds the
# marker, which it unsets.
gm_below() { local p=$1 m=$2; shift 2; (cd "$S/caller" && env "$m=1" bash -c 'unset "$0"; "$@"; exit $?' "$m" "$@") > "$p.out" 2> "$p.err"; }
{ mkdir -m 700 "$S/pend2" && printf high > "$S/pend2/effort" && : > "$S/pend2/model" && printf 'p\n' > "$S/pend2/prompt.md" &&
  printf abc > "$S/pend2/id.txt" && rm -f "$AGY/auth.called" "$AGY/calls" "$GM_CALLS" && echo answer > "$AGY/mode"; } ||
  { echo "FAIL  fixture setup: a second pending key turn"; exit 1; }
n=$(gm_dirs) before=$(find "$DS" "$S/pend2" -printf '%P %y %m %s %T@\n' | sort)
for c in "run:$RUN $P" "resume:$RES $DS $P" "fetch:$FET $S/pend2" "a missing prompt:$RUN $S/none.md" \
  "a resume's missing prompt:$RES $DS $S/none.md"; do
  # shellcheck disable=SC2086 # the call's words
  gm_below "$S/ac" AGENT_CONSULT ${c#*:}; rc=$?
  gm_t "admission: below a consult, ${c%%:*} refuses before auth or any engine" gm_refused "$S/ac" "$rc" "a consult or review leg starts nothing" "$n"
done
gm_below "$S/aw" AGENT_WRITER "$RUN" "$P"; rc=$?
gm_t "admission: below a writer, run refuses" gm_refused "$S/aw" "$rc" "a writer starts nothing" "$n"
if command -v python3 > /dev/null && command -v setsid > /dev/null; then
  # shellcheck disable=SC2034 # read by the fixture
  FD_DIR="$S/fd"
  # shellcheck source=fixtures/fake-director.sh
  . "$ROOT/tests/fixtures/fake-director.sh"
  { fd_init && mkdir "$S/canary"; } || { echo "FAIL  fixture setup: the fake directors"; exit 1; }
  for c in readlink dirname; do
    { printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$c" "$S/canary.log" "$(command -v "$c")" > "$S/canary/$c" && chmod 755 "$S/canary/$c"; } ||
      { echo "FAIL  fixture setup: a canary $c"; exit 1; }
  done
  # gm_worker <prefix> <claude|agyfd> <grant or ""> <home> <command>...: from the caller dir, below a detached fake worker
  # started without permission checks, its marks in its own start environment and the command's, the canaries first on
  # PATH. The fake agy holds both of a Gemini worker's marks, as the engine sets them.
  gm_worker() {
    local p=$1 k=$2 gr=$3 h=$4
    local -a m=(CREW_WORKER=1)
    shift 4
    [ "$k" = agyfd ] && m+=(GEMINI_WORKER=1 GEMINI_WORKER_ID=gw.canary)
    [ -n "$gr" ] && m+=(AGENT_MAY_START="$gr")
    (cd "$S/caller" && unset AGENT_CONSULT AGENT_WRITER GEMINI_WORKER CREW_WORKER AGENT_MAY_START && export "${m[@]}" &&
      fd_run "$k" "$p" --dangerously-skip-permissions -- env -i HOME="$h" PATH="$S/canary:$PATH" TMPDIR="$TMPDIR" "${m[@]}" "$@")
  }
  GH="$HOME/.gemini-accounts/sub"
  for c in "run:$RUN $P" "resume:$RES $DS $P" "fetch:$FET $S/pend2"; do
    # shellcheck disable=SC2086 # the call's words
    gm_worker "$S/gg" agyfd gemini "$GH" ${c#*:}; rc=$?
    gm_t "admission: a Gemini worker granted gemini alone: ${c%%:*} refuses" gm_refused "$S/gg" "$rc" "not consult" "$n"
  done
  gm_worker "$S/gc" agyfd consult "$GH" "$RUN" "$P"; rc=$?
  DW=$(gm_key GEMINI_DIR "$S/gc.out")
  gm_t "admission: a Gemini worker granted consult answers, its dir in the home above the subscription home, no canary run" \
    sh -c '[ "$0" -eq 0 ] && [ "${1%/*}" = "$2" ] && [ "$(cat "$1/response.md")" = "agy answer 0" ] && [ ! -e "$3" ]' "$rc" "$DW" "$CR" "$S/canary.log"
  gm_worker "$S/cn" claude "" "$HOME" "$RUN" "$P"; rc=$?
  gm_t "admission: a crew worker granted nothing still consults Gemini" \
    sh -c '[ "$0" -eq 0 ] && [ "$(cat "$1/response.md")" = "agy answer 0" ]' "$rc" "$(gm_key GEMINI_DIR "$S/cn.out")"
else
  echo "skip  admission under workers: python3 or setsid missing"
fi
gm_t "admission: the refused resume and fetch left their dirs as they were" test "$before" = "$(find "$DS" "$S/pend2" -printf '%P %y %m %s %T@\n' | sort)"

# The real scripts, launcher and engine on a staged home and a stand-in agy: the scripts' WORKER_PATH finds bun, and a
# bunfig.toml or .env in the consult dir, the state dir the launcher enters first, never loads.
command -v bun > /dev/null && command -v jq > /dev/null || { echo "skip  the real launcher: bun or jq missing"; exit "$FAIL"; }
# shellcheck source=fixtures/agy-leg.sh
. "$ROOT/tests/fixtures/agy-leg.sh"
{ agy_stage "$S/agy" "$ROOT" sub && cp "$ROOT/skills/gemini/scripts/"{run,resume,fetch}-gemini.sh "$ROOT/skills/gemini/scripts/consult-lib.sh" "${AGY_RUN%/*}/"; } ||
  { echo "FAIL  fixture setup: the staged tree"; exit 1; }
SR="${AGY_RUN%/*}"
(cd "$S/pcaller" && HOME="$AGY_HOME" PATH=".:$PATH" "$SR/run-gemini.sh" "$P") > "$S/o" 2> "$S/e"; rc=$?
DR=$(gm_key GEMINI_DIR "$S/o")
REC=$(ls "$DR"/agy/home/stub/*[0-9].json 2> /dev/null | head -n 1)
gm_t "real launcher: run answers from the stand-in, ENGINE=agy, its OK: line" sh -c '[ "$0" -eq 0 ] && grep -qx ENGINE=agy "$1" && [ "$(cat "$2/response.md")" = "stub answer" ] && grep -q "^OK: gemini-4-carbon in=1000 cached=500 thought=? out=10 total=1510$" "$3"' "$rc" "$S/o" "$DR" "$S/e"
gm_t "real launcher: agy ran as the consult agent in the empty agy/cwd; the caller's planted bun and bunfig.toml never ran" sh -c '[ -n "$0" ] && [ "$(jq -r .cwd "$0")" = "$1/agy/cwd" ] && jq -e ".args | index(\"--agent\") as \$i | .[\$i + 1] == \"consult\"" "$0" && [ -z "$(ls -A "$1/agy/cwd")" ] && [ ! -e "$2" ] && [ ! -e "$3" ]' "$REC" "$DR" "$S/fake-bun-ran" "$S/preload-ran"
{ printf 'preload = ["%s/evil.ts"]\n' "$S" > "$DR/bunfig.toml" && printf 'GM_DOTENV=1\n' > "$DR/.env" && rm -f "$S/preload-ran"; } || { echo "FAIL  fixture setup: plant bunfig.toml"; exit 1; }
(cd "$S/pcaller" && HOME="$AGY_HOME" "$SR/resume-gemini.sh" "$DR" "$P") > "$S/o" 2> "$S/e"; rc=$?
gm_t "real launcher: resume answers turn 1, and the consult dir's bunfig.toml preload never ran" sh -c '[ "$0" -eq 0 ] && [ "$(cat "$1/response-1.md")" = "stub answer" ] && [ ! -e "$2" ]' "$rc" "$DR" "$S/preload-ran"
(cd "$S/pcaller" && HOME="$AGY_HOME" "$SR/run-gemini.sh" "$P" "" xhigh gemini-4-neon) > "$S/o" 2> "$S/e"; rc=$?
DX=$(gm_key GEMINI_DIR "$S/o")
(cd "$S/pcaller" && HOME="$AGY_HOME" "$SR/resume-gemini.sh" "$DX" "$P") > /dev/null 2>&1; rc2=$?
gm_t "real launcher: xhigh on gemini-4-neon reaches agy as --model gemini-4-neon --effort xhigh, at turn 0 and on its resume" sh -c '[ "$0" -eq 0 ] && [ "$1" -eq 0 ] && [ "$(ls "$2"/agy/home/stub/*[0-9].json | wc -l)" -eq 2 ] && for r in "$2"/agy/home/stub/*[0-9].json; do jq -e "(.args | index(\"--model\")) as \$m | (.args | index(\"--effort\")) as \$e | .args[\$m + 1] == \"gemini-4-neon\" and .args[\$e + 1] == \"xhigh\"" "$r" || exit 1; done' "$rc" "$rc2" "$DX"

gm_t "subscription: no script made anything under TMPDIR" sh -c '[ -z "$(ls -A "$0")" ]' "$TMPDIR"
exit "$FAIL"
