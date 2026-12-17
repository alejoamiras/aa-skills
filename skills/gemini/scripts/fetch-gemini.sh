#!/bin/bash
# Report the newest turn of a conversation in any state, collecting it if pending; submits nothing, so it never bills.
# The dir's recorded auth names its engine, never ~/.agents/gemini-engine. Only a pending key-mode turn starts one: a
# subscription turn is never pending.
# Usage: fetch-gemini.sh <gemini-dir>
# Stdout is only the trailer (GEMINI_DIR, RESPONSE_FILE, LOG_FILE, ENGINE), also printed on stderr before the engine starts.
# Exit: 0 answered; 1 ended; 2 usage, configuration, no recorded outcome or a refused caller (lib/consult.sh's
# consult_admit), no trailer; 3 still pending: run it again later.
set -euo pipefail
unset CDPATH
case "${BASH_SOURCE[0]}" in */*) GC_SKILL="${BASH_SOURCE[0]%/*}/.." ;; *) GC_SKILL=.. ;; esac
GC_SKILL="$(cd "$GC_SKILL" && pwd -P)"
# shellcheck source=SCRIPTDIR/consult-lib.sh
. "$GC_SKILL/scripts/consult-lib.sh"
gc_path
# A pending key-mode turn starts the api engine to collect it, so the caller is admitted as for a submission.
gc_admit consult

[[ $# -eq 1 && -n "$1" ]] || { echo "usage: fetch-gemini.sh <gemini-dir>" >&2; exit 2; }
GEMINI_DIR="$1"

while [[ "$GEMINI_DIR" == */ && "$GEMINI_DIR" != / ]]; do GEMINI_DIR="${GEMINI_DIR%/}"; done
PRIVATE=""
if [[ ! -L "$GEMINI_DIR" && -d "$GEMINI_DIR" ]]; then
  GEMINI_DIR="$(cd "$GEMINI_DIR" && pwd -P)"
  # Columns 5-10 of ls -ld are the group and other bits.
  [[ -O "$GEMINI_DIR" && "$(ls -ld "$GEMINI_DIR" | cut -c5-10)" == ------ ]] && PRIVATE=1
fi
[[ -n "$PRIVATE" ]] || { echo "ERROR: not a conversation dir (a real directory you own, with no group or other access): $1" >&2; exit 2; }
for r in effort model; do
  [[ -f "$GEMINI_DIR/$r" && ! -L "$GEMINI_DIR/$r" ]] || { echo "ERROR: $GEMINI_DIR/$r must be a regular file, not a symlink" >&2; exit 2; }
done

gc_recorded "$GEMINI_DIR"
if [[ $GC_RECORDED == key ]]; then GC_NAME=api; else GC_NAME=agy; fi

N=0
for f in "$GEMINI_DIR"/followup-*.md; do
  k="${f##*/followup-}"
  k="${k%.md}"
  if [[ "$k" =~ ^[1-9][0-9]{0,8}$ ]] && ((k > N)); then N=$k; fi
done
NS=""
[[ $N -eq 0 ]] || NS="-$N"
RESPONSE_FILE="$GEMINI_DIR/response$NS.md"
LOG_FILE="$GEMINI_DIR/log$NS.txt"
ENDED="$GEMINI_DIR/ended$NS.txt"
NO_OUTCOME="ERROR: turn $N has no recorded outcome: another call may still be submitting it, or it was cut and may have been billed with no id to collect. Wait for that call, or start a new conversation with run-gemini.sh"
TRAILER="GEMINI_DIR=$GEMINI_DIR
RESPONSE_FILE=$RESPONSE_FILE
LOG_FILE=$LOG_FILE
ENGINE=$GC_NAME"
# A copied or unpacked dir can plant links here: tail would print their target, and the engine's output append to it.
for f in "$RESPONSE_FILE" "$ENDED" "$GEMINI_DIR/id$NS.txt" "$LOG_FILE"; do
  if [[ -L "$f" || (-e "$f" && ! -f "$f") ]]; then echo "ERROR: $f must be a regular file, not a symlink" >&2; exit 2; fi
done

if [[ ! -e "$RESPONSE_FILE" && ! -e "$ENDED" ]]; then
  [[ $GC_NAME == api && -e "$GEMINI_DIR/id$NS.txt" ]] || { echo "$NO_OUTCOME" >&2; exit 2; }
  gc_api
  # A collect appends to the turn's log until the answer lands: the touch keeps the dir's age its last turn.
  touch -c -- "$GEMINI_DIR"
  echo "$TRAILER" >&2
  "$GC_ENGINE" "$GEMINI_DIR" "$N" collect < /dev/null >> "$LOG_FILE" 2>&1 || true
fi

gc_outcome "$GEMINI_DIR" "$N" "$RESPONSE_FILE" "$ENDED" "$GEMINI_DIR/id$NS.txt" "$LOG_FILE" "$NO_OUTCOME"
echo "$TRAILER"
exit "$GC_RC"
