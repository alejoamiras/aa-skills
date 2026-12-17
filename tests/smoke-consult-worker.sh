#!/usr/bin/env bash
# Smoke test for the consult scripts under a Gemini worker, a consult and a writer, on the fixture in
# tests/fixtures/consult.sh. Each script under a Gemini worker runs as a command of a fake agy started the way the
# Gemini engine starts it (tests/fixtures/fake-director.sh), in a worker's environment: its shims first on PATH, the
# subscription home as HOME, its markers and a canary API key.
# shellcheck disable=SC2016 # literal $… in sh -c bodies
# shellcheck source=fixtures/consult.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures/consult.sh"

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
  # CS_CLEAR set, the script's own environment lacks GEMINI_WORKER, which agy's still holds; CS_PRE leads PATH after the
  # shims.
  cs_gw() {
    local p=$1 g=$2 f=$3
    shift 3
    rm -f "$S/calls/"*
    GEMINI_WORKER=1 CREW_WORKER=1 GEMINI_WORKER_ID=gw.canary AGENT_MAY_START=$g fd_run agyfd "$p" ${f:+"$f"} -- \
      "$ENV_BIN" -i HOME="$GH" PATH="$ROOT/skills/gemini/shims:${CS_PRE:+$CS_PRE:}$S/bin" TMPDIR="$S/tmp" XDG_STATE_HOME="$S/state" \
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
    [ "$2" = 2 ] && [ ! -s "$1.out" ] && [ "$(wc -l < "$1.err")" = 1 ] && grep -q "^ERROR: .*$3" "$1.err" && [ -z "$(ls "$S/calls")" ]
  }
  cs_gw "$S/gw1" gemini,consult --dangerously-skip-permissions "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain"; RC=$?
  D=$(cs_key CODEX_DIR "$S/gw1.out")
  cs_t "gemini worker: granted consult, a review runs Codex in the home above the subscription home, past the shims and without the key" \
    sh -c '[ "$0" = 0 ] && [ "${1%/*}" = "$2" ] && [ -d "$1" ] && grep -qx "codex answer" "$1/response.md"' "$RC" "$D" "$CR"
  cs_t "gemini worker: that Codex run is marked a consult and still the worker's" cs_gw_env codex
  cs_gw "$S/gwp" consult --dangerously-skip-permissions "$S/bin/bash" -c 'set -u; unset PATH; . "$0"; consult_admit
    r=$?; [ -z "${PATH+x}" ] || echo "ERROR: PATH came back set" >&2; exit "$r"' "$ROOT/lib/consult.sh"; RC=$?
  cs_t "gemini worker: granted consult, a caller whose shell unset PATH is refused for it, not stopped by set -u" \
    cs_gw_refused "$S/gwp" "$RC" "PATH holds no absolute dir"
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
  cs_gw "$S/gw9" consult --dangerously-skip-permissions "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain" "" workspace-write; RC=$?
  cs_t "gemini worker: granted consult, a Codex run that asks for workspace-write is refused" \
    cs_gw_refused "$S/gw9" "$RC" "a consult runs read-only, not workspace-write"
  # Each made dir also records a home and a cwd, so only the sandbox record or the id stands between it and the CLI.
  W="$CR/codex-wsw00000" && for d in wsw00000 norec000 noid0000 hexid000 img-norec000; do
    mkdir -m 700 "$CR/codex-$d" && : > "$CR/codex-$d/codex_home" && printf '%s' "$S/plain" > "$CR/codex-$d/cwd" || exit 1
  done && printf '%s' "$U" > "$W/session_id" && printf workspace-write > "$W/sandbox" &&
    printf '%s' "$U" > "$CR/codex-norec000/session_id" && printf '%s' "$U" > "$CR/codex-img-norec000/session_id" && printf read-only > "$CR/codex-noid0000/sandbox" &&
    echo > "$CR/codex-noid0000/session_id" && printf read-only > "$CR/codex-hexid000/sandbox" &&
    printf '%s' "${U//-/}abcd" > "$CR/codex-hexid000/session_id" ||
    { echo "FAIL  fixture setup: a writing run's dir, one with no record, one with no id and one with an id not a UUID"; exit 1; }
  # cs_gw_resumes <id> <dir> <label>: a granted worker's Codex resume of <dir> (none: "") is refused.
  cs_gw_resumes() {
    local rc
    cs_gw "$S/gw10" consult --dangerously-skip-permissions "$SK/codex/scripts/resume-codex.sh" "$1" "$P" ${2:+"$2"}; rc=$?
    cs_t "gemini worker: granted consult, a Codex resume of $3 is refused" cs_gw_refused "$S/gw10" "$rc" "needs the CODEX_DIR of a read-only run"
  }
  cs_gw_resumes "$U" "" "a UUID alone"
  cs_gw_resumes "" "$W" "a workspace-write run's dir"
  cs_gw_resumes "$U" "$CR/codex-norec000" "a dir with no sandbox record"
  cs_gw "$S/gw10" consult --dangerously-skip-permissions "$SK/codex/scripts/resume-codex.sh" "$U" "$P" "$CR/codex-img-norec000"; RC=$?
  cs_t "gemini worker: granted consult, a Codex resume of an image run's dir is refused" cs_gw_refused "$S/gw10" "$RC" "not a codex consult dir"
  cs_gw_resumes "$U" "$CR/codex-noid0000" "a read-only dir that records no session id, by another id"
  cs_gw_resumes "" "$CR/codex-hexid000" "a read-only dir whose recorded id is not a UUID"
  cs_gw_resumes "$U" "$D" "a read-only run's dir by another id"
  # A record that changes after the check: a cat that, once it has read the dir's session_id, writes another id there.
  U2=0c0dec00-0000-4000-8000-0000000000aa
  { mkdir -m 700 "$S/catbin" "$CR/codex-swap0000" && printf read-only > "$CR/codex-swap0000/sandbox" &&
    printf '%s' "$U" > "$CR/codex-swap0000/session_id" && : > "$CR/codex-swap0000/codex_home" && printf '%s' "$S/plain" > "$CR/codex-swap0000/cwd" &&
    printf '#!%s\n%s "$@"; r=$?\n[ "$1" = %s ] && [ ! -e %s ] && : > %s && printf %%s %s > "$1"\nexit $r\n' "$S/bin/bash" "$S/bin/cat" \
      "$CR/codex-swap0000/session_id" "$S/swapped" "$S/swapped" "$U2" > "$S/catbin/cat" && chmod 755 "$S/catbin/cat"; } ||
    { echo "FAIL  fixture setup: a dir whose record changes after its first read"; exit 1; }
  CS_PRE="$S/catbin" cs_gw "$S/gw16" consult --dangerously-skip-permissions "$SK/codex/scripts/resume-codex.sh" "" "$P" "$CR/codex-swap0000"
  cs_t "gemini worker: a Codex resume whose record changes after its check never resumes the new id" sh -c '[ -e "$0" ] &&
    ! grep -qxF "$1" "$2" 2> /dev/null' "$S/swapped" "$U2" "$S/calls/codex.argv"
  echo approve-for-me > "$S/home/.agents/codex-sandbox" || { echo "FAIL  fixture setup: the host opt-in"; exit 1; }
  cs_gw "$S/gw11" consult --dangerously-skip-permissions "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain"; RC=$?
  A=$(cs_key CODEX_DIR "$S/gw11.out")
  cs_gw "$S/gw12" consult --dangerously-skip-permissions "$SK/codex/scripts/resume-codex.sh" "" "$P" "$A"; RC2=$?
  cs_t "gemini worker: on an opted-in host, a read-only run becomes approve-for-me and resumes with its reviewer" \
    sh -c '[ "$0" = 0 ] && [ "$(cat "$1/sandbox")" = approve-for-me ] && [ "$2" = 0 ] && [ -f "$1/response-1.md" ] &&
      grep -qxF approvals_reviewer=\"auto_review\" "$3"' "$RC" "$A" "$RC2" "$S/calls/codex.argv"
  cs_gw "$S/gw13" consult --dangerously-skip-permissions "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain" "" approve-for-me; RC=$?
  cs_t "gemini worker: on that host, a Codex run that asks for approve-for-me itself is refused" \
    cs_gw_refused "$S/gw13" "$RC" "a consult runs read-only, not approve-for-me"
  rm -f "$S/home/.agents/codex-sandbox"
  cs_gw "$S/gw19" consult --dangerously-skip-permissions "$SK/codex/scripts/image-codex.sh" "$P" "$S/plain"; RC=$?
  cs_t "gemini worker: even granted consult, an image run is refused: it writes files" \
    cs_gw_refused "$S/gw19" "$RC" "under a Gemini worker no image run starts"
  cs_gw "$S/gw14" gemini --dangerously-skip-permissions "$SK/kimi/scripts/run-kimi.sh" "$P" "$S/repo"; RC=$?
  cs_t "gemini worker: a grant without consult refuses a Kimi run" cs_gw_refused "$S/gw14" "$RC" "not consult"
  cs_gw "$S/gw15" gemini --dangerously-skip-permissions "$SK/kimi/scripts/resume-kimi.sh" session_fresh "$P"; RC=$?
  cs_t "gemini worker: a grant without consult refuses a Kimi resume" cs_gw_refused "$S/gw15" "$RC" "not consult"
  cs_gw "$S/gw17" consult --dangerously-skip-permissions "$SK/kimi/scripts/run-kimi.sh" "$P" "$S/repo"; RC=$?
  cs_t "gemini worker: even granted consult, a Kimi run is refused: Kimi has no read-only sandbox" \
    cs_gw_refused "$S/gw17" "$RC" "no Kimi consult runs: Kimi has no read-only sandbox"
  cs_gw "$S/gw18" consult --dangerously-skip-permissions "$SK/kimi/scripts/resume-kimi.sh" session_fresh "$P"; RC=$?
  cs_t "gemini worker: even granted consult, a Kimi resume is refused the same way" \
    cs_gw_refused "$S/gw18" "$RC" "no Kimi consult runs: Kimi has no read-only sandbox"
fi

# --- below a consult or a writer -----------------------------------------------------
# cs_below <marker> <message>: each consult script, started by a bash whose starting environment holds the marker but
# which unset it, refuses before any CLI runs.
cs_below() {
  local f rc
  for f in codex/scripts/run-codex.sh codex/scripts/resume-codex.sh codex/scripts/image-codex.sh claude/scripts/run-claude.sh \
    claude/scripts/resume-claude.sh kimi/scripts/run-kimi.sh kimi/scripts/resume-kimi.sh; do
    rm -f "$S/calls/"*
    cs_call "$1=1" "$S/bin/bash" -c 'unset "$0"; "$@"; exit $?' "$1" "$SK/$f" "$P" "$S/plain" > "$S/o" 2> "$S/e"; rc=$?
    [ "$rc" = 2 ] && [ ! -s "$S/o" ] && [ "$(wc -l < "$S/e")" = 1 ] && grep -qxF "ERROR: $2" "$S/e" && [ -z "$(ls "$S/calls")" ] || return 1
  done
}
if [[ -r /proc/$$/stat ]]; then
  cs_t "below a writer: each review, research and image script refuses, the marker read from an ancestor" cs_below AGENT_WRITER "a writer starts nothing (AGENT_WRITER)"
  cs_t "below a consult: each review, research and image script refuses the same way" cs_below AGENT_CONSULT \
    "a consult or review leg starts nothing (AGENT_CONSULT)"
  # A parent that made itself non-dumpable (sshd's per-user process) hides its environment; that alone refuses nothing.
  if [ "$(id -u)" -eq 0 ] || ! command -v python3 > /dev/null; then
    echo "skip  an unreadable ancestry: uid 0 reads every environment, or no python3"
  else
    rm -f "$S/calls/"*
    cs_call "$(command -v python3)" -c 'import ctypes, subprocess, sys; ctypes.CDLL(None).prctl(4, 0, 0, 0, 0); sys.exit(subprocess.call(sys.argv[1:]))' \
      "$SK/codex/scripts/run-codex.sh" "$P" "$S/plain" > "$S/o" 2> "$S/e"; RC=$?
    cs_t "an ancestor whose environment cannot be read refuses nothing: the review runs" sh -c '[ "$0" = 0 ] && grep -qx "codex answer" "$1"' \
      "$RC" "$(cs_key RESPONSE_FILE "$S/o")"
  fi
else
  echo "skip  below a consult or a writer: ancestors are read from /proc, on Linux only"
fi
# Detached where fd_run exists, and without the markers, so no session running this smoke lends the call one.
if declare -F fd_run > /dev/null; then
  (unset AGENT_CONSULT AGENT_WRITER GEMINI_WORKER && fd_run plain "$S/sete" -- "$ENV_BIN" -i HOME="$S/home" PATH="$S/bin" LC_ALL=C \
    "$S/bin/bash" -c 'set -e; . "$0"; consult_admit; echo admitted' "$ROOT/lib/consult.sh")
else
  cs_call "$S/bin/bash" -c 'set -e; . "$0"; consult_admit; echo admitted' "$ROOT/lib/consult.sh" > "$S/sete.out" 2> "$S/sete.err"
fi
cs_t "admission: called bare under set -e with no marker anywhere, consult_admit lets its caller go on" grep -qx admitted "$S/sete.out"

exit "$FAIL"
