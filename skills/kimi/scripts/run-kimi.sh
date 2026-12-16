#!/usr/bin/env bash
# Run a fresh Kimi Code session non-interactively and print a structured trailer.
#
# Usage: run-kimi.sh <prompt-file> [cwd] [effort] [model]
#   prompt-file  Required. Path to a file containing the prompt for kimi.
#   cwd          Optional. Defaults to $PWD. The script cds there (kimi has no
#                -C flag; the workspace is the process working directory).
#   effort       Optional. Defaults to kimi.consult.effort in lib/models.json. Exported as KIMI_MODEL_THINKING_EFFORT
#                (kimi's forced thinking-effort override). Valid: off|low|high|max
#                (models can restrict the set; kimi warns on unsupported values).
#   model        Optional. Defaults to $KIMI_MODEL, else empty = the account's
#                default_model from ~/.kimi-code/config.toml (login-managed).
#                Pass a model ALIAS as kimi knows it (see `kimi provider list`).
#
# SAFETY: kimi -p mode auto-approves tool calls and has NO read-only sandbox
# (unlike codex --sandbox read-only). The prompt should instruct kimi not to
# modify files, and this script fingerprints `git status` before/after and
# reports FILES_CHANGED in the trailer so silent writes get noticed.
#
# Output: human-readable progress on stderr; kimi's stderr (thinking/tool
# progress + resume hint) goes to the log file. Once kimi has run, the last 5
# lines of stdout are guaranteed to be:
#
#   KIMI_DIR=<absolute path>
#   SESSION_ID=<session_... or empty>
#   RESPONSE_FILE=<absolute path>
#   LOG_FILE=<absolute path>
#   FILES_CHANGED=<none|DETECTED|unknown>
#
# The caller (Claude) should read SESSION_ID and KIMI_DIR into the conversation
# transcript so follow-up turns can resume the same session.
#
# Exit codes are kimi's own: 0 completed, 3 blocked, 6 paused, else error. The
# script's own checks refuse with exit 2 and no trailer, and a failure before
# kimi runs prints none either.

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

PROMPT_FILE="${1:-}"
[[ -n "$PROMPT_FILE" ]] || { echo "usage: run-kimi.sh <prompt-file> [cwd] [effort] [model]" >&2; exit 2; }
CWD="${2:-$PWD}"
EFFORT="${3:-$(consult_model kimi.consult.effort)}" || exit 2
MODEL="${4:-${KIMI_MODEL:-}}"
MODEL_ARGS=()
[[ -n "$MODEL" ]] && MODEL_ARGS=(-m "$MODEL")

if [[ ! -f "$PROMPT_FILE" ]]; then
  echo "ERROR: prompt file not found: $PROMPT_FILE" >&2
  exit 2
fi
if [[ ! -d "$CWD" ]]; then
  echo "ERROR: cwd is not a directory: $CWD" >&2
  exit 2
fi
# The prompt travels as one argv entry (-p has no stdin mode), and Linux caps a
# single argument at 128 KiB including the flag and its NUL.
KIMI_PROMPT_FLAG="--prompt="
if [[ $(( $(wc -c < "$PROMPT_FILE") + ${#CONSULT_MEMO} + 2 + ${#KIMI_PROMPT_FLAG} )) -gt 131071 ]]; then
  echo "ERROR: prompt exceeds 128KB; point kimi at files in cwd instead of inlining them" >&2
  exit 2
fi

KIMI_DIR=$(consult_dir kimi)
RESPONSE_FILE="$KIMI_DIR/response.md"
LOG_FILE="$KIMI_DIR/log.txt"
SESSION_ID_FILE="$KIMI_DIR/session_id"

consult_preamble "$PROMPT_FILE" > "$KIMI_DIR/prompt.md"
CWD=$(cd "$CWD" && pwd -P)
printf '%s' "$CWD" > "$KIMI_DIR/cwd"

# Fingerprint the worktree so unrequested writes are detectable afterwards.
IS_GIT=""
GIT_BEFORE=""
if git -C "$CWD" rev-parse --git-dir > /dev/null 2>&1; then
  IS_GIT=1
  GIT_BEFORE=$(git -C "$CWD" status --porcelain 2>/dev/null | sort)
fi

echo "Running kimi (model=${MODEL:-config default}, effort=$EFFORT, cwd=$CWD)..." >&2
echo "Output dir: $KIMI_DIR" >&2

set +e
(
  cd "$CWD" &&
  KIMI_MODEL_THINKING_EFFORT="$EFFORT" kimi \
    ${MODEL_ARGS[@]+"${MODEL_ARGS[@]}"} \
    "${KIMI_PROMPT_FLAG}$(cat "$KIMI_DIR/prompt.md")" \
    > "$RESPONSE_FILE" 2> "$LOG_FILE"
)
EXIT=$?
set -e

# In text mode kimi prints "To resume this session: kimi -r <id>" on stderr.
# The id's SHAPE is not a stable contract across kimi versions (uuid-suffixed
# today, ULID-like in doc examples), so take the last token of the hint line
# rather than pattern-matching the id itself.
SID=$(grep 'To resume this session:' "$LOG_FILE" 2>/dev/null | tail -n 1 | awk '{print $NF}' || true)
[[ "$SID" =~ ^[A-Za-z0-9._-]+$ ]] || SID=""
printf '%s' "$SID" > "$SESSION_ID_FILE"

if [[ -z "$SID" ]]; then
  echo "WARNING: could not extract session id from log; resume will be impossible." >&2
fi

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
