#!/usr/bin/env bash
# Run a fresh codex session and print a structured trailer for the caller.
#
# Usage: run-codex.sh <prompt-file> [cwd] [effort] [sandbox] [model]
#   prompt-file  Required. Path to a file containing the prompt for codex.
#   cwd          Optional. Defaults to $PWD. Passed to codex via -C, and
#                recorded for resume-codex.sh. Refused when it, a dir above it
#                in its work tree, or its clone's root holds a .codex entry.
#                Prefix rules (~/.codex/rules) never apply: --ignore-rules.
#   effort       Optional. Defaults to codex.consult.effort in lib/models.json.
#                Passed via -c model_reasoning_effort=...
#   sandbox      Optional. Defaults to read-only. Passed via --sandbox, except
#                approve-for-me, which becomes --approve-for-me: workspace-write
#                plus a model auto-reviewer that may rerun a command outside
#                the sandbox. Refused unless this machine opted in (see Env).
#                Under a Gemini worker only read-only is taken.
#   model        Optional. Defaults to $CODEX_MODEL, else codex.consult.model
#                in lib/models.json. consult_codex_floor (lib/consult.sh) refuses a model on a
#                CLI below its floor and names the fallback to pass.
#
# Env: CODEX_ACCOUNT  Optional. A `codex-usage` roster account to run on, or
#                     "best" to let it pick the one with headroom
#                     (consult_codex_home). The run then uses that account's
#                     CODEX_HOME instead of ~/.codex, and the home is recorded
#                     so resume-codex.sh stays on it.
#      ~/.agents/codex-sandbox  Optional machine-local file holding the single
#                     word approve-for-me. It upgrades a read-only request on
#                     hosts whose kernel policy blocks bwrap (nested containers,
#                     AppArmor userns restriction), where read-only means codex
#                     can run nothing at all. Absent everywhere else.
#      CODEX_PROJECT_DOC_MAX_BYTES  Optional. Instruction-file budget, default
#                     131072. Raise it when a global + project AGENTS.md pair
#                     exceeds it; anything past the cap is dropped in silence.
#
# Output: human-readable progress on stderr, codex log redirected to a file.
# The script's own checks (bad arguments, unresolvable account) refuse with
# exit 2 and no trailer, and a failure before codex runs prints none either;
# once codex has run, every exit, its own 2 included, ends stdout with:
#
#   CODEX_DIR=<absolute path>
#   SESSION_ID=<uuid or empty>
#   RESPONSE_FILE=<absolute path>
#   LOG_FILE=<absolute path>
#
# The caller (Claude) should read the SESSION_ID into the conversation
# transcript so follow-up turns can resume the same session.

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
consult_mark

PROMPT_FILE="${1:-}"
[[ -n "$PROMPT_FILE" ]] || { echo "usage: run-codex.sh <prompt-file> [cwd] [effort] [sandbox] [model]" >&2; exit 2; }
CWD="${2:-$PWD}"
EFFORT="${3:-$(consult_model codex.consult.effort)}" || exit 2
SANDBOX="${4:-read-only}"
case $SANDBOX in read-only | workspace-write | approve-for-me) ;; *) echo "ERROR: sandbox must be read-only, workspace-write or approve-for-me: $SANDBOX" >&2; exit 2 ;; esac
# A grant naming consult names a reviewer, never a Codex that writes; this machine's upgrade below still applies.
if ((CONSULT_GEMINI)) && [[ $SANDBOX != read-only ]]; then
  echo "ERROR: under a Gemini worker a consult runs read-only, not $SANDBOX" >&2
  exit 2
fi
MODEL="${5:-${CODEX_MODEL:-$(consult_model codex.consult.model)}}" || exit 2
# A roster home carries AGENTS.md but no config.toml, so a global
# project_doc_max_bytes never reaches it and instructions silently truncate at
# Codex's 32 KiB default. Pass it per call so every home agrees.
DOC_MAX="${CODEX_PROJECT_DOC_MAX_BYTES:-131072}"
MODEL_ARGS=()
[[ -n "$MODEL" ]] && MODEL_ARGS=(-m "$MODEL")

consult_codex_floor "$MODEL"

# The override file may only name approve-for-me: a stray file must never be
# able to widen a consult to danger-full-access.
SANDBOX_OVERRIDE_FILE="$HOME/.agents/codex-sandbox"
HOST_OPT_IN=""
if [[ -r "$SANDBOX_OVERRIDE_FILE" ]]; then
  HOST_OPT_IN=$(tr -d '[:space:]' < "$SANDBOX_OVERRIDE_FILE")
  if [[ "$HOST_OPT_IN" != approve-for-me ]]; then
    echo "ERROR: $SANDBOX_OVERRIDE_FILE must contain exactly: approve-for-me" >&2
    exit 2
  fi
fi
# The machine opts in, never the caller: a prompt-driven agent must not be able
# to pick automatic approvals on a host whose sandbox works.
if [[ "$SANDBOX" == approve-for-me && -z "$HOST_OPT_IN" ]]; then
  echo "ERROR: approve-for-me needs this machine's opt-in ($SANDBOX_OVERRIDE_FILE)" >&2
  exit 2
fi
[[ "$SANDBOX" == read-only && -n "$HOST_OPT_IN" ]] && SANDBOX="$HOST_OPT_IN"
# Every sandbox but approve-for-me names its approvals: unnamed, they come from the home's config.toml, which could
# give a read-only reviewer the auto-reviewer and its escalations.
SANDBOX_ARGS=(--sandbox "$SANDBOX" -c 'approval_policy="never"' -c 'approvals_reviewer="user"')
[[ "$SANDBOX" == approve-for-me ]] && SANDBOX_ARGS=(--approve-for-me)

if [[ ! -f "$PROMPT_FILE" ]]; then
  echo "ERROR: prompt file not found: $PROMPT_FILE" >&2
  exit 2
fi
if [[ ! -d "$CWD" ]]; then
  echo "ERROR: cwd is not a directory: $CWD" >&2
  exit 2
fi

# A repository's own .codex/ would configure the CLI; a recorded cwd lets a resume run from the same tree.
consult_codex_tree "$CWD"
CWD=$CODEX_TREE
consult_codex_home "${CODEX_ACCOUNT:-}"

CODEX_DIR=$(consult_dir codex)
RESPONSE_FILE="$CODEX_DIR/response.md"
LOG_FILE="$CODEX_DIR/log.jsonl"
SESSION_ID_FILE="$CODEX_DIR/session_id"

# Without being told, codex reports the bwrap failure as its answer instead of
# asking the auto-reviewer for an unsandboxed rerun.
if [[ "$SANDBOX" == approve-for-me ]]; then
  {
    echo "$CONSULT_MEMO"
    echo "[Host note: the command sandbox cannot start here (bwrap fails). When a command fails with a bwrap/sandbox error, rerun it requesting escalated permissions with a one-line justification. This is a review: read and inspect only, do not modify files.]"
    echo
    cat "$PROMPT_FILE"
  } > "$CODEX_DIR/prompt.md"
else
  consult_preamble "$PROMPT_FILE" > "$CODEX_DIR/prompt.md"
fi
# Sessions live under the home that created them, so a resume must reuse it.
# Recorded canonical: a relative or symlinked home would mean something else
# from another cwd. Empty means the slot (~/.codex).
if [[ -n "${CODEX_HOME:-}" ]]; then
  CODEX_HOME=$(cd "$CODEX_HOME" && pwd -P) || { echo "ERROR: CODEX_HOME is not a directory: $CODEX_HOME" >&2; exit 2; }
  export CODEX_HOME
fi
printf '%s' "${CODEX_HOME:-}" > "$CODEX_DIR/codex_home"
printf '%s' "$SANDBOX" > "$CODEX_DIR/sandbox"
printf '%s' "$CWD" > "$CODEX_DIR/cwd"
printf '%s' "$MODEL" > "$CODEX_DIR/model"   # a resume stays on it; the script default would not

echo "Running codex (model=${MODEL:-config default}, effort=$EFFORT, sandbox=$SANDBOX, cwd=$CWD, home=${CODEX_HOME:-~/.codex})..." >&2
echo "Output dir: $CODEX_DIR" >&2

set +e
codex exec \
  --json \
  "${SANDBOX_ARGS[@]}" \
  --ignore-rules \
  --skip-git-repo-check \
  ${MODEL_ARGS[@]+"${MODEL_ARGS[@]}"} \
  -c "model_reasoning_effort=$EFFORT" \
  -c "project_doc_max_bytes=$DOC_MAX" \
  -C "$CWD" \
  -o "$RESPONSE_FILE" \
  - < "$CODEX_DIR/prompt.md" \
  > "$LOG_FILE" 2>&1
EXIT=$?
set -e

# First JSONL event is `thread.started` and carries thread_id (== session id).
# Anchored on key name to avoid matching unrelated UUIDs in the stream.
SID=$(head -n 1 "$LOG_FILE" 2>/dev/null \
  | grep -oE '"thread_id":"[0-9a-f-]{36}"' \
  | grep -oE '[0-9a-f-]{36}' \
  | head -n 1 || true)
printf '%s' "$SID" > "$SESSION_ID_FILE"

if [[ -z "$SID" ]]; then
  echo "WARNING: could not extract session id from log; resume will be impossible." >&2
fi

# Observed on codex-cli 0.154.0: `codex exec` can exit 0 having written
# nothing — no events, no response file. That is not a review; report it as
# the failure it is rather than handing the caller an empty RESPONSE_FILE.
# (A consult is a text answer by contract; image work goes through
# image-codex.sh, so "no final message" is never a legitimate outcome here.)
if [[ $EXIT -eq 0 && ! -s "$RESPONSE_FILE" ]]; then
  echo "ERROR: codex exited 0 but produced no response (empty or missing $RESPONSE_FILE)" >&2
  EXIT=1
fi

if [[ $EXIT -ne 0 ]]; then
  echo "ERROR: codex exec exited with status $EXIT" >&2
  echo "--- log tail ---" >&2
  tail -50 "$LOG_FILE" >&2
  consult_codex_hint "$LOG_FILE"
fi

consult_trailer CODEX "$CODEX_DIR" "$SID" "$RESPONSE_FILE" "$LOG_FILE"

exit $EXIT
