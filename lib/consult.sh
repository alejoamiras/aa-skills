# shellcheck shell=bash disable=SC2034 # CONSULT_GEMINI and the CONSULT_CODEX_* constants are read by the scripts that source this file
# The consult steps shared by the codex, claude and kimi skills' run-*.sh and resume-*.sh (and image-codex.sh), each of
# which sources this file through its own physical dir; the gemini skill's consult scripts and review leg admit their
# caller through it (consult-lib.sh's gc_admit), and its run-gemini.sh and claude-usage's prune use its consult dirs.
# Bash 3.2 syntax: the scripts run on stock macOS too. Every refusal is exit 2 with no trailer, as the scripts document.

# A consult's prompt opens with it: reviewers and workers never touch the shared memory the owner's AGENTS.md tells
# sessions to use.
CONSULT_MEMO="You are a subagent. Don't run memo."

# Where Codex's sandbox cannot start (~/.agents/codex-sandbox says approve-for-me), a session told nothing reports the
# bwrap failure as its answer instead of asking the reviewer for an unsandboxed rerun.
CONSULT_CODEX_NOTE="[Host note: the command sandbox cannot start here (bwrap fails). When a command fails with a bwrap/sandbox error, rerun it requesting escalated permissions with a one-line justification.]"

# Stable Codex features that reach outside a turn's shell (`codex features list`); writers and orchy leads turn each off.
CONSULT_CODEX_OFF=(apps plugins remote_plugin browser_use browser_use_external computer_use image_generation
  in_app_browser in_app_local_automation hooks skill_mcp_dependency_install)

# Marks everything this consult starts with lib/director.sh's AGENT_CONSULT: a reviewer, read-only by intent, starts no
# worker. The CLI's initial environment carries it, so it holds for every command still below the CLI. A Claude Code
# session's identity and messaging channel are not the CLI's to inherit.
consult_mark() {
  unset CLAUDE_PID "${!CLAUDE_CODE_MESSAGING_@}"
  export AGENT_CONSULT=1
}

# Runs before consult_mark, whose AGENT_CONSULT it would otherwise read as its own; an admitted run keeps the worker's
# markers, so stopping the worker still sweeps it. $1, the kind a worker's grant must name: consult (default) gates a
# Gemini worker only; gemini, for the Gemini review leg, which runs with this user's power, gates every worker. No
# command comes from the caller's PATH, which may hold a reviewed repository's dirs: the director's readlink runs on
# /usr/bin:/bin.
consult_admit() {
  local d kind=${1:-consult} path had rc=0
  CONSULT_GEMINI=0
  case $kind in consult | gemini) ;; *) echo "ERROR: consult_admit: unknown kind: $kind" >&2; return 2 ;; esac
  case ${BASH_SOURCE[0]} in */*) d=${BASH_SOURCE[0]%/*} ;; *) d=. ;; esac
  d=$(cd -P -- "$d" 2> /dev/null && pwd -P) || d=""
  if [[ -z $d || ! -O $d || ! -f $d/director.sh || -L $d/director.sh || ! -r $d/director.sh || ! -O $d/director.sh ]]; then
    echo "ERROR: lib/director.sh is missing, unreadable, a symlink or not yours" >&2
    return 2
  fi
  # shellcheck source=director.sh
  . "$d/director.sh" || return 2
  # Exact names: an unreadable ancestor leaves a reason in DIRECTOR_MARK and refuses nothing; the depth limit refuses,
  # since the ancestors above it, which may hold a mark, go unread.
  director_marked AGENT_CONSULT AGENT_WRITER || true
  case $DIRECTOR_MARK in
    AGENT_CONSULT) echo "ERROR: a consult or review leg starts nothing (AGENT_CONSULT)" >&2; return 2 ;;
    AGENT_WRITER) echo "ERROR: a writer starts nothing (AGENT_WRITER)" >&2; return 2 ;;
    "$DIRECTOR_TOO_DEEP") echo "ERROR: the command's ancestry cannot be read ($DIRECTOR_TOO_DEEP)" >&2; return 2 ;;
  esac
  if [[ $kind == consult ]]; then
    director_marked GEMINI_WORKER && [[ $DIRECTOR_MARK == GEMINI_WORKER ]] || return 0
  else
    director_marked CREW_WORKER GEMINI_WORKER && [[ $DIRECTOR_MARK == CREW_WORKER || $DIRECTOR_MARK == GEMINI_WORKER ]] || return 0
  fi
  had=${PATH+1} path=${PATH-}
  PATH=/usr/bin:/bin
  director_may_start "$kind" || rc=$?
  if [[ -n $had ]]; then PATH=$path; else unset PATH; fi
  ((rc == 0)) || { echo "ERROR: $DIRECTOR_WHY" >&2; return 2; }
  # Looked up on its own: a Gemini worker carries CREW_WORKER too, which the lookup above may have named.
  director_marked GEMINI_WORKER && [[ $DIRECTOR_MARK == GEMINI_WORKER ]] || return 0
  director_home || { echo "ERROR: $DIRECTOR_WHY" >&2; return 2; }
  director_unshim "$d/../skills/gemini/shims" || { echo "ERROR: PATH holds no absolute dir" >&2; return 2; }
  unset GEMINI_API_KEY
  CONSULT_GEMINI=1
  return 0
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

# Refuses model $1 (exit 2) on a Codex CLI ($2, default codex on PATH) below its floor, where the CLI's 400 reads like
# an entitlement problem ("not supported when using Codex with a ChatGPT account"). An unreadable version or a sort
# without -V lets the call through; a prerelease compares as its release, as Codex's own catalog request does. 6.3
# Astra's floor is the help center's 0.177.1 for ChatGPT sign-in, not the catalog's 0.177.0. No line names an update
# command: updating is the owner's call.
consult_codex_floor() {
  local floor="" older="" v oldest=""
  case $1 in
    gpt-6.3-astra) floor=0.177.1 older="gpt-6.2-astra (CLI >= 0.166.0; below that, gpt-6-astra)" ;;
    gpt-6.2-astra) floor=0.166.0 older=gpt-6-astra ;;
    gpt-6.2-sol) floor=0.166.0 older="gpt-6.1-sol (CLI >= 0.159.1; below that, gpt-6-astra)" ;;
    gpt-6.1-sol) floor=0.159.1 older=gpt-6-astra ;;
  esac
  v=$("${2:-codex}" --version 2> /dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true)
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

# Exports CODEX_HOME as codex-usage roster account $1's home ("best": the one with headroom); an empty $1 leaves the
# environment alone. A fallback pick (nothing usable, this one frees up first) still runs, with a warning: the caller
# asked for whatever is best and the alternative is no run at all. codex-usage's stderr is the caller's: only it says
# why a name does not resolve.
consult_codex_home() {
  local h rc=0
  [[ -n ${1:-} ]] || return 0
  if ! command -v codex-usage > /dev/null 2>&1; then
    echo "ERROR: CODEX_ACCOUNT=$1 needs codex-usage on PATH" >&2
    exit 2
  fi
  h=$(codex-usage home "$1") || rc=$?
  if ((rc != 0)) && [[ -z $h || ! -d $h ]]; then
    echo "ERROR: cannot resolve CODEX_ACCOUNT=$1 (try: codex-usage list)" >&2
    exit 2
  fi
  ((rc == 0)) || echo "WARNING: no Codex account has headroom right now; using the one that frees up first" >&2
  CODEX_HOME=$(cd -P -- "$h" 2> /dev/null && pwd -P) || { echo "ERROR: CODEX_HOME is not a directory: $h" >&2; exit 2; }
  export CODEX_HOME
}

# Sets ACCOUNT_KEY to the claude-usage key account $1 resolves to for model $2, and CLAUDE_CMD to the command that runs
# claude on exactly that key ("=" pins it: no name matching, no selector words). Without claude-usage: an empty key and
# a plain claude on the caller's environment, refused unless $1 is best; $3 non-empty says the caller chose $1.
# shellcheck disable=SC2034 # ACCOUNT_KEY and CLAUDE_CMD are read by the sourcing scripts
consult_claude_account() {
  local rc=0
  ACCOUNT_KEY=""
  CLAUDE_CMD=(claude)
  if command -v claude-usage > /dev/null 2>&1; then
    # The model decides which bucket binds: Fable work needs Fable headroom. Its stderr says why a name does not resolve.
    ACCOUNT_KEY=$(CLAUDE_USAGE_MODEL="$2" claude-usage resolve "$1") || rc=$?
    if [[ -z $ACCOUNT_KEY && $1 != best ]]; then
      # "other" lands here too: falling back to the caller's own account would defeat it.
      echo "ERROR: cannot resolve CLAUDE_ACCOUNT=$1 (try: claude-usage list)" >&2
      exit 2
    elif [[ -z $ACCOUNT_KEY ]]; then
      # Through claude-usage, so stray credentials in this env cannot pick the account.
      echo "NOTE: claude-usage found no best account; using the ~/.claude login" >&2
      ACCOUNT_KEY=main
    elif ((rc != 0)); then
      echo "WARNING: no Claude account has headroom right now; using the one that frees up first" >&2
    fi
    CLAUDE_CMD=(claude-usage run "=$ACCOUNT_KEY")
  elif [[ $1 != best ]]; then
    echo "ERROR: CLAUDE_ACCOUNT=$1 needs claude-usage on PATH" >&2
    exit 2
  elif [[ -n ${3:-} ]]; then
    echo "NOTE: claude-usage is not on PATH; using the ~/.claude login" >&2
  fi
}

# Sets RESUME_DIR to dir $1 when it is shaped and placed as a run's dir, else exits 2: a resume trusts that dir's records
# and writes its turns there.
consult_resume_dir() {
  local d=$1 what=$2 r k ok="" l
  shift
  consult_no_newline "$d"
  while [[ $d == ?*/ ]]; do d=${d%/}; done
  r=0; consult_root || r=$?
  ((r != 2)) || exit 2
  if ((r == 0)) && [[ -d $d && ! -L $d ]] && d=$(cd -P -- "$d" 2> /dev/null && pwd -P) && [[ ${d%/*} == "$CONSULT_ROOT" ]]; then
    for k in "$@"; do [[ ${d##*/} =~ ^$k-[A-Za-z0-9]{8}$ ]] && ok=1; done
  fi
  if [[ -n $ok ]] && consult_private "$d" && l=$(find "$d" -mindepth 1 -type l 2> /dev/null) && [[ -z $l ]]; then
    RESUME_DIR=$d
    return 0
  fi
  echo "ERROR: not a $what consult dir (a real dir of yours, mode 700, right under ~/.cache/consult, with no link in it): $1" >&2
  exit 2
}

# Refuses (exit 2) a path holding a newline: a command substitution strips one that ends a path, so a check and the
# step after it could name different dirs.
consult_no_newline() {
  [[ $1 != *$'\n'* ]] || { echo "ERROR: a path holding a newline is refused: ${1//$'\n'/\\n}" >&2; exit 2; }
}

# Refuses (exit 2) a Codex run in dir $1 when a .codex entry sits in it, in a dir above it up to its work tree's top, or
# at the root of the clone the tree belongs to: Codex layers a project's .codex/config.toml from those places, and
# repository content must not configure the CLI. The owner's own ~/.codex is not project content. Sets CODEX_TREE to
# the physical dir it checked, the one the caller launches in.
consult_codex_tree() {
  local d top common p
  consult_no_newline "$1"
  # the trailing "." keeps a newline that ends the name, which the capture would strip, for the refusal to see
  d=$(cd -P -- "$1" 2> /dev/null && pwd -P && echo .) || { echo "ERROR: not a directory: $1" >&2; exit 2; }
  d=${d%.} && d=${d%$'\n'}
  consult_no_newline "$d"
  top=$(git -C "$d" rev-parse --show-toplevel 2> /dev/null) || top=$d
  [[ $d == "$top" || $d == "$top"/* ]] || top=$d
  common=$(git -C "$d" rev-parse --path-format=absolute --git-common-dir 2> /dev/null) || common=""
  consult_no_newline "$top$common"
  CODEX_TREE=$d
  p=$d
  while :; do
    if [[ -e $p/.codex || -L $p/.codex ]] && ! [[ $p/.codex -ef ${HOME%/}/.codex ]]; then
      echo "ERROR: $p holds a .codex entry, which would configure Codex from the repository: refusing" >&2
      exit 2
    fi
    [[ $p == "$top" || -z $p || $p == / ]] && break
    p=${p%/*}
  done
  [[ $common == */.git ]] || return 0
  p=${common%/.git}
  if [[ -e $p/.codex || -L $p/.codex ]] && ! [[ $p/.codex -ef ${HOME%/}/.codex ]]; then
    echo "ERROR: $p, the clone's root, holds a .codex entry, which would configure Codex from the repository: refusing" >&2
    exit 2
  fi
}

# Keeps only PATH's absolute entries: a relative one resolves from the current dir, so after a cd into a recorded tree
# it could run that tree's codex, or the node its launcher asks env for.
consult_abs_path() {
  local e out="" IFS=:
  local -a parts
  read -r -a parts <<< "${PATH:-}"
  for e in ${parts[@]+"${parts[@]}"}; do [[ $e == /* ]] && out="${out:+$out:}$e"; done
  [[ -n $out ]] || { echo "ERROR: PATH holds no absolute dir" >&2; exit 2; }
  PATH=$out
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
