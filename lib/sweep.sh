# shellcheck shell=bash
# Ends everything a marked agent process left running: the Gemini worker's agy and a writer's CLI. Each tool shell those
# CLIs start leads a session of its own, so a process group or session kill misses them; an environment entry set on the
# CLI (<NAME>=<marker>), which every descendant inherits unless it clears it, finds them. Linux only (bash 5).

# /proc/<pid>/stat from its third field on, into SWEEP_STAT (state, ppid, pgrp, session ... start at index 19). The
# command name before them may hold spaces, parentheses and newlines, so the file is read whole, in one pass.
sweep_stat() {
  local s=""
  SWEEP_STAT=()
  IFS= read -r -d '' s 2> /dev/null < "/proc/$1/stat"
  [[ -n ${s} ]] || return 1
  read -r -a SWEEP_STAT <<< "${s##*) }"
}

# Every live process of this uid to end for the process that was pid $2, session $3, start $4, marked $1=$5, as "<pid>
# <start>" lines: that session while its process itself lives with that start, every process whose environment holds
# the marker entry exactly, every "<pid>:<start>" after $5 still alive with that start, and every member of a session
# holding any of those. Once the process is gone its session number can name an unrelated session with a dead leader,
# so the marker and the kept identities are the only evidence. Never the caller's own session.
sweep_targets() {
  local entry="$1=$5" own="" f p k
  local -a sids=() found=()
  local -A dup=()
  sweep_stat $$ && own="${SWEEP_STAT[3]}"
  # The session counts only while it is still that process's own, the process is this uid's, and never session 0 or 1.
  [[ $3 =~ ^[1-9][0-9]*$ ]] && (($3 > 1)) && [[ -O /proc/$2 ]] && sweep_stat "$2" &&
    [[ ${SWEEP_STAT[19]} == "$4" && ${SWEEP_STAT[3]} == "$3" ]] && sids+=("$3")
  for k in "${@:6}"; do
    sweep_stat "${k%%:*}" && [[ ${SWEEP_STAT[19]} == "${k#*:}" ]] && found+=("${k%%:*}") && ((SWEEP_STAT[3] > 1)) && sids+=("${SWEEP_STAT[3]}")
  done
  # One grep over every environ: a process per pid would take seconds per scan.
  while IFS= read -r f; do
    p="${f#/proc/}"
    p="${p%/environ}"
    [[ -O /proc/${p} ]] && sweep_stat "${p}" && found+=("${p}") && ((SWEEP_STAT[3] > 1)) && sids+=("${SWEEP_STAT[3]}")
  done < <(grep -lzxF -- "${entry}" /proc/[0-9]*/environ 2> /dev/null)
  if ((${#sids[@]})); then
    while read -r p; do found+=("${p}"); done < <(pgrep -U "${UID}" -s "$(IFS=,; printf '%s' "${sids[*]}")" 2> /dev/null)
  fi
  for p in "${found[@]}"; do
    [[ -n ${dup[${p}]:-} ]] && continue
    dup[${p}]=1
    sweep_stat "${p}" || continue
    [[ ${SWEEP_STAT[0]} == Z || ${SWEEP_STAT[3]} == "${own}" ]] && continue
    echo "${p} ${SWEEP_STAT[19]}"
  done
}

# Signal $1 to each "<pid> <start>" after it whose pid still has that start, read again just before its signal.
sweep_kill() {
  local sig=$1 line
  shift
  for line in "$@"; do
    sweep_stat "${line% *}" && [[ ${SWEEP_STAT[19]} == "${line#* }" ]] && kill "-${sig}" "${line% *}" 2> /dev/null
  done
}

# sweep_run <name> <who> <pid> <session> <start> <marker>: TERM, then KILL from 5 s on, rescanning (sweep_targets) until
# nothing is left; fails, naming <who> on stderr, if anything is left after 10 s.
sweep_run() {
  local name="$1" who="$2" t0 ms termed=0 line
  local -a found left kept=()
  local -A have=()
  shift 2
  t0="${EPOCHREALTIME/./}"
  for (( ; ; )); do
    # Kept across scans: TERM can kill a session's marked leader while a child that cleared its environment lives on.
    mapfile -t found < <(sweep_targets "${name}" "$@" "${kept[@]}")
    for line in "${found[@]}"; do
      [[ -n ${have[${line}]:-} ]] || kept+=("${line% *}:${line#* }")
      have[${line}]=1
    done
    left=("${found[@]%% *}")
    ms=$(((${EPOCHREALTIME/./} - t0) / 1000))
    ((${#left[@]})) || return 0
    if ((ms >= 10000)); then
      printf '%s: still alive after KILL: %s\n' "${who}" "${left[*]}" >&2
      return 1
    fi
    if ((ms >= 5000)); then
      sweep_kill KILL "${found[@]}"
    elif ((!termed)); then
      sweep_kill TERM "${found[@]}"
      termed=1
    fi
    sleep 0.2
  done
}
