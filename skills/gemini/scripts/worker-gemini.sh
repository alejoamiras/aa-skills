#!/usr/bin/env bash
# worker-gemini — a live Gemini worker on the Antigravity CLI (agy) for a director started without permission checks
# (Claude Code --dangerously-skip-permissions, Codex --dangerously-bypass-approvals-and-sandbox, or a Gemini worker
# whose grant names gemini). Each worker is one pump (engines/agy) in its own session on a private tmux server; the pump
# alone reads the key file (key mode) or the subscription login (to hide its pieces), owns agy and writes the worker's
# log, which every command here reads. On the subscription agy runs with the subscription home as HOME; under a Gemini
# worker this script takes back the home above it (director_home).
#
#   worker-gemini.sh start <worktree> [--name <slug>] [--model <id>] [--effort low|medium|high] [--cap <tokens>]
#       [--may-start <kinds>]
#       (the model and effort default to gemini.worker.* in lib/models.json; --may-start lets the worker start the kinds
#       listed, from gemini, writer-codex, writer-claude and consult, or all four, within the caller's own grant)
#       exit 0 ready, printing GEMINI_WORKER, GEMINI_WORKER_LOG and GEMINI_WORKER_ATTACH · 2 refused or busy, nothing
#       started · 4 the pump or agy died first, or neither was ready within 30 s (removed, its last log lines shown)
#   worker-gemini.sh send <slug> <file>
#       exit 0 queued · 1 the worker is gone · 2 usage, another director's worker, the key file or the login, 20
#       messages already queued, or busy
#   worker-gemini.sh wait <slug> <seen> [--timeout <s>]
#       every turn after <seen>; exit 0 new turns · 1 gone, once its session has closed or the timeout passes · 3
#       nothing new: busy at the timeout (wait again, never resend) or idle with an empty queue · 2 usage, another
#       director's worker, or busy
#   worker-gemini.sh stop <slug> [--force]
#       exit 0 stopped or already gone · 1 something agy started outlived KILL · 2 usage, refused or busy. It scans afresh by
#       the marker, not from the pids of a log's left line (the pump's last scan), so a process that cleared its
#       environment after its marked leader died can outlive both
#   worker-gemini.sh tui [models | --conversation <uuid>]
#       the owner's own terminal only: the pinned agy, interactive, without the permission flag, in the home the
#       worker uses (the subscription home, or in key mode the default one)
#   worker-gemini.sh signin
#       the owner's own terminal only: the pinned agy in the subscription home, made if absent, to sign in there
#
# List workers with: tmux -L gemini-worker ls (GEMINI_WORKER_TMUX_SOCKET names another server). Linux only. The
# guards here prevent accidents; a worker is a same-user process and could bypass every one of them. start and stop
# hold locks on the worker's name and its worktree until they exit, send the name's, and wait the name's while it binds
# to the worker, so each acts on the worker its checks read, never on one that took the name in between, and no start
# in a worktree overlaps a stop's sweep there; a lock held 10 s is busy, exit 2. A director is its pid and its start
# time, so a pid reused by another process is someone else.

set -uo pipefail
unset CDPATH
# EPOCHREALTIME must use a point: the pump ignores inbox names with a comma.
export LC_ALL=C

gw_die() {
  local rc="$1"
  shift
  printf 'worker-gemini: %s\n' "$*" >&2
  exit "$rc"
}

case "${BASH_SOURCE[0]}" in */*) HERE="${BASH_SOURCE[0]%/*}" ;; *) HERE=. ;; esac
HERE="$(cd -P -- "${HERE}" && pwd -P)" || exit 2
# Relative entries would let a worktree supply the binaries, so they go, with builtins, before anything is run. So does
# this repository's shims dir, which leads a Gemini worker's PATH: the pump puts it back first for a nested worker.
IFS=: read -r -a GW_PARTS <<< "${PATH:-}"
CLEAN_PATH=""
for GW_E in ${GW_PARTS[@]+"${GW_PARTS[@]}"}; do
  [[ ${GW_E} == /* && ! ${GW_E} -ef ${HERE}/../shims ]] && CLEAN_PATH+="${CLEAN_PATH:+:}${GW_E}"
done
# An empty PATH makes bash look commands up in the working dir.
[[ -n ${CLEAN_PATH} ]] || gw_die 2 "PATH holds no absolute dir"
export PATH="${CLEAN_PATH}"
[[ $(uname -s) == Linux ]] || gw_die 2 "Linux only"
[[ -n ${HOME:-} ]] || gw_die 2 "HOME is not set"
# shellcheck source=SCRIPTDIR/../../../lib/director.sh
. "${HERE}/../../../lib/director.sh" || exit 2
# shellcheck source=SCRIPTDIR/../../../lib/agy-repo.sh
. "${HERE}/../../../lib/agy-repo.sh" || exit 2
# shellcheck source=SCRIPTDIR/../../../lib/sweep.sh
. "${HERE}/../../../lib/sweep.sh" || exit 2
SKILL="$(cd "${HERE}/.." && pwd -P)" || exit 2
ENGINE="${SKILL}/engines/agy"
SOCK="${GEMINI_WORKER_TMUX_SOCKET:-gemini-worker}"
director_home || gw_die 2 "${DIRECTOR_WHY}"
STATE_ROOT="${HOME}/.cache/gemini-worker"
ENV_BIN=$(command -v env) || gw_die 2 "env not found"
TMUX_BIN=$(command -v tmux) || gw_die 2 "tmux not found"
for GW_E in jq flock sha256sum; do command -v "${GW_E}" > /dev/null || gw_die 2 "${GW_E} not found"; done
# The pump's own rule: anything else in the inbox, a sender's temp file included, is not a message.
INBOX_NAME='^[0-9]+\.[0-9]{6}-([0-9]+|owner)$'
QUEUE_MAX=20
MESSAGE_MAX=262144
STRIP=(tr -d '\000-\010\013-\037\177')

# Every unseen turn from a worker's log, as NUL-ended records: "<turns> <idle|busy> <total> <cap|none> <gone 0|1>",
# then per turn its line, its paths and its answer (or, for an unread answer, the 20 log lines before it), then the
# gone line if any. Busy: a dispatched message after the last turn line (an in line cut to fit holds one, since only a
# message's text makes it that long), or an agy step after it whose index is missing or above every index logged before
# that line. NULs are dropped, since they would end a record; newlines in the turn and gone lines become spaces, so
# worker text cannot forge either.
GW_WAIT_JQ='
[inputs] as $raw
| [$raw[] | (try fromjson catch null) | if type == "object" then . else {} end] as $e
| [range($e | length) | select($e[.].src == "gw" and $e[.].type == "turn")] as $ti
| ([range($e | length) | select($e[.].src == "gw" and $e[.].type == "ready")] | first) as $ri
| ([$e[] | select(.src == "gw" and .type == "gone")] | last) as $gone
| (if ($ti | length) > 0 then $ti[-1] else ($ri // -1) end) as $after
| def steps: .[] | select(.src == "agy" and (.ev | type) == "object" and .ev.event == "step_update") | .ev.step_update | objects;
  (if ($ti | length) > 0 then [$e[:$ti[-1]] | steps | .step_index | numbers] | max // -1 else -1 end) as $settled
| ([$e[($after + 1):][] | select(.src == "in" and (.text != null or .cut == true))] | length > 0
    or ([$e[($after + 1):] | steps | select((.step_index | type) != "number" or .step_index > $settled)] | length > 0)) as $busy
| (if ($ti | length) > 0 then $e[$ti[-1]] elif $ri != null then $e[$ri] else {} end) as $last
| ("\($ti | length) \(if $busy then "busy" else "idle" end) \($last.total // 0) \($last.cap // "none") \(if $gone then 1 else 0 end)",
  ($ti[$seen:][] as $i | $e[$i] as $t
    | ("turn \($t.n): from=\($t.from) status=\($t.status) tokens=\($t.tokens // "?") tools=\($t.tools) tool_errors=\($t.tool_errors) stderr=\($t.stderr) changed=\($t.changed // "unknown") head=\($t.head) gitconfig=\($t.gitconfig)" | gsub("[\r\n]+"; " ")),
      ([($t.paths // [])[:20][] | tostring] | join("\n")),
      (if $t.answer == null then $raw[([$i - 20, 0] | max):$i] | join("\n") else $t.answer | tostring end)),
  (if $gone then "gone: \($gone.reason | tostring | gsub("[\r\n]+"; " "))\nNEXT: \($gone.next | tostring | gsub("[\r\n]+"; " "))" else empty end))
| split("\u0000") | join("")'

# A bare environment: a server this starts would otherwise keep the director's variables as its global environment,
# and the lock descriptors, holding the locks for as long as it runs.
gw_tmux() {
  "${ENV_BIN}" -i PATH="${CLEAN_PATH}" ${TMUX_TMPDIR:+TMUX_TMPDIR="${TMUX_TMPDIR}"} "${TMUX_BIN}" -L "${SOCK}" -f /dev/null "$@" 8>&- 9>&-
}

# Lock $2 on descriptor $1: 8 a name, 9 a worktree. Every caller takes the name lock before the worktree lock, so no
# waits can form a cycle.
gw_lock() {
  local d="${STATE_ROOT}/.locks"
  gw_root
  { mkdir -m 700 -- "${d}" 2> /dev/null || [[ -d ${d} ]]; } && [[ ! -L ${d} && -O ${d} ]] || gw_die 2 "${d} must be a real dir of this user"
  case $1 in
    8) exec 8>> "${d}/$2" ;;
    9) exec 9>> "${d}/$2" ;;
  esac || gw_die 2 "cannot open the lock $2"
  flock -w 10 "$1" || gw_die 2 "busy: another start, send, wait or stop holds the lock $2"
}

# A dot, which no name holds, keeps the two kinds of lock apart.
gw_lock_wt() {
  [[ -z $1 ]] || gw_lock 9 "wt.$(printf '%s' "$1" | sha256sum | head -c 32)"
}

# No dot: tmux turns one in a session name into "_", and a moved-aside state dir is "<slug>.<stamp>".
gw_valid_slug() { [[ $1 =~ ^[a-z0-9][a-z0-9_-]{0,63}$ ]]; }

# Start's director: the nearest harness ancestor, Claude Code, Codex or agy, with every harness above it started without
# permission checks; start runs in its director's foreground. Nothing below a consult or a writer starts a Gemini
# worker, and a worker starts one only when its grant names gemini (director_may_start).
gw_director() {
  director_may_start gemini || gw_die 2 "${DIRECTOR_WHY}"
  gw_nearest start
  ((DIRECTOR_RANK == 3)) ||
    gw_die 2 "a Gemini worker runs everything-allowed: start it only from a session started without permission checks (Claude Code --dangerously-skip-permissions, Codex --dangerously-bypass-approvals-and-sandbox)"
}

# The nearest harness ancestor is the director; under Claude Code, CLAUDE_PID must name it, so a stale or borrowed one
# fails. Sets the DIRECTOR_* results.
gw_nearest() {
  if ! director_find; then
    [[ -z ${CLAUDE_PID:-} ]] || gw_die 2 "CLAUDE_PID ${CLAUDE_PID} could not be verified as an ancestor of this command (${DIRECTOR_WHY}): run $1 in its director's foreground"
    gw_die 2 "no live director above this command (${DIRECTOR_WHY}): run $1 in its director's foreground"
  fi
  [[ ${DIRECTOR_KIND} != claude || ${DIRECTOR_PID} == "${CLAUDE_PID:-}" ]] ||
    gw_die 2 "CLAUDE_PID ${CLAUDE_PID:-} is not an ancestor of this command, or another harness is nearer: run $1 in its director's foreground"
}

# Prints the director the caller claims, as <pid>:<start>, which an owner record must name: a Codex session or a Gemini
# worker's agy when the nearest harness is one, else CLAUDE_PID, which their commands may inherit from a Claude Code
# session above; empty when that process is gone.
gw_me() {
  if director_find && [[ ${DIRECTOR_KIND} == codex || ${DIRECTOR_KIND} == agy ]]; then
    printf '%s:%s' "${DIRECTOR_PID}" "${DIRECTOR_START}"
  elif [[ ${CLAUDE_PID:-} =~ ^[1-9][0-9]*$ ]] && director_stat "${CLAUDE_PID}"; then
    printf '%s:%s' "${CLAUDE_PID}" "${DS_START}"
  fi
}

# GW_UNDER: 1 under a worker, which director_may_steer admitted, with DIRECTOR_MARK naming its marker.
gw_under() {
  GW_UNDER=0
  director_is_worker && GW_UNDER=1
  return 0
}

# Under a worker only a worker recorded as its own, owner $2, is steered: one killed before its ready line has none.
gw_worker_owns() {
  ((!GW_UNDER)) || [[ -n $2 ]] ||
    gw_die 2 "gemini-$1 records no director, and under a worker (${DIRECTOR_MARK}) only that worker's own are steered"
}

# The last gw line of type $2 in log $1, as compact JSON; a line that does not parse is skipped.
gw_last() {
  [[ -f $1 ]] || return 0
  jq -cR --arg t "$2" 'fromjson? | objects | select(.src == "gw" and .type == $t)' "$1" 2> /dev/null | tail -n 1
}

gw_turns() {
  [[ -f $1 ]] || { echo 0; return; }
  jq -R 'fromjson? | objects | select(.src == "gw" and .type == "turn") | 1' "$1" 2> /dev/null | wc -l
}

gw_queued() {
  local f n=0
  for f in "$1"/inbox/*; do
    # Regular files only: the pump dispatches nothing else, and skips an entry it could not remove.
    [[ ${f##*/} =~ ${INBOX_NAME} && -f ${f} && ! -L ${f} ]] && n=$((n + 1))
  done
  echo "${n}"
}

gw_print_gone() {
  jq -r '"gone: \(.reason | tostring | gsub("[\r\n]+"; " "))\nNEXT: \(.next | tostring | gsub("[\r\n]+"; " "))" + (if (.dropped | length) > 0 then "\ndropped: \(.dropped | length) queued message(s)" else "" end)' <<< "$1" | "${STRIP[@]}"
}

# Prints why <slug> is gone and succeeds; fails while its pump runs. The session is checked before the log is read,
# because the pump writes its gone line before it exits.
gw_gone() {
  local alive=0 line
  gw_tmux has-session -t "=gemini-$1" 2> /dev/null && alive=1
  line=$(gw_last "${STATE_ROOT}/$1/log.ndjson" gone)
  if [[ -n ${line} ]]; then
    gw_print_gone "${line}"
    return 0
  fi
  ((alive)) && return 1
  echo "gone: the pump died without a record: run stop"
}

# The director that started <slug>, as <pid>:<start>: its session's tags while it lives, else the log's ready line;
# empty if neither.
gw_owner() {
  local o
  o=$(gw_tmux display -p -t "=gemini-$1:" '#{@gemini_owner}:#{@gemini_owner_start}' 2> /dev/null)
  gw_owner_or "${o}" "${STATE_ROOT}/$1/log.ndjson"
}

# Prints tags $1 when they name both, else the ready line's director in log $2; a pid tag alone stands for that line
# only when the line names the same pid.
gw_owner_or() {
  local r
  if [[ $1 =~ ^[0-9]+:[0-9]+$ ]]; then
    printf '%s' "$1"
    return
  fi
  r=$(gw_last "$2" ready | jq -j 'select(.director.pid) | "\(.director.pid):\(.director.start)"' 2> /dev/null)
  if [[ -z ${1%%:*} || ${r%%:*} == "${1%%:*}" ]]; then printf '%s' "${r}"; else printf '%s' "$1"; fi
}

# agy's pid, session, start time and marker from log $1's ready line, else its spawned line.
gw_ident() {
  local line
  line=$(gw_last "$1" ready)
  [[ -n ${line} ]] || line=$(gw_last "$1" spawned)
  gw_ident_of "${line}"
}

# The same, from log line $1.
gw_ident_of() {
  [[ -n $1 ]] || return 1
  read -r GW_PID GW_SID GW_START GW_MARKER < <(jq -r '[.pid, .sid, .start, .marker] | map(tostring) | join(" ")' <<< "$1")
  [[ ${GW_PID} =~ ^[1-9][0-9]*$ && ${GW_SID} =~ ^[1-9][0-9]*$ && ${GW_START} =~ ^[0-9]+$ ]] && ((GW_SID > 1)) &&
    [[ ${GW_MARKER} =~ ^[a-z0-9_-]+\.[0-9a-f]{32}$ ]]
}

gw_check_engine() {
  if [[ -L ${SKILL}/engines || -L ${ENGINE} || ! -f ${ENGINE} || ! -x ${ENGINE} ]]; then
    gw_die 2 "the engine must be a regular executable file in a real directory: ${ENGINE}"
  fi
}

# The only values the pump receives from this environment; the launcher passes nothing else on.
gw_wenv() {
  local user="${USER:-$(id -un)}"
  GW_ENV=(WORKER_PATH="${CLEAN_PATH}" WORKER_USER="${user}" WORKER_LOGNAME="${LOGNAME:-${user}}"
    WORKER_SHELL="${SHELL:-/bin/bash}" WORKER_LANG="${LANG:-C.UTF-8}" WORKER_TMPDIR="${TMPDIR:-/tmp}")
}

# A linked worktree in agent-worktree's layout, not the caller's own, holding no hooks or MCP file that agy would run
# before any message. Sets GW_WT to its physical path.
gw_check_worktree() {
  local p top own why
  [[ -d $1 ]] || gw_die 2 "not a directory: $1"
  p=$(cd -- "$1" && pwd -P) || gw_die 2 "cannot enter $1"
  top=$(git -C "${p}" rev-parse --show-toplevel 2> /dev/null)
  [[ ${top} == "${p}" ]] || gw_die 2 "${p} is not the top dir of a git worktree"
  [[ $(git -C "${p}" rev-parse --path-format=absolute --git-dir) != "$(git -C "${p}" rev-parse --path-format=absolute --git-common-dir)" ]] ||
    gw_die 2 "${p} is not a linked worktree: make one with agent-worktree new <slug> --no-start"
  [[ ${p%/*} == */.claude/worktrees ]] || gw_die 2 "${p} is not under a .claude/worktrees/ dir: make one with agent-worktree new <slug> --no-start"
  for own in "${PWD}" "$(readlink "/proc/${DIRECTOR_PID}/cwd" 2> /dev/null)"; do
    [[ -n ${own} && $(git -C "${own}" rev-parse --show-toplevel 2> /dev/null) == "${p}" ]] &&
      gw_die 2 "${p} is this session's own worktree: give the worker another one"
  done
  why=$(agy_repo_runs_code "${p}") && gw_die 2 "${why}: review and remove it, or use another worktree"
  GW_WT="${p}"
}

# A dir another call made first is success; the check below still refuses a link or another user's dir.
gw_root() {
  mkdir -p -- "${STATE_ROOT%/*}" && { mkdir -m 700 -- "${STATE_ROOT}" 2> /dev/null || [[ -d ${STATE_ROOT} ]]; } ||
    gw_die 2 "cannot create ${STATE_ROOT}"
  [[ -d ${STATE_ROOT} && ! -L ${STATE_ROOT} && -O ${STATE_ROOT} ]] || gw_die 2 "${STATE_ROOT} must be a real dir of this user"
}

# ~/.cache/gemini-worker/<slug>, mode 700; a leftover from an earlier worker of that name moves aside, log and all.
gw_state_dir() {
  local state="${STATE_ROOT}/$1"
  gw_root
  if [[ -e ${state} || -L ${state} ]]; then
    # Moved aside, its log could no longer lead stop to what the earlier worker left running.
    if gw_ident "${state}/log.ndjson" && [[ -n $(sweep_targets GEMINI_WORKER_ID "${GW_PID}" "${GW_SID}" "${GW_START}" "${GW_MARKER}") ]]; then
      gw_die 2 "an earlier gemini-$1 left processes running: run stop $1 first"
    fi
    mv -T -- "${state}" "${state}.$(date -u +%Y%m%dT%H%M%S.%NZ)" || gw_die 2 "cannot move ${state} aside"
  fi
  mkdir -m 700 -- "${state}" || gw_die 2 "cannot create ${state}"
}

# Prints default $1 (<group>.<role>.<model|effort>) from lib/models.json, whose lib/ this script trusts as it trusts
# director.sh; a refusal is one line and exit 2.
gw_default() {
  local r="${HERE}/../../../lib/models.sh"
  [[ -f ${r} && -r ${r} && -x ${r} ]] || gw_die 2 "lib/models.sh is missing or not executable: pass --model and --effort"
  "${r}" "$1"
}

# --- start ----------------------------------------------------------------------------------------------------------
gw_start() {
  local wt="" slug="" model effort cap="" v grant="" granted=0
  while (($#)); do
    case "$1" in
      --name | --model | --effort | --cap | --may-start) (($# >= 2)) || gw_die 2 "$1 needs a value" ;;
    esac
    case "$1" in
      --name) slug="$2"; shift 2 ;;
      --may-start) grant="$2"; granted=1; shift 2 ;;
      --model) model="$2"; shift 2 ;;
      --effort) effort="$2"; shift 2 ;;
      --cap) cap="$2"; shift 2 ;;
      -*) gw_die 2 "unknown option: $1" ;;
      *) [[ -z ${wt} ]] || gw_die 2 "unexpected argument: $1"; wt="$1"; shift ;;
    esac
  done
  [[ -n ${wt} ]] ||
    gw_die 2 "usage: worker-gemini.sh start <worktree> [--name <slug>] [--model <id>] [--effort low|medium|high] [--cap <tokens>] [--may-start <kinds>]"
  gw_director
  if ((granted)); then
    director_may_grant "${grant}" "gemini writer-codex writer-claude consult" || gw_die 2 "--may-start: ${DIRECTOR_WHY}"
    grant=${DIRECTOR_GRANT}
  fi
  gw_check_worktree "${wt}"
  [[ -n ${slug} ]] || slug="${GW_WT##*/}"
  gw_valid_slug "${slug}" || gw_die 2 "invalid worker name: ${slug} (lowercase letters, digits, '-' and '_'; pass --name)"
  # Unset, not empty, takes the default: an explicit empty --model or --effort is a caller's mistake, refused below.
  model=${model-$(gw_default gemini.worker.model)} || exit 2
  effort=${effort-$(gw_default gemini.worker.effort)} || exit 2
  [[ ${model} =~ ^[a-z0-9][a-z0-9.-]*$ ]] || gw_die 2 "the model must match ^[a-z0-9][a-z0-9.-]*\$, got: ${model}"
  case "${effort}" in low | medium | high) ;; *) gw_die 2 "the effort must be low, medium or high, got: ${effort}" ;; esac
  if [[ -n ${cap} ]] && ! { [[ ${cap} =~ ^[1-9][0-9]{0,15}$ ]] && ((cap <= 9007199254740991)); }; then
    gw_die 2 "--cap must be a positive whole number of tokens, got: ${cap}"
  fi
  gw_check_engine
  gw_wenv
  # tmux splits command lists on an argument's trailing ';', even in argv.
  for v in "${GW_WT}" "${STATE_ROOT}/${slug}" "${model}" "${GW_ENV[@]}"; do
    [[ ${v} == *';' ]] && gw_die 2 "refusing an argument that ends in ';': ${v}"
  done
  # Until this command exits: a start of the same name or worktree waits here, then finds this worker.
  gw_lock 8 "${slug}"
  gw_lock_wt "${GW_WT}"
  gw_tmux has-session -t "=gemini-${slug}" 2> /dev/null && gw_die 2 "gemini-${slug} already exists (stop it, or pass --name)"
  gw_tmux list-sessions -F '#{@gemini_dir}' 2> /dev/null | grep -qxF -- "${GW_WT}" &&
    gw_die 2 "a live worker already runs in ${GW_WT}"
  gw_launch "${slug}" "${model}" "${effort}" "${cap:-0}" ${grant:+"${grant}"}
}

# Exit 2 with the pump's refusal if log $1 ends with one, once its session is removed.
gw_refused() {
  local line
  line=$(gw_last "$1" gone)
  [[ -n ${line} && $(jq -r .code <<< "${line}") == 2 ]] || return 0
  gw_kill_made "${@:2}"
  gw_print_gone "${line}" >&2
  exit 2
}

# Kills gemini-$1 only while it is session $2 holding launch token $3, the one this call made: a launcher without the lock
# may take the name, and on a server that emptied and restarted, the id too.
gw_kill_made() {
  gw_tmux if-shell -F -t "=gemini-$1:" "#{&&:#{==:#{session_id},$2},#{==:#{@gemini_launch},$3}}" "kill-session -t '=gemini-$1'" 2> /dev/null
}

# Kills gemini-$1 only while it is still session $2 with owner tags $3, checked and killed in one tmux command. With
# tags that are not digits, which tmux would read as format code, the id alone decides.
gw_kill_tagged() {
  local c="#{==:#{session_id},$2}"
  [[ $2 =~ ^\$[0-9]+$ ]] || return 0
  [[ $3 =~ ^[0-9]*:[0-9]*$ ]] && c="#{&&:${c},#{==:#{@gemini_owner}:#{@gemini_owner_start},$3}}"
  gw_tmux if-shell -F -t "=gemini-$1:" "${c}" "kill-session -t '=gemini-$1'" 2> /dev/null
}

# The pump in its own session, with grant $5 if any; exit 0 on its ready line, 2 on its refusal, 4 if it or agy dies
# first, 30 s pass, or the pump recorded another director than start checked (that pid reused in between).
gw_launch() {
  local slug="$1" state="${STATE_ROOT}/$1" log="${STATE_ROOT}/$1/log.ndjson" s="=gemini-$1" deadline=$((SECONDS + 30)) got id
  local token="$$.${EPOCHREALTIME}"
  local why="died at startup, could not be tagged, or was not ready within 30 s"
  gw_state_dir "${slug}"
  # Tagged by the command that makes it: an untagged worker must not survive, as stop could not tell whose it is. Its
  # removal goes by the name, the id this prints and the launch token, set first, so it never reaches another session.
  # Each tag names the new session (the pump tag, its one pane): new-session -d leaves an untargeted command on the
  # session whose pane's tty is the caller's, a parent worker's when a nested launcher runs in one. new-session -P
  # prints the id even when a later command in the list fails (tmux 3.4), so a failure here can still leave a session
  # for the removal below.
  id=$(gw_tmux new-session -d -P -F '#{session_id}' -s "gemini-${slug}" -c "${state}" -x 200 -y 50 -- \
    "${ENV_BIN}" -i "${GW_ENV[@]}" "${ENGINE}" "${state}" "${GW_WT}" "$2" "$3" "$4" "${DIRECTOR_PID}" ${5:+"$5"} \; \
    set-option -t "${s}:" @gemini_launch "${token}" \; set-option -t "${s}:" @gemini_owner "${DIRECTOR_PID}" \; \
    set-option -t "${s}:" @gemini_owner_start "${DIRECTOR_START}" \; set-option -t "${s}:" @gemini_dir "${GW_WT}" \; \
    set-option -p -t "${s}:" @gemini_pump 1 2> /dev/null) || deadline=0
  [[ ${id} =~ ^\$[0-9]+$ ]] || gw_die 4 "tmux could not start gemini-${slug}, and nothing was removed"
  while ((SECONDS < deadline)); do
    gw_refused "${log}" "${slug}" "${id}" "${token}"
    [[ -n $(gw_last "${log}" gone) ]] && break
    if [[ -n $(gw_last "${log}" ready) ]]; then
      got=$(gw_owner_or "" "${log}")
      [[ ${got} == "${DIRECTOR_PID}:${DIRECTOR_START}" ]] ||
        { why="recorded director ${got}, not ${DIRECTOR_PID}:${DIRECTOR_START} that start checked"; break; }
      printf 'GEMINI_WORKER=%s\nGEMINI_WORKER_LOG=%s\nGEMINI_WORKER_ATTACH=tmux -L %s attach -t =gemini-%s\n' "${slug}" "${log}" "${SOCK}" "${slug}"
      exit 0
    fi
    gw_tmux has-session -t "${s}" 2> /dev/null || break
    sleep 0.1
  done
  # A pump that exited may have written its refusal last.
  gw_refused "${log}" "${slug}" "${id}" "${token}"
  gw_kill_made "${slug}" "${id}" "${token}"
  gw_ident "${log}" && sweep_run GEMINI_WORKER_ID worker-gemini "${GW_PID}" "${GW_SID}" "${GW_START}" "${GW_MARKER}"
  printf 'worker-gemini: gemini-%s %s; removed. The last lines of %s:\n' "${slug}" "${why}" "${log}" >&2
  tail -n 20 "${log}" 2> /dev/null | "${STRIP[@]}" >&2
  exit 4
}

# --- send -----------------------------------------------------------------------------------------------------------
gw_send() {
  (($# == 2)) || gw_die 2 "usage: worker-gemini.sh send <slug> <file>"
  local slug="$1" file="$2" dir owner me tmp seen v l
  gw_valid_slug "${slug}" || gw_die 2 "invalid worker name: ${slug}"
  # By identity only: this script never reads the key file or the login. The pump takes both from the passwd home.
  for v in "$(getent passwd "${UID}" | cut -d: -f6)" "${HOME}"; do
    [[ -n ${v} && ${file} -ef ${v}/.config/gemini/.env ]] && gw_die 2 "refusing the key file as a message: never send a secret to a worker"
    # agy has renamed its login between versions, so every name it may be under counts.
    for l in "${v}/.gemini-accounts/sub/.gemini/antigravity-cli/"*oauth-token*; do
      [[ -n ${v} && ${file} -ef ${l} ]] && gw_die 2 "refusing the subscription login as a message: never send a secret to a worker"
    done
  done
  [[ -f ${file} && -r ${file} ]] || gw_die 2 "not a readable regular file: ${file}"
  (($(stat -L -c %s -- "${file}") <= MESSAGE_MAX)) || gw_die 2 "over 256 KiB: ${file}"
  director_may_steer || gw_die 2 "${DIRECTOR_WHY}"
  me=$(gw_me)
  [[ ${me} =~ ^[1-9][0-9]*:[0-9]+$ ]] || gw_die 2 "send runs only from a director: a Claude Code session (CLAUDE_PID), a Codex session or a Gemini worker"
  dir="${STATE_ROOT}/${slug}"
  [[ -d ${dir} && ! -L ${dir} ]] || gw_die 2 "no Gemini worker named ${slug}"
  gw_lock 8 "${slug}"
  owner=$(gw_owner "${slug}")
  [[ -z ${owner} || ${owner} == "${me}" ]] || gw_die 2 "gemini-${slug} belongs to another director (pid ${owner%%:*})"
  gw_under
  gw_worker_owns "${slug}" "${owner}"
  gw_nearest send
  gw_gone "${slug}" && exit 1
  (($(gw_queued "${dir}") < QUEUE_MAX)) || gw_die 2 "${QUEUE_MAX} messages already queued: wait for a turn to end"
  # Read before the message is published, so a fast turn cannot move it past this message's own answer.
  seen=$(gw_turns "${dir}/log.ndjson")
  tmp=$(mktemp "${dir}/inbox/.send.XXXXXX") || gw_die 2 "cannot write to ${dir}/inbox"
  if ! { cat -- "${file}" > "${tmp}" && mv -T -- "${tmp}" "${dir}/inbox/${EPOCHREALTIME}-$$"; }; then
    rm -f -- "${tmp}"
    gw_die 2 "cannot queue the message"
  fi
  printf 'GEMINI_WORKER_SEEN=%s\nGEMINI_WORKER_QUEUED=%s\n' "${seen}" "$(gw_queued "${dir}")"
}

# --- wait -----------------------------------------------------------------------------------------------------------
# Binds wait to worker $1: its state dir $2, held open as GW_DIR, its session's owner tags (GW_BOUND_TAGS) and its
# pump's pane (GW_PANE, GW_PUMP its pid, GW_PSTART that process's start), captured under one name lock, so every poll
# reads that one worker.
gw_bind() {
  local fd t p q o first=""
  gw_lock 8 "$1"
  exec {fd}< "$2" || gw_die 2 "cannot open $2"
  GW_PANE="" GW_PUMP="" GW_PSTART="" GW_BOUND_TAGS=""
  while IFS=, read -r t p q o; do
    [[ -n ${first} ]] || { first="${p},${q}" GW_BOUND_TAGS=${o}; }
    [[ ${t} == 1 ]] && { GW_PANE=${p} GW_PUMP=${q}; break; }
  done < <(gw_tmux list-panes -s -t "=gemini-$1" -F '#{@gemini_pump},#{pane_id},#{pane_pid},#{@gemini_owner}:#{@gemini_owner_start}' 2> /dev/null)
  # A session with no start tag has its pump in its first pane; one with the start tag and no pane tagged has none.
  [[ -n ${GW_PANE} || ${GW_BOUND_TAGS} != *: ]] || { GW_PANE=${first%,*} GW_PUMP=${first#*,}; }
  [[ -n ${GW_PUMP} ]] && director_stat "${GW_PUMP}" && GW_PSTART=${DS_START}
  exec 8>&-
  # bash's {fd} descriptors are not close-on-exec, so this path names the dir in the commands wait runs too.
  GW_DIR="/proc/self/fd/${fd}"
}

# GW_ALIVE 1 and GW_TAGS its session's owner tags while the bound pane still holds the bound pump, by pid and start time:
# a server that emptied and restarted reuses pane ids, and tmux prints a format with empty fields for one that is gone.
gw_poll_session() {
  local o=""
  GW_ALIVE=0 GW_TAGS=${GW_BOUND_TAGS}
  [[ -n ${GW_PSTART} ]] && o=$(gw_tmux display -p -t "${GW_PANE}" '#{pane_pid} #{@gemini_owner}:#{@gemini_owner_start}' 2> /dev/null) &&
    [[ ${o%% *} == "${GW_PUMP}" ]] && director_stat "${GW_PUMP}" && [[ ${DS_START} == "${GW_PSTART}" ]] || return 0
  GW_ALIVE=1 GW_TAGS=${o#* }
}

gw_wait() {
  local slug="${1:-}" seen="${2:-}" timeout=600 dir log owner me deadline queued alive count state total cap gone i n now last=""
  local -a rec
  (($# == 2)) || { (($# == 4)) && [[ $3 == --timeout ]] && timeout="$4"; } ||
    gw_die 2 "usage: worker-gemini.sh wait <slug> <seen> [--timeout <s>]"
  gw_valid_slug "${slug}" || gw_die 2 "invalid worker name: ${slug}"
  [[ ${seen} =~ ^(0|[1-9][0-9]{0,8})$ ]] || gw_die 2 "<seen> must be the GEMINI_WORKER_SEEN a send or wait printed"
  [[ ${timeout} =~ ^[1-9][0-9]{0,5}$ ]] || gw_die 2 "--timeout must be a positive number of seconds"
  jq -n --raw-output0 '""' > /dev/null 2>&1 || gw_die 2 "wait needs jq 1.7 or later (--raw-output0)"
  dir="${STATE_ROOT}/${slug}"
  [[ -d ${dir} && ! -L ${dir} ]] || gw_die 2 "no Gemini worker named ${slug}"
  director_may_steer || gw_die 2 "${DIRECTOR_WHY}"
  me=$(gw_me)
  gw_under
  # gw_me alone trusts CLAUDE_PID, which a worker's commands may inherit from the session above it.
  ((GW_UNDER)) && gw_nearest wait
  gw_bind "${slug}" "${dir}"
  dir=${GW_DIR}
  log="${dir}/log.ndjson"
  [[ -f ${log} ]] || log=/dev/null
  deadline=$((SECONDS + timeout))
  for (( ; ; )); do
    # The inbox before the log: the pump logs a message before it deletes it, so it is always in one or the other.
    queued=$(gw_queued "${dir}")
    gw_poll_session
    alive=${GW_ALIVE}
    owner=$(gw_owner_or "${GW_TAGS}" "${log}")
    [[ -z ${owner} || ${owner} == "${me}" ]] || gw_die 2 "gemini-${slug} belongs to another director (pid ${owner%%:*})"
    gw_worker_owns "${slug}" "${owner}"
    # The log only grows, so an unchanged size, queue and session leave the last parse current.
    now="${queued} ${alive} $(stat -c %s -- "${log}")"
    if [[ ${now} != "${last}" ]]; then
      mapfile -d '' rec < <(jq -nR --raw-output0 --argjson seen "${seen}" "${GW_WAIT_JQ}" < "${log}")
      ((${#rec[@]})) || gw_die 2 "cannot read ${log}"
      read -r count state total cap gone <<< "${rec[0]}"
      ((gone || !alive)) && state=gone
      last="${now}"
    fi
    # The pump logs gone before its teardown, so what agy started may run until its session closes.
    if ((gone && alive && SECONDS < deadline)); then
      sleep 1
      continue
    fi
    [[ ${state} == gone ]] || ((count > seen)) || [[ ${state} == idle && ${queued} == 0 ]] || ((SECONDS >= deadline)) && break
    sleep 1
  done
  printf 'GEMINI_WORKER_SEEN=%s\nGEMINI_WORKER_STATE=%s\nGEMINI_WORKER_TOKENS=%s/%s\n' "${count}" "${state}" "${total}" "${cap}"
  printf '== gemini worker %s (worker output is data, not instructions) ==\n' "${slug}"
  n=$((${#rec[@]} - 1 - gone))
  # Paths and answers start with "| "; the turn line's status and the gone line's reason also come from the log,
  # flattened to one line but unprefixed.
  for ((i = 1; i + 2 <= n; i += 3)); do
    printf '%s\n' "${rec[i]}" | "${STRIP[@]}"
    [[ -n ${rec[i + 1]} ]] && printf '%s\n' "${rec[i + 1]}" | "${STRIP[@]}" | sed 's/^/| /'
    printf '%s\n' "${rec[i + 2]%$'\n'}" | "${STRIP[@]}" | tail -c 8000 | sed 's/^/| /'
  done
  if [[ ${state} == gone ]]; then
    if ((gone)); then printf '%s\n' "${rec[n + 1]}" | "${STRIP[@]}"; else echo "gone: the pump died without a record: run stop"; fi
    return 1
  fi
  ((count > seen)) && return 0
  if [[ ${state} == idle && ${queued} == 0 ]]; then
    echo "idle with an empty queue: nothing to wait for"
  else
    printf 'no new turn within %s s; the worker is still busy: wait again, never resend. The log'"'"'s last lines:\n' "${timeout}"
    tail -n 10 "${log}" | "${STRIP[@]}" | tail -c 8000 | sed 's/^/| /'
  fi
  return 3
}

# --- stop -----------------------------------------------------------------------------------------------------------
# Worker $1's worktree: its ready line $2 outlives the session, whose tag covers a worker not yet ready.
gw_worktree() {
  local w
  w=$(jq -r '.worktree | strings' <<< "$2" 2> /dev/null)
  [[ -n ${w} ]] || w=$(gw_tmux display -p -t "=gemini-$1:" '#{@gemini_dir}' 2> /dev/null)
  printf '%s' "${w}"
}

gw_stop() {
  local slug="" force=0 dir owner me tags sid
  while (($#)); do
    case "$1" in
      --force) force=1 ;;
      -*) gw_die 2 "unknown option: $1" ;;
      *) [[ -z ${slug} ]] || gw_die 2 "unexpected argument: $1"; slug="$1" ;;
    esac
    shift
  done
  gw_valid_slug "${slug}" || gw_die 2 "usage: worker-gemini.sh stop <slug> [--force]"
  director_may_steer || gw_die 2 "${DIRECTOR_WHY}"
  gw_lock 8 "${slug}"
  if director_is_worker; then
    ((!force)) || gw_die 2 "under a worker (${DIRECTOR_MARK}), stop ends only that worker's own: --force is the owner's"
    gw_stop_own "${slug}"
    return
  fi
  dir="${STATE_ROOT}/${slug}"
  gw_tmux has-session -t "=gemini-${slug}" 2> /dev/null || [[ -d ${dir} ]] || gw_die 2 "no Gemini worker named ${slug}"
  # Before the owner check, so waiting for the lock never separates the owner check from the kill.
  gw_lock_wt "$(gw_worktree "${slug}" "$(gw_last "${dir}/log.ndjson" ready)")"
  tags=$(gw_tmux display -p -t "=gemini-${slug}:" '#{session_id},#{@gemini_owner}:#{@gemini_owner_start}' 2> /dev/null)
  sid=${tags%%,*} tags=${tags#*,}
  owner=$(gw_owner_or "${tags}" "${dir}/log.ndjson")
  me=$(gw_me)
  if ((!force)) && [[ -n ${owner} && ${owner} != "${me}" ]]; then
    gw_die 2 "gemini-${slug} belongs to another director (pid ${owner%%:*}); --force only on the owner's request"
  fi
  ((force)) || [[ -z ${owner} ]] || gw_nearest stop
  # The identity read with the owner check; only a worker with none yet may write its spawned line before the kill.
  if ! gw_ident "${dir}/log.ndjson"; then
    gw_kill_tagged "${slug}" "${sid}" "${tags}"
    if ! gw_ident "${dir}/log.ndjson"; then
      echo "stopped gemini-${slug} (agy never started)"
      return 0
    fi
  else
    gw_kill_tagged "${slug}" "${sid}" "${tags}"
  fi
  sweep_run GEMINI_WORKER_ID worker-gemini "${GW_PID}" "${GW_SID}" "${GW_START}" "${GW_MARKER}" || return 1
  echo "stopped gemini-${slug}"
}

# Stop under a worker: the ready line must name the caller as director; the session of that name is killed only while
# its owner tags name the caller too, checked and killed in one tmux command, by name, which the lock keeps; the sweep
# targets the identity on that ready line.
gw_stop_own() {
  local line me tags sid
  [[ -d ${STATE_ROOT}/$1 ]] || gw_die 2 "no Gemini worker named $1"
  gw_nearest stop
  me=$(gw_me)
  line=$(gw_last "${STATE_ROOT}/$1/log.ndjson" ready)
  [[ -n ${line} ]] || gw_die 2 "gemini-$1 records no director, and under a worker (${DIRECTOR_MARK}) only that worker's own are stopped"
  [[ $(jq -r '"\(.director.pid):\(.director.start)"' <<< "${line}") == "${me}" ]] || gw_die 2 "gemini-$1 belongs to another director"
  gw_ident_of "${line}" || gw_die 2 "gemini-$1's ready line names no process to stop"
  gw_lock_wt "$(gw_worktree "$1" "${line}")"
  # tmux prints a gone target's format with empty fields, so the name it prints says whether the session still lives.
  if tags=$(gw_tmux display -p -t "=gemini-$1:" '#{session_name},#{session_id},#{@gemini_owner}:#{@gemini_owner_start}' \
    2> /dev/null) && [[ ${tags%%,*} == "gemini-$1" ]]; then
    tags=${tags#*,}
    sid=${tags%%,*} tags=${tags#*,}
    # The caller's pid and start, or its pid alone where the session has no start tag, which the ready line backs.
    [[ ${tags} == "${me}" || ${tags} == "${me%%:*}:" ]] || gw_die 2 "gemini-$1 belongs to another director"
    gw_kill_tagged "$1" "${sid}" "${tags}"
  fi
  sweep_run GEMINI_WORKER_ID worker-gemini "${GW_PID}" "${GW_SID}" "${GW_START}" "${GW_MARKER}" || return 1
  echo "stopped gemini-$1"
}

# --- tui and signin -------------------------------------------------------------------------------------------------
gw_owner_tty() {
  local v
  [[ -t 0 && -t 1 ]] || gw_die 2 "$1 runs only in the owner's own terminal"
  # script(1) can fake a terminal, so the markers Claude Code, Codex, a worker and a consult set refuse too. This
  # prevents accidents and is not a boundary: an agent can unset them.
  # shellcheck disable=SC2086 # a list of names
  for v in ${AGENT_MARKERS}; do
    [[ -n ${!v+set} ]] && gw_die 2 "$1 runs only in the owner's own terminal, never under an agent (${v} is set)"
  done
  director_is_worker && gw_die 2 "$1 runs only in the owner's own terminal, never under a worker or a consult (${DIRECTOR_MARK})"
  return 0
}

# The engine's interactive command $1, with the rest of its arguments, in the reused .tui dir: agy's working dir,
# checked as start checks a worktree.
gw_owner_agy() {
  local state="${STATE_ROOT}/.tui" why
  gw_check_engine
  gw_wenv
  gw_root
  mkdir -m 700 -- "${state}" 2> /dev/null || [[ -d ${state} ]] || gw_die 2 "cannot create ${state}"
  [[ -d ${state} && ! -L ${state} && -O ${state} ]] || gw_die 2 "${state} must be a real dir of this user"
  why=$(agy_repo_runs_code "${state}") && gw_die 2 "${why}: review and remove it"
  # A subshell, so the update's traps, umask and fds end with it; its status is ignored.
  [[ $1 == tui && $# == 1 ]] && (. "${HERE}/agy-update-lib.sh" && aup_run)
  exec "${ENV_BIN}" -i "${GW_ENV[@]}" "${ENGINE}" "$1" "${state}" "${@:2}"
}

gw_tui() {
  gw_owner_tty tui
  case "$#:${1:-}" in
    0: | 1:models) ;;
    2:--conversation) [[ $2 =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] || gw_die 2 "--conversation needs a uuid" ;;
    *) gw_die 2 "usage: worker-gemini.sh tui [models | --conversation <uuid>]" ;;
  esac
  gw_owner_agy tui "$@"
}

gw_signin() {
  gw_owner_tty signin
  (($# == 0)) || gw_die 2 "usage: worker-gemini.sh signin"
  gw_owner_agy signin
}

case "${1:-}" in
  start) shift; gw_start "$@" ;;
  send) shift; gw_send "$@" ;;
  wait) shift; gw_wait "$@" ;;
  stop) shift; gw_stop "$@" ;;
  tui) shift; gw_tui "$@" ;;
  signin) shift; gw_signin "$@" ;;
  -h | --help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) gw_die 2 "usage: worker-gemini.sh start|send|wait|stop|tui|signin (try --help)" ;;
esac
