#!/usr/bin/env bash
# lead.sh: headless Claude Code leads on the owner's other claude-usage accounts, one per lane. Linux only.
#
#   lead.sh start <lane> <account|best> <dir> <prompt-file> [--model <m>] [--permission-mode <mode>]
#       a new session in <dir>; returns once it runs. best: the best account other than this session's
#   lead.sh resume <lane> <prompt-file> [account|best] [--permission-mode <mode>]
#       the same session with a new prompt, on its last account or the one named
#   lead.sh wait [lane...]    run it as a background command: returns when a lead ends (at once for one that ended
#                             since the last wait) and prints how, and the end of its report; exit 1: none runs
#   lead.sh status [--json]   the home folder, then one row per lane; an ended one whose folder is gone only in --json
#   lead.sh stop <lane>       ends the lead and every process under it
#
# A lead gets the mode this session's launch flags prove; when they prove none, --permission-mode names this session's.
# Home: $ORCHESTRATE_HOME, else ~/.cache/orchestrate/<owner>-<repo>, from the origin of the repository this runs in. Its
# leads/<lane>/ holds lead.json, prompt-<time>.md, log (every run's stream-json), err, report.md and progress.md.

set -uo pipefail
unset CDPATH; umask 077

ol_die() { printf 'lead: %s\n' "$*" >&2; exit 1; }

HERE="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)"
# shellcheck source=SCRIPTDIR/../../../lib/director.sh
. "${HERE}/../../../lib/director.sh" || exit 1
[[ -r /proc/$$/stat ]] || ol_die "Linux only: it reads processes from /proc"
for tool in jq claude-usage setsid flock; do command -v "${tool}" > /dev/null || ol_die "${tool} not found"; done

ol_home() {
  local url
  [[ -z ${ORCHESTRATE_HOME:-} ]] || { realpath -m -- "${ORCHESTRATE_HOME}"; return; }
  url=$(git remote get-url origin 2> /dev/null) || ol_die "run it from the repository, whose origin names the home, or set ORCHESTRATE_HOME"
  url=${url%/} url=${url%.git}
  [[ ${url} =~ ([^/:]+)[/:]([^/:]+)$ ]] || ol_die "cannot read owner and repository from origin"
  printf '%s/.cache/orchestrate/%s-%s' "${HOME}" "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}

ol_lane() {
  [[ ${1:-} =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || ol_die "a lane is named with letters, digits, dot, dash and underscore: ${1:-none given}"
  L="${H}/leads/$1"
}
ol_known() { ol_lane "$1"; [[ -f ${L}/lead.json ]] || ol_die "no lead was ever started for lane $1"; }
ol_field() { jq -r --arg k "$1" '.[$k] // empty' "${L}/lead.json"; }

# Pid $1's start time, as a later process can get the same pid. Empty when it is gone or a zombie.
ol_started() {
  local s
  s=$(cat "/proc/$1/stat" 2> /dev/null) || return 0
  # shellcheck disable=SC2086 # the fields after the command name, which may itself hold spaces
  set -- ${s##*) }
  [[ $1 == Z ]] || printf '%s' "${20}"
}
ol_alive() {
  local pid start
  IFS=$'\t' read -r pid start < <(jq -r '[.pid, .start] | @tsv' "${L}/lead.json" 2> /dev/null)
  [[ -n ${pid:-} && -n ${start:-} && $(ol_started "${pid}") == "${start}" ]]
}

# Sets MODE to claude's arguments for this session's own permission mode; $1 is --permission-mode's value, or empty.
ol_mode() {
  local rung mode=$1
  if director_is_worker || director_marked ORCHESTRATE_LEAD; then ol_die "a lead, a worker or a consult starts no lead (${DIRECTOR_MARK})"; fi
  director_find && [[ ${DIRECTOR_KIND} == claude ]] || ol_die "only a Claude Code session starts a lead: ${DIRECTOR_WHY:-the nearest one above is not}"
  [[ -n ${mode} ]] || case ${DIRECTOR_RANK} in
    3) mode=bypassPermissions ;; 2) mode=auto ;; 1) mode=acceptEdits ;; -1) mode=plan ;;
    *) ol_die "this session's launch flags prove no permission mode: add --permission-mode with this session's own mode" ;;
  esac
  case ${mode} in
    bypassPermissions) rung=3 ;; auto) rung=2 ;; acceptEdits) rung=1 ;; default | manual | dontAsk) rung=0 ;; plan) rung=-1 ;;
    *) ol_die "unknown permission mode: ${mode}" ;;
  esac
  # Unproven (0) may still be auto, set in a session's settings or after its launch; skipped checks always show in argv.
  if ((rung > DIRECTOR_RANK)) && ! ((DIRECTOR_RANK == 0 && rung < 3 && rung <= DIRECTOR_ABOVE)); then
    ol_die "a lead is never looser than the session that starts it: ${mode} is more than its launch flags prove"
  fi
  MODE=(--permission-mode "${mode}" --permission-prompts none)
  ((rung < 3)) || MODE=(--dangerously-skip-permissions)
}

ol_launch() { # <lane> <account|best> <dir> <prompt-file> <model> <session> <claude's session arguments>...
  local lane=$1 acct=$2 dir=$3 prompt=$4 model=$5 sid=$6 pid at i; shift 6
  [[ -s ${prompt} ]] || ol_die "no prompt in ${prompt}"
  dir=$(cd "${dir}" && pwd -P) || ol_die "no directory for lane ${lane} (above)"
  [[ ${acct} != best ]] || acct=other
  acct=$(claude-usage resolve "${acct}") && [[ -n ${acct} ]] || ol_die "no account for lane ${lane} (above)"
  # -w: a wait holds the lock for a moment too.
  mkdir -p "${L}" && exec 9> "${L}/.lock" && flock -w 5 9 || ol_die "another start of lane ${lane} is under way"
  ! ol_alive || ol_die "lane ${lane}'s lead is running (pid $(ol_field pid)): wait for it, or stop it"
  at=$(date -u +%Y%m%dT%H%M%S.%3NZ)
  # An earlier run's report must not pass for this one's.
  [[ ! -e ${L}/report.md ]] || mv "${L}/report.md" "${L}/report-until-${at}.md" || exit 1
  {
    grep -qm1 "Don't run memo" "${prompt}" || printf "You are a subagent. Don't run memo.\n\n"
    cat "${prompt}"
  } > "${L}/prompt-${at}.md" || exit 1
  # A killed run can leave half a line: the newline keeps this marker, which splits the log into runs, on one of its own.
  printf '\n{"type":"orchestrate_run","at":"%s","session_id":"%s"}\n' "${at}" "${sid}" >> "${L}/log" && : > "${L}/err" || exit 1
  # A background subshell leads no process group, so setsid does not fork and $! is the lead. The prompt comes on stdin,
  # as argv is world-readable. Ceiling 0: else a headless session stops its background subagents after its last turn.
  (
    cd "${dir}" || exit 1
    unset CLAUDECODE CLAUDE_PID CLAUDE_EFFORT CLAUDE_CODE_SESSION_ID CLAUDE_CODE_CHILD_SESSION CLAUDE_CODE_CHILD_NOTES_DIR \
      CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_SESSION_ATTENDED "${!CLAUDE_CODE_MESSAGING_@}"
    exec 9>&- env CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0 ORCHESTRATE_LEAD="${lane}" setsid claude-usage run "=${acct}" "$@" \
      -p --model "${model}" "${MODE[@]}" --add-dir "${L}" --verbose --output-format stream-json \
      < "${L}/prompt-${at}.md" >> "${L}/log" 2>> "${L}/err"
  ) &
  pid=$!
  jq -n --arg lane "${lane}" --arg account "${acct}" --arg dir "${dir}" --arg model "${model}" --arg session "${sid}" \
    --argjson pid "${pid}" --arg start "$(ol_started "${pid}")" --arg at "${at}" '$ARGS.named' > "${L}/.lead.json" &&
    mv "${L}/.lead.json" "${L}/lead.json" || { kill "${pid}"; ol_die "cannot record lane ${lane}; its lead was stopped"; }
  for ((i = 0; i < 80; i++)); do
    if ! ol_alive; then
      ol_end "${lane}" >&2
      printf '%s' "${at}" > "${L}/seen"
      ol_die "lane ${lane}'s lead ended at once"
    fi
    [[ $(ol_run) != *'"subtype":"init"'* ]] || break
    sleep 0.25
  done
  printf '%s: running on %s, pid %s, session %s\n' "${lane}" "${acct}" "${pid}" "${sid}"
}

cmd_lead_start() {
  local model="" mode="" sid args=()
  while (($#)); do
    case $1 in
      --model | --permission-mode)
        (($# > 1)) || ol_die "$1 needs a value"
        if [[ $1 == --model ]]; then model=$2; else mode=$2; fi
        shift 2 ;;
      -*) ol_die "unknown option: $1" ;;
      *) args+=("$1"); shift ;;
    esac
  done
  if [[ ${VERB} == start ]]; then
    ((${#args[@]} == 4)) || ol_die "start takes <lane> <account|best> <dir> <prompt-file> (see --help)"
    ol_lane "${args[0]}"; ol_mode "${mode}"
    [[ -n ${model} ]] || model=$("${HERE}/../../../lib/models.sh" orchestrate.lead.model) || exit 1
    sid=$(< /proc/sys/kernel/random/uuid)
    ol_launch "${args[@]}" "${model}" "${sid}" --session-id "${sid}"
  else
    ((${#args[@]} == 2 || ${#args[@]} == 3)) && [[ -z ${model} ]] ||
      ol_die "resume takes <lane> <prompt-file> [account|best] (see --help)"
    ol_known "${args[0]}"; ol_mode "${mode}"
    sid=$(ol_field session)
    ol_launch "${args[0]}" "${args[2]:-=$(ol_field account)}" "$(ol_field dir)" "${args[1]}" "$(ol_field model)" "${sid}" --resume "${sid}"
  fi
}

ol_run() { sed -n "/^{\"type\":\"orchestrate_run\",\"at\":\"$(ol_field at)\"/,\$p" "${L}/log" 2> /dev/null; }

ol_end() { # <lane>
  local how
  how=$(ol_run | grep -F '"type":"result"' | jq -rnR '[inputs | fromjson? | select(.type == "result")] | last // empty
    | (if .is_error then "stopped by an error: " else "ended, saying: " end) + ((.result // .subtype // "") | tostring | .[0:600])')
  printf '== %s: %s\n' "$1" "${how:-died without a word: $(tail -n 3 "${L}/err" 2> /dev/null)}"
  [[ -f ${L}/report.md ]] || { echo "-- it wrote no report in this run"; return; }
  printf -- '-- the end of %s\n' "${L}/report.md"
  tail -n 25 "${L}/report.md"
}

cmd_lead_wait() {
  local lane live ended at
  for lane in "$@"; do ol_known "${lane}"; done
  while :; do
    live="" ended=0
    for L in "${H}"/leads/*; do
      lane=${L##*/}
      [[ -f ${L}/lead.json ]] && { (($# == 0)) || [[ " $* " == *" ${lane} "* ]]; } || continue
      # Held until the end is told, so that no other wait tells it too and no resume swaps the run meanwhile. Already held:
      # another wait, or a start under way, which tells of its own failure.
      {
        if ! flock -n 8 || ol_alive; then
          live+=" ${lane}"
        else
          at=$(ol_field at)
          if [[ $(cat "${L}/seen" 2> /dev/null) != "${at}" ]]; then
            ol_end "${lane}"
            printf '%s' "${at}" > "${L}/seen"
            ended=1
          fi
        fi
      } 8> "${L}/.lock"
    done
    if ((ended)); then
      [[ -z ${live} ]] || printf 'still running, wait again:%s\n' "${live}"
      return 0
    fi
    [[ -n ${live} ]] || { echo "no lead is running, and none ended since the last wait"; return 1; }
    sleep 2
  done
}

cmd_lead_status() {
  local state newest rows gone
  rows=$(for L in "${H}"/leads/*; do
    [[ -f ${L}/lead.json ]] || continue
    state=ended; ol_alive && state=running
    # An end that no wait has told yet still needs the director.
    gone=false; [[ ${state} == running || -d $(ol_field dir) || $(cat "${L}/seen" 2> /dev/null) != "$(ol_field at)" ]] || gone=true
    newest=$(ol_run | tail -n 200 | jq -rnR '[inputs | fromjson? | select(.type == "assistant") | .message.content[]?
      | select(.type == "tool_use")] | last // empty | (.input.command // .name) | .[0:200]')
    # total_cost_usd is a running total per session, so each session counts its last result once.
    grep -F '"type":"result"' "${L}/log" 2> /dev/null | jq -cnR --slurpfile lead "${L}/lead.json" --arg state "${state}" --argjson gone "${gone}" \
      --argjson quiet "$((($(date +%s) - $(stat -c %Y "${L}/log")) / 60))" --arg newest "${newest}" \
      --arg progress "$(grep -v '^[[:space:]]*$' "${L}/progress.md" 2> /dev/null | tail -n 1 | cut -c1-160)" '
      [inputs | fromjson? | select(.type == "result" and .total_cost_usd != null)] as $r
      | $lead[0] + {state: $state, gone: $gone, quiet_minutes: $quiet, progress: $progress, newest: $newest,
        usd: (if $r == [] then null else ([$r | group_by(.session_id)[] | last.total_cost_usd] | add | . * 100 | round / 100) end)}'
  done)
  if [[ ${1:-} == --json ]]; then jq -s . <<< "${rows}"; return; fi
  printf 'home: %s\n' "${H}"
  [[ -n ${rows} ]] || { echo "no leads yet"; return; }
  jq -rs '["LANE", "STATE", "QUIET", "ACCOUNT", "USD", "PROGRESS"],
    (.[] | select(.gone | not) | [.lane, .state, "\(.quiet_minutes)m", .account, .usd // "-", (.progress | select(. != "")) // "-"])
    | map(tostring) | join("\t")' <<< "${rows}" | column -t -s $'\t'
  jq -r 'select(.state == "running" and .quiet_minutes >= 15) | "\(.lane) is quiet; its newest command: \(.newest)"' <<< "${rows}"
  jq -rs 'map(select(.gone)) | length | select(. > 0) | "\(.) finished lane\(if . == 1 then "" else "s" end) not shown"' <<< "${rows}"
}

cmd_lead_stop() {
  local pid start p ids=() sig
  ol_known "${1:-}"
  ol_alive || { echo "$1: not running"; return; }
  pid=$(ol_field pid)
  # Claude Code starts each command in a session of its own, so no group holds them all: list the tree while every child
  # still points at its parent, then signal each process only while it is still the one listed.
  for p in $(ps -eo pid=,ppid= | awk -v r="${pid}" '{ up[$1] = $2 } END { for (x in up) { for (y = x + 0; y > 1 && y != r; y = up[y]); if (y == r) print x } }'); do
    start=$(ol_started "${p}"); [[ -z ${start} ]] || ids+=("${p}:${start}")
  done
  ol_alive || { echo "$1: it ended by itself"; return; }
  ol_field at > "${L}/seen"  # first, so that a wait under way does not tell of it
  for sig in TERM KILL; do
    for p in "${ids[@]}"; do [[ $(ol_started "${p%:*}") != "${p#*:}" ]] || kill "-${sig}" "${p%:*}" 2> /dev/null; done
    for _ in {1..20}; do
      for p in "${ids[@]}"; do [[ $(ol_started "${p%:*}") != "${p#*:}" ]] || { sleep 0.25; continue 2; }; done
      echo "$1: stopped, with every process under it"; return
    done
  done
  ol_die "$1: a process under it survived KILL"
}

VERB=${1:-}
[[ ${VERB} != --help ]] || { sed -n '2,/^$/s/^# \{0,1\}//p' "$0"; exit 0; }
[[ ${VERB} =~ ^(start|resume|wait|status|stop)$ ]] || ol_die "usage: lead.sh start|resume|wait|status|stop (try --help)"
shift; H=$(ol_home) || exit 1
"cmd_lead_${VERB/resume/start}" "$@"
