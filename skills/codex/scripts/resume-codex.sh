#!/usr/bin/env bash
# Resume an existing codex session by id and print a structured trailer.
#
# Usage: resume-codex.sh <session-id-or-empty> <prompt-file> [codex-dir] [effort] [model]
#   session-id   The UUID returned by run-codex.sh as SESSION_ID=...
#                Pass the empty string ("") to infer it from <codex-dir>/session_id.
#   prompt-file  Required. Path to a file containing the follow-up prompt.
#   codex-dir    Optional. The CODEX_DIR returned by run-codex.sh. If supplied,
#                response/log files are written under it with numbered suffixes
#                so prior turns are preserved. If both session-id and codex-dir
#                are supplied, the script verifies they match when the dir
#                records an id, and refuses to run if they do not. If codex-dir is omitted, a fresh dir is created.
#                Under a Gemini worker it is required: a read-only run's dir.
#   effort       Optional. Defaults to codex.consult.effort in lib/models.json.
#   model        Optional. Defaults to the model run-codex.sh recorded in
#                <codex-dir>/model, so a session stays on the model it
#                started with; without that record, $CODEX_MODEL, else
#                codex.consult.model in lib/models.json. A UUID-only resume
#                of a session on any other model must therefore name its
#                model here. The CLI floor is checked for that resolved model.
#
# Each resume passes the sandbox <codex-dir>/sandbox records, which run-codex.sh or
# image-codex.sh wrote, since Codex takes a resume's sandbox from the call, not the
# session. A dir with no record resumes read-only, an image dir workspace-write. As
# in run-codex.sh, read-only becomes approve-for-me where this machine opts in, and a
# recorded approve-for-me resumes read-only where it does not.
#
# The session is resumed from the cwd run-codex.sh recorded (<codex-dir>/cwd;
# without codex-dir, the session's own), which is checked for a .codex entry
# as run-codex.sh checks it; a codex-dir with no recorded cwd uses its session's
# cwd too, and is refused when the session's rollout records none.
# It runs in the CODEX_HOME recorded by run-codex.sh
# (<codex-dir>/codex_home) — sessions live under the home that created them, so
# CODEX_ACCOUNT is ignored here and the file wins over an inherited CODEX_HOME.
# Without codex-dir the home is found by the session's rollout file; that pins
# a path, not a login — re-logging a roster home as someone else moves its
# sessions with it.
#
# Output: same structured trailer as run-codex.sh, on the same terms: none on
# the script's own exit-2 refusals or a failure before codex runs; once codex
# has run, every exit, its own 2 included, ends with it.
#
# WARNING: Do not run resume-codex.sh in parallel against the same CODEX_DIR.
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
consult_mark
consult_abs_path

SID="${1-}"
PROMPT_FILE="${2:-}"
[[ -n "$PROMPT_FILE" ]] || { echo "usage: resume-codex.sh <session-id-or-empty> <prompt-file> [codex-dir] [effort] [model]" >&2; exit 2; }
CODEX_DIR="${3:-}"
EFFORT="${4:-$(consult_model codex.consult.effort)}" || exit 2
MODEL="${5:-}"
# A roster home carries AGENTS.md but no config.toml, so a global
# project_doc_max_bytes never reaches it and instructions silently truncate at
# Codex's 32 KiB default. Pass it per call so every home agrees.
DOC_MAX="${CODEX_PROJECT_DOC_MAX_BYTES:-131072}"

if [[ ! -f "$PROMPT_FILE" ]]; then
  echo "ERROR: prompt file not found: $PROMPT_FILE" >&2
  exit 2
fi

# Absolute before the cd into the recorded tree below.
[[ -z "$CODEX_DIR" ]] || { consult_resume_dir "$CODEX_DIR" codex codex-img; CODEX_DIR=$RESUME_DIR; }
SANDBOX_OVERRIDE_FILE="$HOME/.agents/codex-sandbox"
HOST_OPT_IN=""
[[ -r "$SANDBOX_OVERRIDE_FILE" ]] && HOST_OPT_IN=$(tr -d '[:space:]' < "$SANDBOX_OVERRIDE_FILE")
# A resume does not keep its session's sandbox, so the record decides: only a missing one defaults, and an unreadable,
# non-regular or unknown one fails closed.
RECORDED_SANDBOX=""
SANDBOX=read-only
# An image dir with no record defaults to its run's workspace-write only while it holds its own session id, so no
# other session resumes writable through it.
if [[ ${CODEX_DIR##*/} == codex-img-* && -f "$CODEX_DIR/session_id" ]] &&
  [[ $(cat "$CODEX_DIR/session_id") =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
  SANDBOX=workspace-write
fi
if [[ -n "$CODEX_DIR" && (-e "$CODEX_DIR/sandbox" || -L "$CODEX_DIR/sandbox") ]]; then
  [[ -f "$CODEX_DIR/sandbox" && -r "$CODEX_DIR/sandbox" ]] && RECORDED_SANDBOX=$(cat "$CODEX_DIR/sandbox")
  SANDBOX=$RECORDED_SANDBOX
  case $SANDBOX in
    read-only | workspace-write | approve-for-me) ;;
    *) echo "ERROR: $CODEX_DIR/sandbox records no sandbox this script runs: ${SANDBOX:-nothing readable}" >&2; exit 2 ;;
  esac
fi
[[ $SANDBOX == approve-for-me && $HOST_OPT_IN != approve-for-me ]] && SANDBOX=read-only
[[ $SANDBOX == read-only && $HOST_OPT_IN == approve-for-me ]] && SANDBOX=approve-for-me
# Under a Gemini worker a resume stays a reviewer: only the dir of a run recorded read-only (or this machine's upgrade of
# it), holding the id it resumes. A UUID alone could name any session a home holds, a writer's included.
if ((CONSULT_GEMINI)); then
  RECORDED_SID=""
  [[ -n "$CODEX_DIR" && -f "$CODEX_DIR/session_id" ]] && RECORDED_SID=$(cat "$CODEX_DIR/session_id")
  if ! [[ "$RECORDED_SANDBOX" == read-only || ("$RECORDED_SANDBOX" == approve-for-me && "$HOST_OPT_IN" == approve-for-me) ]] ||
    [[ ! "$RECORDED_SID" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ || -n "$SID" && "$SID" != "$RECORDED_SID" ]]; then
    echo "ERROR: under a Gemini worker a resume needs the CODEX_DIR of a read-only run that recorded its session id" >&2
    exit 2
  fi
  # The id checked here, never one a later read of the record might give.
  SID=$RECORDED_SID
fi
consult_sid CODEX "$SID" "$CODEX_DIR" '^[0-9a-f-]{36}$' 'a UUID'
# The session's own model beats the script default: a resume that silently
# switched a Sol session to Astra would change the reviewer mid-conversation.
# Resolved before a fresh dir exists, so a floor refusal leaves none behind.
[[ -z "$MODEL" && -n "$CODEX_DIR" && -s "$CODEX_DIR/model" ]] && MODEL=$(cat "$CODEX_DIR/model")
MODEL="${MODEL:-${CODEX_MODEL:-$(consult_model codex.consult.model)}}" || exit 2
consult_codex_floor "$MODEL"
# The tree the consult ran in: the dir's record, else the session's own (rollout_cwd). Never wherever the caller stands.
TREE=""
# Read whole, so the .codex check sees a newline that ends the recorded path.
[[ -n "$CODEX_DIR" && -s "$CODEX_DIR/cwd" ]] && TREE=$(cat "$CODEX_DIR/cwd" && echo .) && TREE=${TREE%.}
# The cwd of session SID, from the first line (session_meta) of its rollout under home $1; empty without one. An
# escaped path is not parsed.
rollout_cwd() {
  local r t q='"'
  r=$(find -L "$1/sessions" -maxdepth 4 -type f -name "rollout-*-${SID}.jsonl" -print -quit 2> /dev/null || true)
  [[ -n "$r" ]] || return 0
  t=$(head -n 1 "$r" 2> /dev/null | grep -oE "${q}cwd${q}:${q}[^${q}\\]*${q}" | head -n 1 || true)
  t=${t#"${q}cwd${q}:${q}"}
  printf '%s' "${t%"$q"}"
}

# Sessions live under the home that created them. The recorded home wins; with
# a UUID-only resume (no codex-dir), find the rollout file that carries the id
# across the slot and every roster home instead of searching the slot blindly.
if [[ -f "$CODEX_DIR/codex_home" ]]; then
  RECORDED=$(cat "$CODEX_DIR/codex_home")
  if [[ -n "$RECORDED" ]]; then
    [[ -d "$RECORDED" ]] || { echo "ERROR: recorded CODEX_HOME no longer exists: $RECORDED" >&2; exit 2; }
    export CODEX_HOME="$RECORDED"
  else
    unset CODEX_HOME
  fi
else
  # Exactly one home may own the rollout. Two (a copied session, a roster
  # entry symlinked to the slot) is ambiguous, and none means the caller has
  # to say — guessing would pin a wrong home into this dir for every later resume.
  FOUND=()
  for home in "${CODEX_HOME:-}" "$HOME/.codex" "${CODEX_ACCOUNTS_ROOT:-$HOME/.codex-accounts}"/*/; do
    [[ -n "$home" && -d "$home/sessions" ]] || continue
    real=$(cd "$home" && pwd -P) || continue
    [[ -n "$(find -L "$real/sessions" -maxdepth 4 -type f -name "rollout-*-${SID}.jsonl" -print -quit 2> /dev/null)" ]] || continue
    for seen in "${FOUND[@]:-}"; do [[ "$seen" == "$real" ]] && continue 2; done
    FOUND+=("$real")
  done
  case ${#FOUND[@]} in
    1)
      export CODEX_HOME="${FOUND[0]}"
      [[ -n "$TREE" ]] || TREE=$(rollout_cwd "$CODEX_HOME")
      [[ -n "$TREE" ]] || { echo "ERROR: no cwd in the rollout for $SID: pass the CODEX_DIR from the first call" >&2; exit 2; }
      ;;
    0) echo "ERROR: no rollout for $SID under ~/.codex or any roster home — pass the CODEX_DIR from the first call" >&2; exit 2 ;;
    *) echo "ERROR: rollout for $SID exists in several homes (${FOUND[*]}) — pass the CODEX_DIR from the first call" >&2; exit 2 ;;
  esac
fi
# A dir from before cwds were recorded resumes from its session's cwd, under the same .codex check.
[[ -n "$TREE" ]] || TREE=$(rollout_cwd "${CODEX_HOME:-$HOME/.codex}")
[[ -n "$TREE" ]] || { echo "ERROR: $CODEX_DIR records no cwd, and its session's rollout has none: start a fresh consult with run-codex.sh" >&2; exit 2; }
consult_codex_tree "$TREE"
TREE=$CODEX_TREE
[[ -n "$CODEX_DIR" ]] || CODEX_DIR=$(consult_dir codex)
[[ -n "${CODEX_ACCOUNT:-}" ]] && echo "NOTE: CODEX_ACCOUNT is ignored on resume; staying on ${CODEX_HOME:-~/.codex}" >&2

# A fresh dir must carry the same metadata run-codex.sh writes, or the next
# resume against it has no id and no home to go on.
[[ -f "$CODEX_DIR/session_id" ]] || printf '%s' "$SID" > "$CODEX_DIR/session_id"
[[ -f "$CODEX_DIR/codex_home" ]] || printf '%s' "${CODEX_HOME:-}" > "$CODEX_DIR/codex_home"
[[ -f "$CODEX_DIR/cwd" ]] || printf '%s' "$TREE" > "$CODEX_DIR/cwd"
[[ -e "$CODEX_DIR/sandbox" || -L "$CODEX_DIR/sandbox" ]] || printf '%s' "$SANDBOX" > "$CODEX_DIR/sandbox"

MODEL_ARGS=(-m "$MODEL")
[[ -f "$CODEX_DIR/model" ]] || printf '%s' "$MODEL" > "$CODEX_DIR/model"

# codex exec resume takes no --sandbox or --approve-for-me, so both go through -c; approve-for-me is run-codex.sh's
# --approve-for-me spelled out. Every other resume names its approvals too: unnamed, they carry over from the thread,
# an approve-for-me thread's auto-reviewer included.
SANDBOX_ARGS=(-c "sandbox_mode=\"$SANDBOX\"" -c 'approval_policy="never"' -c 'approvals_reviewer="user"')
[[ $SANDBOX == approve-for-me ]] &&
  SANDBOX_ARGS=(-c 'sandbox_mode="workspace-write"' -c 'approval_policy="on-request"' -c 'approvals_reviewer="auto_review"')

consult_followup "$CODEX_DIR" "$PROMPT_FILE"
RESPONSE_FILE="$CODEX_DIR/response-$N.md"
LOG_FILE="$CODEX_DIR/log.jsonl"
# Every turn appends to this one log, so the 400 hint reads only the bytes this turn adds; an unreadable size skips it.
LOG_OFFSET=0
[[ -f "$LOG_FILE" ]] && { LOG_OFFSET=$(wc -c 2> /dev/null < "$LOG_FILE") || LOG_OFFSET=""; }

echo "Resuming codex session $SID (model=${MODEL:-config default}, effort=$EFFORT, home=${CODEX_HOME:-~/.codex})..." >&2
echo "Output dir: $CODEX_DIR" >&2

set +e
cd -- "$TREE" || exit 2
# -C: a resume otherwise runs in the cwd its session saved, whatever the process's.
codex exec -C "$TREE" resume "$SID" \
  --json \
  --ignore-rules \
  --skip-git-repo-check \
  "${MODEL_ARGS[@]}" \
  -c "model_reasoning_effort=$EFFORT" \
  -c "project_doc_max_bytes=$DOC_MAX" \
  "${SANDBOX_ARGS[@]}" \
  -o "$RESPONSE_FILE" \
  - < "$CODEX_DIR/followup-$N.md" \
  >> "$LOG_FILE" 2>&1
EXIT=$?
set -e

# Observed on codex-cli 0.154.0: `codex exec resume` can exit 0 having written
# nothing — no events, no response file. That is not a review; report it as
# the failure it is rather than handing the caller an empty RESPONSE_FILE.
# (A consult is a text answer by contract; image work goes through
# image-codex.sh, so "no final message" is never a legitimate outcome here.)
if [[ $EXIT -eq 0 && ! -s "$RESPONSE_FILE" ]]; then
  echo "ERROR: codex exited 0 but produced no response (empty or missing $RESPONSE_FILE)" >&2
  EXIT=1
fi

if [[ $EXIT -ne 0 ]]; then
  echo "ERROR: codex exec resume exited with status $EXIT" >&2
  echo "--- log tail ---" >&2
  tail -50 "$LOG_FILE" >&2
  [[ -z "$LOG_OFFSET" ]] || consult_codex_hint "$LOG_FILE" "$LOG_OFFSET"
fi

consult_trailer CODEX "$CODEX_DIR" "$SID" "$RESPONSE_FILE" "$LOG_FILE"

exit $EXIT
