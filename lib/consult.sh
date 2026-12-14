# shellcheck shell=bash
# The consult steps shared by the codex, claude and kimi skills' run-*.sh and resume-*.sh (and image-codex.sh), each of
# which sources this file through its own physical dir. Bash 3.2 syntax: the scripts run on stock macOS too. Every
# refusal is exit 2 with no trailer, as the scripts document.

# A consult's prompt opens with it: reviewers and workers never touch the shared memory the owner's AGENTS.md tells
# sessions to use.
CONSULT_MEMO="You are a subagent. Don't run memo."

# Prints prompt file $1 as a turn sends it: the memo line, a blank line, then the prompt.
consult_preamble() {
  echo "$CONSULT_MEMO"
  echo
  cat "$1"
}

# Prints the path of a new dir $1-XXXXXXXX under ${TMPDIR:-/tmp}, absolute since the scripts cd before writing into it,
# with one trailing slash dropped (stock macOS sets one) and the template after -- so no TMPDIR reads as options.
consult_dir() {
  local t="${TMPDIR:-/tmp}"
  [[ $t == /* ]] || t="${PWD%/}/$t"
  mktemp -d -- "${t%/}/$1-XXXXXXXX"
}

# Sets SID to $2, else to the id that dir $3 records, refused unless it matches pattern $4 ($5 names that shape) and,
# when $3 records an id, is that id. $1 is the trailer's prefix, naming the dir in the refusal.
# shellcheck disable=SC2034 # SID is read by the sourcing scripts
consult_sid() {
  local stored re="$4"
  SID="$2"
  if [[ -z "$SID" ]]; then
    if [[ -z "$3" || ! -f "$3/session_id" ]]; then
      echo "ERROR: no session id supplied and no $3/session_id to recover from" >&2
      exit 2
    fi
    SID=$(cat "$3/session_id")
  fi
  if [[ ! "$SID" =~ $re ]]; then
    echo "ERROR: session id does not look like $5: $SID" >&2
    exit 2
  fi
  if [[ -n "$3" && -f "$3/session_id" ]]; then
    stored=$(cat "$3/session_id")
    if [[ -n "$stored" && "$stored" != "$SID" ]]; then
      echo "ERROR: session id mismatch: arg=$SID, stored in $3/session_id=$stored" >&2
      echo "       Refusing to run — passing the wrong $1_DIR would cross-contaminate artifacts." >&2
      exit 2
    fi
  fi
}

# Sets N to the first follow-up turn of dir $1 with no response-N.md and writes prompt file $2 as followup-N.md.
# Not atomic: two resumes of one dir at once can pick the same N.
# shellcheck disable=SC2034 # N is read by the sourcing scripts
consult_followup() {
  N=1
  while [[ -e "$1/response-$N.md" ]]; do
    N=$((N + 1))
  done
  [[ "$2" -ef "$1/followup-$N.md" ]] && { echo "ERROR: the prompt file is this run's own followup-$N.md" >&2; exit 2; }
  consult_preamble "$2" > "$1/followup-$N.md"
}

# Refuses model $1 (exit 2) on a Codex CLI older than its floor: there an older CLI gets a 400 that reads like an
# entitlement problem ("not supported when using Codex with a ChatGPT account"). An unreadable version, or a sort without
# -V, lets the call through to that 400; a prerelease compares as its release, as Codex's own catalog request does.
# Floors are for ChatGPT sign-in, and 6.3 Astra's is the help center's 0.177.1, not the catalog's 0.177.0. Updating the
# CLI is the owner's call under the release-age rule, so no line names an update command. Sets CONSULT_HINT.
# shellcheck disable=SC2034 # CONSULT_HINT is read by consult_codex_hint
consult_codex_floor() {
  local floor="" older="" v oldest=""
  case $1 in
    gpt-6.3-astra) floor=0.177.1 older="gpt-6.2-astra (CLI >= 0.166.0; below that, gpt-6-astra)" ;;
    gpt-6.2-astra) floor=0.166.0 older=gpt-6-astra ;;
    gpt-6.2-*) floor=0.166.0 older="gpt-6.1-sol (CLI >= 0.159.1; below that, gpt-6-astra)" ;;
    gpt-6.1-sol) floor=0.159.1 older=gpt-6-astra ;;
  esac
  v=$(codex --version 2> /dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true)
  [[ -n $floor && -n $v ]] && oldest=$(printf '%s\n' "$floor" "$v" | sort -V 2> /dev/null | head -n 1 || true)
  if [[ -n $oldest && $oldest != "$floor" ]]; then
    echo "ERROR: $1 needs Codex CLI >= $floor (found $v): update the Codex CLI to >= $floor, or pass $older" >&2
    exit 2
  fi
  if [[ -n $oldest ]]; then
    CONSULT_HINT="HINT: Codex CLI $v meets $1's floor ($floor), so this account cannot run it yet: it is outside the model's staged rollout, or its plan lacks the model. Pass ${older%% (*} instead."
  else
    CONSULT_HINT="HINT: this CLI and account cannot run $1. Check the Codex CLI version (found ${v:-unknown}; updating it is the owner's call), the slug, and whether the account's plan includes the model."
  fi
}

# Prints CONSULT_HINT when codex log $1 holds the "not supported" 400. Error events only: a consult that read this
# repository quotes the same text in its tool output.
consult_codex_hint() {
  if grep -qE '^\{"type":"(error|turn\.failed)".*not supported when using Codex with a ChatGPT account' "$1" 2> /dev/null; then
    echo "$CONSULT_HINT" >&2
  fi
}

# The trailer's first four lines, stdout's last once the CLI has run: $1_DIR, SESSION_ID, RESPONSE_FILE, LOG_FILE.
consult_trailer() {
  echo "$1_DIR=$2"
  echo "SESSION_ID=$3"
  echo "RESPONSE_FILE=$4"
  echo "LOG_FILE=$5"
}
