#!/bin/bash
# Start a Gemini consult. In key mode the api engine runs it and Google keeps the conversation for resume-gemini.sh; on
# the subscription engines/agy runs it, offering no file, command, web or MCP tool, and keeps the conversation in the
# dir's agy/.
# Usage: run-gemini.sh <prompt-file> [cwd] [effort] [model]   (an empty argument takes its default)
# Stdout is only the trailer (GEMINI_DIR, RESPONSE_FILE, LOG_FILE, ENGINE), also printed on stderr before the engine starts.
# Exit: 0 answered; 1 ended, or no recorded outcome; 2 usage or configuration, no trailer; 3 pending: run fetch-gemini.sh
# (key mode only).
set -euo pipefail
unset CDPATH

[[ $# -ge 1 && $# -le 4 && -n "$1" ]] || { echo "usage: run-gemini.sh <prompt-file> [cwd] [effort] [model]" >&2; exit 2; }
PROMPT_FILE="$1"
CWD="${2:-$PWD}"
# Empty means gemini.consult.effort in lib/models.json, read once the PATH is filtered.
EFFORT="${3:-}"
# Empty means the engine's default model.
MODEL="${4:-}"

[[ -f "$PROMPT_FILE" && -r "$PROMPT_FILE" ]] || { echo "ERROR: prompt file not found: $PROMPT_FILE" >&2; exit 2; }
case "${BASH_SOURCE[0]}" in */*) GC_SKILL="${BASH_SOURCE[0]%/*}/.." ;; *) GC_SKILL=.. ;; esac
GC_SKILL="$(cd "$GC_SKILL" && pwd -P)"
# shellcheck source=SCRIPTDIR/consult-lib.sh
. "$GC_SKILL/scripts/consult-lib.sh"
gc_path
[[ -n "$EFFORT" ]] || EFFORT=$(gc_default gemini.consult.effort) || exit 2
# The skill dir is a link into the clone, so lib/ is reached through GC_SKILL's physical path. A skill dir copied out of
# the clone would reach whatever sits two levels up, so only a regular file of this user's is sourced.
CONSULT_LIB="$(cd -P -- "$GC_SKILL/../../lib" 2> /dev/null && pwd -P)" || CONSULT_LIB=""
if [[ ! -O "$CONSULT_LIB" || ! -f "$CONSULT_LIB/consult.sh" || -L "$CONSULT_LIB/consult.sh" || ! -r "$CONSULT_LIB/consult.sh" ||
  ! -O "$CONSULT_LIB/consult.sh" ]]; then
  echo "ERROR: lib/consult.sh is missing, unreadable, a symlink or not yours: these scripts run from a clone of the repository" >&2
  exit 2
fi
# shellcheck source=SCRIPTDIR/../../../lib/consult.sh
. "$CONSULT_LIB/consult.sh"
# Before any turn file exists: the engine would refuse to send a secret, but the copy would stay behind.
gc_open "$PROMPT_FILE"
# Checked, never entered or recorded: it catches a shifted call such as `run-gemini.sh p.md low`.
[[ -d "$CWD" ]] || { echo "ERROR: cwd is not a directory: $CWD" >&2; exit 2; }
[[ -z "$MODEL" || "$MODEL" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || { echo "ERROR: model must match ^[a-z0-9][a-z0-9.-]*\$, got: $MODEL" >&2; exit 2; }
gc_effort "$MODEL" "$EFFORT"

gc_env
gc_auth
gc_engine
if [[ $GC_AUTH == subscription ]]; then
  case "$MODEL" in
    "" | gemini-4-carbon | gemini-4-neon) ;;
    *) echo "ERROR: on the subscription the model must be empty, gemini-4-carbon or gemini-4-neon, got: $MODEL" >&2; exit 2 ;;
  esac
fi

GEMINI_DIR="$(consult_dir gemini)"
RESPONSE_FILE="$GEMINI_DIR/response.md"
LOG_FILE="$GEMINI_DIR/log.txt"
# Reviewers never touch the shared memory; the owner's AGENTS.md tells sessions to.
MEMO_PREAMBLE="You are a subagent. Don't run memo."
REVIEWER="You are consulted as an independent reviewer. You cannot read files or run commands: judge only the material below, and say what is missing instead of guessing."

set -C
# The engine re-reads both on every turn: chaining at Google does not carry generation_config. A dir that records no
# auth ran on the key.
if ! { printf '%s' "$EFFORT" > "$GEMINI_DIR/effort" && printf '%s' "$MODEL" > "$GEMINI_DIR/model" &&
  { [[ $GC_AUTH == key ]] || printf subscription > "$GEMINI_DIR/auth"; } &&
  { echo "$MEMO_PREAMBLE"; echo "$REVIEWER"; echo; cat <&3; } > "$GEMINI_DIR/prompt.md"; }; then
  echo "ERROR: cannot write the turn's files in $GEMINI_DIR" >&2
  exit 2
fi
exec 3<&-

TRAILER="GEMINI_DIR=$GEMINI_DIR
RESPONSE_FILE=$RESPONSE_FILE
LOG_FILE=$LOG_FILE
ENGINE=$GC_NAME"
echo "$TRAILER" >&2

# The outcome is read from the turn's files, never from the engine's status.
gc_turn "$GEMINI_DIR" 0 >> "$LOG_FILE" 2>&1 || true

gc_outcome "$GEMINI_DIR" 0 "$RESPONSE_FILE" "$GEMINI_DIR/ended.txt" "$GEMINI_DIR/id.txt" "$LOG_FILE" \
  "ERROR: turn 0 has no recorded outcome: another call may still be submitting it, or it was cut and may have been billed with no id to collect. Wait for that call, or start a new conversation with run-gemini.sh"
echo "$TRAILER"
exit "$GC_RC"
