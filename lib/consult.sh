# shellcheck shell=bash
# The consult steps shared by the codex, claude and kimi skills' run-*.sh and resume-*.sh (and image-codex.sh), each of
# which sources this file through its own physical dir; the gemini skill's run-gemini.sh and claude-usage's prune use its
# consult dirs. Bash 3.2 syntax: the scripts run on stock macOS too. Every refusal is exit 2 with no trailer, as the
# scripts document.

# A consult's prompt opens with it: reviewers and workers never touch the shared memory the owner's AGENTS.md tells
# sessions to use.
CONSULT_MEMO="You are a subagent. Don't run memo."

# Marks everything this consult starts with lib/director.sh's AGENT_CONSULT: a reviewer, read-only by intent, starts no
# worker. The CLI's initial environment carries it, so it holds for every command still below the CLI. A Claude Code
# session's identity and messaging channel are not the CLI's to inherit.
consult_mark() {
  unset CLAUDE_PID "${!CLAUDE_CODE_MESSAGING_@}"
  export AGENT_CONSULT=1
}

# Prints prompt file $1 as a turn sends it: the memo line, a blank line, then the prompt.
consult_preamble() {
  echo "$CONSULT_MEMO"
  echo
  cat "$1"
}

# Succeeds when $1 is a real dir of this user's, mode 700, with no ACL. Trailing slashes go first: with one, -L follows
# a link. ls -l's mode: characters 2-10 are the permission bits; the 11th is blank, or . for an SELinux context alone;
# + marks an ACL and ? one ls could not read, and macOS prints @ for extended attributes, which hides +, so there only
# ls -e's extra lines show an ACL. Any other mark is refused.
consult_private() {
  local d=$1 m="" e
  while [[ $d == ?*/ ]]; do d=${d%/}; done
  [[ -L $d || ! -d $d || ! -O $d ]] && return 1
  m=$(ls -ld -- "$d" 2> /dev/null) && [[ ${m:1:9} == rwx------ ]] || return 1
  case ${m:10:1} in
    ' ' | .) return 0 ;;
    @) e=$(ls -lde -- "$d" 2> /dev/null) && [[ $e != *$'\n'* ]] ;;
    *) return 1 ;;
  esac
}

# Sets CONSULT_ROOT to the physical path of ~/.cache/consult, made mode 700 when $1 is make. Consult dirs live there, not
# in TMPDIR, so a conversation can be resumed after a restart empties the temp dir. Returns 1 when the root is missing
# and $1 is not make; 2, with one ERROR: line, when HOME is not absolute or the root fails consult_private.
consult_root() {
  local r
  [[ ${HOME:-} == /* ]] || { echo "ERROR: HOME is not an absolute path: ${HOME:-}" >&2; return 2; }
  r="${HOME%/}/.cache/consult"
  if [[ ${1:-} == make ]]; then
    mkdir -p -- "${HOME%/}/.cache" 2> /dev/null
    mkdir -m 700 -- "$r" 2> /dev/null
    [[ -e $r || -L $r ]] || { echo "ERROR: cannot create $r" >&2; return 2; }
  elif [[ ! -e $r && ! -L $r ]]; then
    return 1
  fi
  consult_private "$r" || { echo "ERROR: $r must be a directory of yours, mode 700, with no ACL" >&2; return 2; }
  CONSULT_ROOT=$(cd -P -- "$r" && pwd -P) || { echo "ERROR: cannot enter $r" >&2; return 2; }
}

consult_dir() {
  consult_root make || return 2
  mktemp -d -- "$CONSULT_ROOT/$1-XXXXXXXX" 2> /dev/null || { echo "ERROR: cannot make a dir under $CONSULT_ROOT" >&2; return 2; }
}

# Prints each consult dir untouched for over $1 days; when $2 is 1, removes it right after its own tests and prints it
# after: a reader slow to drain stdout must not stretch the gap between test and removal. Only real dirs directly under
# the root, named as the consult scripts name them, are candidates. Ages are in minutes, not -mtime's whole days.
# Returns 1 when a removal fails, 2 when the root is unsafe.
consult_prune() {
  local rc=0 d f re='/(codex|codex-img|claude|kimi|gemini)-[A-Za-z0-9]{8}$'
  consult_root || { rc=$?; ((rc == 1)) && return 0; return 2; }
  for d in "$CONSULT_ROOT"/*; do
    [[ $d =~ $re && -d $d && ! -L $d ]] || continue
    f=$(find -P "$d" -prune -mmin +$(($1 * 1440)) 2> /dev/null) && [[ -n $f ]] || continue
    if (($2)); then rm -rf -- "$d" || { rc=1; continue; }; fi
    echo "$d"
  done
  return "$rc"
}

# Prints default $1 (<group>.<role>.<model|effort>) from lib/models.json, through the models.sh beside this file, checked
# as the scripts check this file. A refusal is one ERROR: line and status 2, for the caller's `|| exit 2`.
consult_model() {
  local d r
  d=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" 2> /dev/null && pwd -P) || d=""
  r="$d/models.sh"
  if [[ -z $d || ! -O $d || ! -f $r || -L $r || ! -r $r || ! -x $r || ! -O $r ]]; then
    echo "ERROR: lib/models.sh is missing, a symlink, not executable or not yours: pass the model and effort explicitly" >&2
    return 2
  fi
  "$r" "$1"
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
  # A retried turn overwrites its followup-N.md, which adds no entry to the dir: the touch keeps the dir's age its last
  # turn. -c: a dir a prune just removed is not made again as a file.
  touch -c -- "$1"
}

# Refuses model $1 (exit 2) on a Codex CLI below its floor, where the CLI's 400 reads like an entitlement problem ("not
# supported when using Codex with a ChatGPT account"). An unreadable version or a sort without -V lets the call through;
# a prerelease compares as its release, as Codex's own catalog request does. 6.3 Astra's floor is the help center's 0.177.1
# for ChatGPT sign-in, not the catalog's 0.177.0. No line names an update command: updating is the owner's call.
consult_codex_floor() {
  local floor="" older="" v oldest=""
  case $1 in
    gpt-6.3-astra) floor=0.177.1 older="gpt-6.2-astra (CLI >= 0.166.0; below that, gpt-6-astra)" ;;
    gpt-6.2-astra) floor=0.166.0 older=gpt-6-astra ;;
    gpt-6.2-sol) floor=0.166.0 older="gpt-6.1-sol (CLI >= 0.159.1; below that, gpt-6-astra)" ;;
    gpt-6.1-sol) floor=0.159.1 older=gpt-6-astra ;;
  esac
  v=$(codex --version 2> /dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true)
  [[ -n $floor && -n $v ]] && oldest=$(printf '%s\n' "$floor" "$v" | sort -V 2> /dev/null | head -n 1 || true)
  if [[ -n $oldest && $oldest != "$floor" ]]; then
    echo "ERROR: $1 needs Codex CLI >= $floor (found $v): update the Codex CLI to >= $floor, or pass $older" >&2
    exit 2
  fi
  if [[ -n $oldest ]]; then # set only when sort -V compared both versions
    CONSULT_HINT="HINT: Codex CLI $v meets $1's floor ($floor), so this account cannot run it yet: it is outside the model's staged rollout, or its plan lacks the model. Pass ${older%% (*} instead."
  else
    CONSULT_HINT="HINT: this CLI and account cannot run $1. Check the Codex CLI version (found ${v:-unknown}; updating it is the owner's call), the slug, and whether the account's plan includes the model."
  fi
}

# Prints CONSULT_HINT when codex log $1, from byte offset $2 on, holds the "not supported" 400. Error events only: a
# consult that read this repository quotes the same text in its tool output. grep reads to the end, so no SIGPIPE.
consult_codex_hint() {
  if tail -c "+$((${2:-0} + 1))" "$1" 2> /dev/null |
    grep -E '^\{"type":"(error|turn\.failed)".*not supported when using Codex with a ChatGPT account' > /dev/null; then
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
