#!/usr/bin/env bash
# Resume an existing Kimi Code session by id and print a structured trailer.
#
# Usage: resume-kimi.sh <session-id-or-empty> <prompt-file> [kimi-dir] [effort] [model]
#   session-id   The id returned by run-kimi.sh as SESSION_ID=...
#                Pass the empty string ("") to infer it from <kimi-dir>/session_id.
#   prompt-file  Required. Path to a file containing the follow-up prompt.
#   kimi-dir     Optional. The KIMI_DIR returned by run-kimi.sh. If supplied,
#                response/log files are written under it with numbered suffixes
#                so prior turns are preserved, and the run reuses the original
#                cwd stored at <kimi-dir>/cwd. If both session-id and kimi-dir
#                are supplied, the script verifies they match when the dir
#                records an id, and refuses to run if they do not. If kimi-dir is omitted, a fresh dir is created
#                and the current directory, resolved past links, is used as cwd;
#                both the id and that cwd are recorded there, so it can be
#                resumed later with "". A supplied dir is never given either.
#   effort       Optional. Defaults to kimi.consult.effort in lib/models.json (the
#                KIMI_MODEL_THINKING_EFFORT override).
#   model        Optional. Defaults to $KIMI_MODEL, else the config default_model.
#
# Output: same structured trailer as run-kimi.sh (last 5 lines of stdout):
#   KIMI_DIR= / SESSION_ID= / RESPONSE_FILE= / LOG_FILE= / FILES_CHANGED=
# Exit codes are kimi's own, each with the trailer once kimi has run. The
# script's own checks refuse with exit 2 and no trailer, and a failure before
# kimi runs prints none either.
#
# WARNING: Do not run resume-kimi.sh in parallel against the same KIMI_DIR.
# The numbered-suffix selection is not atomic. Sequential resumes are safe.

set -euo pipefail
unset CDPATH   # `cd x && pwd -P` must print one path
# install.sh links the skill dir, so the repository's lib/ is reached through this file's physical dir. A skill dir
# copied out of the clone would reach whatever sits three levels up, so only a regular file of this user's is sourced.
CONSULT_LIB="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/../../../lib" 2> /dev/null && pwd -P)" || CONSULT_LIB=""
if [[ ! -O "$CONSULT_LIB" || ! -f "$CONSULT_LIB/consult.sh" || -L "$CONSULT_LIB/consult.sh" || ! -r "$CONSULT_LIB/consult.sh" ||
  ! -O "$CONSULT_LIB/consult.sh" ]]; then
  echo "ERROR: lib/consult.sh is missing, unreadable, a symlink or not yours: these scripts run from a clone of the repository" >&2
  exit 2
fi
# shellcheck source=SCRIPTDIR/../../../lib/consult.sh
. "$CONSULT_LIB/consult.sh"
consult_admit || exit 2
# -p mode approves every tool and has no read-only sandbox, so a grant naming consult never reaches Kimi.
if ((CONSULT_GEMINI)); then
  echo "ERROR: under a Gemini worker no Kimi consult runs: Kimi has no read-only sandbox" >&2
  exit 2
fi
consult_mark

SID="${1-}"
PROMPT_FILE="${2:-}"
[[ -n "$PROMPT_FILE" ]] || { echo "usage: resume-kimi.sh <session-id-or-empty> <prompt-file> [kimi-dir] [effort] [model]" >&2; exit 2; }
KIMI_DIR="${3:-}"
EFFORT="${4:-$(consult_model kimi.consult.effort)}" || exit 2
MODEL="${5:-${KIMI_MODEL:-}}"
MODEL_ARGS=()
[[ -n "$MODEL" ]] && MODEL_ARGS=(-m "$MODEL")

if [[ ! -f "$PROMPT_FILE" ]]; then
  echo "ERROR: prompt file not found: $PROMPT_FILE" >&2
  exit 2
fi
KIMI_PROMPT_FLAG="--prompt="
if [[ $(( $(wc -c < "$PROMPT_FILE") + ${#CONSULT_MEMO} + 2 + ${#KIMI_PROMPT_FLAG} )) -gt 131071 ]]; then
  echo "ERROR: prompt exceeds 128KB; point kimi at files in cwd instead of inlining them" >&2
  exit 2
fi

# Session ids are opaque tokens (shape varies across kimi versions) — just
# reject anything that couldn't be a single CLI argument.
[[ -z "$KIMI_DIR" ]] || { consult_resume_dir "$KIMI_DIR" kimi; KIMI_DIR=$RESUME_DIR; }
consult_sid KIMI "$SID" "$KIMI_DIR" '^[A-Za-z0-9._-]+$' 'a valid token'

if [[ -z "$KIMI_DIR" ]]; then
  # What run-kimi.sh records, so a later "" resume has the id and runs in this
  # physical dir, wherever a link on the way points by then.
  HERE=$(pwd -P 2> /dev/null) || { echo "ERROR: the current directory cannot be resolved (removed?); run from one that exists" >&2; exit 2; }
  KIMI_DIR=$(consult_dir kimi)
  printf '%s' "$SID" > "$KIMI_DIR/session_id"
  printf '%s' "$HERE" > "$KIMI_DIR/cwd"
elif [[ ! -d "$KIMI_DIR" ]]; then
  echo "ERROR: kimi dir does not exist: $KIMI_DIR" >&2
  exit 2
fi

# Reuse the original run's cwd when recorded; kimi has no -C flag.
CWD="$PWD"
if [[ -f "$KIMI_DIR/cwd" ]]; then
  CWD=$(cat "$KIMI_DIR/cwd")
fi
if [[ ! -d "$CWD" ]]; then
  echo "ERROR: recorded cwd no longer exists: $CWD" >&2
  exit 2
fi

consult_followup "$KIMI_DIR" "$PROMPT_FILE"
RESPONSE_FILE="$KIMI_DIR/response-$N.md"
LOG_FILE="$KIMI_DIR/log-$N.txt"

IS_GIT=""
GIT_BEFORE=""
if git -C "$CWD" rev-parse --git-dir > /dev/null 2>&1; then
  IS_GIT=1
  GIT_BEFORE=$(git -C "$CWD" status --porcelain 2>/dev/null | sort)
fi

echo "Resuming kimi session $SID (model=${MODEL:-config default}, effort=$EFFORT, cwd=$CWD)..." >&2
echo "Output dir: $KIMI_DIR" >&2

set +e
(
  cd "$CWD" &&
  KIMI_MODEL_THINKING_EFFORT="$EFFORT" kimi \
    --session "$SID" \
    ${MODEL_ARGS[@]+"${MODEL_ARGS[@]}"} \
    "${KIMI_PROMPT_FLAG}$(cat "$KIMI_DIR/followup-$N.md")" \
    > "$RESPONSE_FILE" 2> "$LOG_FILE"
)
EXIT=$?
set -e

FILES_CHANGED=unknown
if [[ -n "$IS_GIT" ]]; then
  GIT_AFTER=$(git -C "$CWD" status --porcelain 2>/dev/null | sort)
  if [[ "$GIT_BEFORE" == "$GIT_AFTER" ]]; then
    FILES_CHANGED=none
  else
    FILES_CHANGED=DETECTED
    echo "WARNING: git status changed during the kimi run — review before trusting the worktree:" >&2
    diff <(printf '%s\n' "$GIT_BEFORE") <(printf '%s\n' "$GIT_AFTER") >&2 || true
  fi
fi

if [[ $EXIT -ne 0 ]]; then
  echo "ERROR: kimi exited with status $EXIT (3=blocked, 6=paused, other=failure)" >&2
  echo "--- log tail ---" >&2
  tail -50 "$LOG_FILE" >&2
fi

consult_trailer KIMI "$KIMI_DIR" "$SID" "$RESPONSE_FILE" "$LOG_FILE"
echo "FILES_CHANGED=$FILES_CHANGED"

exit $EXIT
