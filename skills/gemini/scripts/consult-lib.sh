# shellcheck shell=bash
# The consult scripts' shared steps, sourced by run-gemini.sh, resume-gemini.sh and fetch-gemini.sh once they set
# GC_SKILL, the skill's physical dir, with builtins alone; the review leg's leg-lib.sh sources it for gc_effort and
# gc_admit. Bash 3.2 syntax: a key-mode consult runs on stock macOS too.

# Called before any external command: a relative PATH entry would let the caller's cwd supply what the scripts and the
# engines' launchers run, and an empty PATH makes bash look commands up in the cwd. For the same reason the scripts name
# /bin/bash: env would look the interpreter up on that PATH before this runs.
gc_path() {
  local e abs=""
  local -a parts=()
  IFS=: read -r -a parts <<< "${PATH:-}"
  for e in ${parts[@]+"${parts[@]}"}; do [[ $e == /* ]] && abs="${abs:+$abs:}$e"; done
  [[ -n $abs ]] || { echo "ERROR: PATH holds no absolute dir" >&2; exit 2; }
  PATH="$abs"
}

# Sources lib/consult.sh and admits the caller for kind $1 (consult_admit), or exits 2. Called before any argument check,
# so a refused caller gets its refusal whatever it passed. lib/ is found from this file's physical dir with builtins:
# the review leg sets no GC_SKILL. A scripts dir copied out of the clone would reach whatever
# sits three levels up, so only a regular file of this user's is sourced.
gc_admit() {
  local l
  case ${BASH_SOURCE[0]} in */*) l=${BASH_SOURCE[0]%/*} ;; *) l=. ;; esac
  l=$(cd -P -- "$l/../../../lib" 2> /dev/null && pwd -P) || l=""
  if [[ -z $l || ! -O $l || ! -f $l/consult.sh || -L $l/consult.sh || ! -r $l/consult.sh || ! -O $l/consult.sh ]]; then
    echo "ERROR: lib/consult.sh is missing, unreadable, a symlink or not yours: these scripts run from a clone of the repository" >&2
    exit 2
  fi
  # shellcheck source=SCRIPTDIR/../../../lib/consult.sh
  . "$l/consult.sh" || exit 2
  consult_admit "$1" || exit 2
}

# Exits 2 unless model $1 (empty: either engine's default, gemini-4-carbon) takes effort $2. Every model takes low,
# medium and high; Google gives xhigh to these two alone, which the API and agy name alike. engines/api.ts holds the
# same rule for the engines.
gc_effort() {
  case "$2" in
    low | medium | high) return 0 ;;
    xhigh) case "$1" in gemini-4-neon | gemini-4-hydrogen) return 0 ;; esac ;;
  esac
  echo "ERROR: the effort must be low, medium or high, or xhigh on gemini-4-neon or gemini-4-hydrogen; got $2 on ${1:-gemini-4-carbon}" >&2
  exit 2
}

# Prints default $1 (<group>.<role>.<model|effort>) from the repository's lib/models.json; called after gc_path. The lib
# entry must not be a link before cd -P resolves it, the dir and its models.sh must be yours, and models.sh a regular,
# readable, executable file. A refusal is one ERROR: line and status 2.
gc_default() {
  local d="$GC_SKILL/../../lib" r
  if [[ ! -L $d ]] && d=$(cd -P -- "$d" 2> /dev/null && pwd -P) && r="$d/models.sh" &&
    [[ -O $d && -f $r && ! -L $r && -r $r && -x $r && -O $r ]]; then
    "$r" "$1"
    return
  fi
  echo "ERROR: lib/models.sh is missing, a symlink, not executable or not yours: pass the effort explicitly" >&2
  return 2
}

# By identity, so a link or a hard link to the key file or the login is refused too; $2, if given, is the error line.
gc_secret() {
  local h l
  for h in "$(getent passwd "$UID" 2> /dev/null | cut -d: -f6)" "${HOME:-}"; do
    [[ -n "$h" ]] || continue
    if [[ "$1" -ef "$h/.config/gemini/.env" ]]; then
      echo "${2:-ERROR: refusing the key file as a prompt: never send a secret to Gemini}" >&2
      exit 2
    fi
    # agy has renamed its login between versions, so every name it may be under counts.
    for l in "$h/.gemini-accounts/sub/.gemini/antigravity-cli/"*oauth-token*; do
      [[ "$1" -ef "$l" ]] || continue
      echo "${2:-ERROR: refusing the subscription login as a prompt: never send a secret to Gemini}" >&2
      exit 2
    done
  done
}

# Prompt $1 on fd 3, checked by path and again as opened, so a swap after the open changes nothing; the caller copies
# it from there before any turn file exists, then closes it.
gc_open() {
  gc_secret "$1"
  # Checked by path first: opening a FIFO would block.
  [[ -f "$1" ]] && { exec 3< "$1"; } 2> /dev/null || { echo "ERROR: prompt file not found: $1" >&2; exit 2; }
  gc_secret /dev/fd/3
  [[ -f /dev/fd/3 ]] || { echo "ERROR: prompt file not found: $1" >&2; exit 2; }
}

# GC_ENV: the only values the agy engine receives; its WORKER_PATH is the PATH gc_path left. GC_ENV_BIN is env, found there.
gc_env() {
  local user
  GC_ENV_BIN=$(command -v env) || { echo "ERROR: env is not on PATH" >&2; exit 2; }
  user="${USER:-$(id -un)}"
  GC_ENV=(WORKER_PATH="$PATH" WORKER_USER="$user" WORKER_LOGNAME="${LOGNAME:-$user}" WORKER_SHELL="${SHELL:-/bin/bash}"
    WORKER_LANG="${LANG:-C.UTF-8}" WORKER_TMPDIR="${TMPDIR:-/tmp}")
}

# GC_AUTH: the agy engine's answer, resolved once for the whole call. No login, or any refusal, stops the call; nothing
# here falls back to the key.
gc_auth() {
  local agy="$GC_SKILL/engines/agy" out rc=0 why
  if [[ -L "$GC_SKILL/engines" || -L "$agy" || ! -f "$agy" || ! -x "$agy" ]]; then
    echo "ERROR: the engine must be a regular executable file in a real directory: $agy" >&2
    exit 2
  fi
  out=$("$GC_ENV_BIN" -i "${GC_ENV[@]}" "$agy" auth < /dev/null 2> /dev/null) || rc=$?
  case "$rc:$out" in
    0:subscription | 0:key) GC_AUTH="$out" ;;
    "3:note login") echo "ERROR: no subscription login: the owner signs in with gemini-usage login" >&2; exit 2 ;;
    *)
      why=$(grep -m 1 '^ERROR: ' <<< "$out") || why="ERROR: the agy engine resolved no auth"
      echo "$why" >&2
      exit 2
      ;;
  esac
}

# GC_ENGINE and GC_NAME, the trailer's ENGINE: in key mode engines/api, once ~/.agents/gemini-engine holds api; on the
# subscription engines/agy, which gc_auth checked, on Linux only and with that file unread.
gc_engine() {
  local conf="${HOME:-}/.agents/gemini-engine"
  if [[ $GC_AUTH == subscription ]]; then
    [[ $(uname -s) == Linux ]] || { echo "ERROR: a consult on the subscription runs on Linux only" >&2; exit 2; }
    GC_ENGINE="$GC_SKILL/engines/agy" GC_NAME=agy
    return 0
  fi
  [[ -e "$conf" || -L "$conf" ]] || { echo "ERROR: no engine configured" >&2; exit 2; }
  gc_secret "$conf" "ERROR: refusing $conf: it is the key file or the subscription login"
  [[ -f "$conf" && ! -L "$conf" && "$(head -c 64 "$conf" 2> /dev/null)" == api ]] ||
    { echo "ERROR: $conf must be a regular file, not a link, holding exactly: api" >&2; exit 2; }
  GC_NAME=api
  gc_api
}

# GC_ENGINE: engines/api, refused unless a regular executable file in a real directory.
gc_api() {
  GC_ENGINE="$GC_SKILL/engines/api"
  if [[ -L "$GC_SKILL/engines" || -L "$GC_ENGINE" || ! -f "$GC_ENGINE" || ! -x "$GC_ENGINE" ]]; then
    echo "ERROR: the engine must be a regular executable file in a real directory: $GC_ENGINE" >&2
    exit 2
  fi
}

# GC_RECORDED: the auth consult dir $1 ran on; a dir that records none ran on the key.
# shellcheck disable=SC2034 # read by the sourcing scripts
gc_recorded() {
  local f="$1/auth"
  GC_RECORDED=key
  [[ -e "$f" || -L "$f" ]] || return 0
  [[ -f "$f" && ! -L "$f" && "$(head -c 64 "$f" 2> /dev/null)" == subscription ]] ||
    { echo "ERROR: $f must be a regular file holding subscription" >&2; exit 2; }
  GC_RECORDED=subscription
}

# Turn $2 of consult dir $1 on GC_ENGINE. The agy engine runs under env -i, so only GC_ENV reaches its launcher.
gc_turn() {
  if [[ $GC_NAME == agy ]]; then
    "$GC_ENV_BIN" -i "${GC_ENV[@]}" "$GC_ENGINE" consult "$1" "$2" subscription < /dev/null
  else
    "$GC_ENGINE" "$1" "$2" submit < /dev/null
  fi
}

# GC_RC, the exit for what turn $2 of consult dir $1 left, with its report on stderr: answered (response $3) 0, ended
# (file $4) 1, pending (id file $5) 3, else no outcome, reported as $7, 1. All but an answer end with log $6's tail.
# shellcheck disable=SC2034 # read by the sourcing scripts
gc_outcome() {
  local word=""
  if [[ -e "$3" ]]; then
    grep '^OK: ' "$6" 2> /dev/null | tail -n 1 >&2 || true
    GC_RC=0
  elif [[ -e "$4" ]]; then
    [[ -f "$4" ]] && word="$(head -c 64 "$4" | tr -cd 'a-z_-')"
    echo "ENDED: turn $2: ${word:-unknown}" >&2
    tail -n 20 "$6" >&2 2> /dev/null || true
    GC_RC=1
  elif [[ -e "$5" ]]; then
    echo "PENDING: run fetch-gemini.sh $1" >&2
    echo "The answer is not collected yet; sending the prompt again would be billed twice." >&2
    tail -n 20 "$6" >&2 2> /dev/null || true
    GC_RC=3
  else
    echo "$7" >&2
    tail -n 20 "$6" >&2 2> /dev/null || true
    GC_RC=1
  fi
}
