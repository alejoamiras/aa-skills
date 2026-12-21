# shellcheck shell=bash disable=SC2034 # the DIRECTOR_* results and the marker lists are read by the sourcing scripts
# Who directs this command and what that director's launch flags prove. Parses on bash 3.2: some callers run on stock
# macOS. On Linux the director is read from /proc; elsewhere director_skips_checks reads CLAUDE_PID's ps argv and
# director_marked this environment only.

# Set in the environment of a Claude Code or Codex session, or of something an agent started: their presence means no
# owner's own terminal.
AGENT_MARKERS="CLAUDECODE CLAUDE_PID GEMINI_WORKER CREW_WORKER CODEX_THREAD_ID AGENT_WRITER AGENT_CONSULT"
# Set by a worker or a consult for everything it runs. A consult or a writer below one starts and steers nothing; a
# worker only as director_may_start and director_may_steer allow.
WORKER_MARKERS="GEMINI_WORKER CREW_WORKER AGENT_WRITER AGENT_CONSULT"

# Rungs, lowest to highest: -1 explicitly read-only, 0 unproven, 1 edits without a person, 2 a classifier or reviewer
# decides, 3 everything allowed. A session's mode is recorded nowhere a script can read and config files or profiles
# are invisible, so only launch flags count, and what they cannot show reads as 0.

# A session started without permission checks. Linux: the nearest harness ancestor, every harness ancestor proving
# rung 3. Elsewhere: CLAUDE_PID's argv as ps prints it, joined with spaces, so a prompt that quotes the flag reads as
# the flag there.
director_skips_checks() {
  local -a argv=()
  local a i
  if [[ -r /proc/$$/stat ]]; then
    director_find && ((DIRECTOR_RANK == 3))
    return
  fi
  read -r -a argv <<< "$(ps -o args= -p "${CLAUDE_PID:-}" 2> /dev/null)"
  for ((i = 0; i < ${#argv[@]}; i++)); do
    case "${argv[i]}" in
      --dangerously-skip-permissions | --permission-mode=bypassPermissions) return 0 ;;
      --permission-mode) [[ ${argv[i + 1]:-} == bypassPermissions ]] && return 0 ;;
    esac
  done
  return 1
}

# Linux only. Walks from this process's parent up to and including pid 1, and sets:
#   DIRECTOR_KIND  claude, codex or agy: the nearest harness ancestor
#   DIRECTOR_PID, DIRECTOR_START  its pid and /proc start time
#   DIRECTOR_THREAD  for codex, $CODEX_THREAD_ID as this environment gives it: unverified
#   DIRECTOR_RANK  the lowest rung any harness ancestor's argv proves, so a looser one started below a tighter one
#                  proves only the tighter rung
#   DIRECTOR_ABOVE  the lowest rung of the harness ancestors above the nearest (3 when there are none)
# A harness is a process whose comm says claude or codex, or this user's whose argv[0]'s first word says claude (a
# background session runs Claude Code's version file by its path, so its comm is the version, and retitles itself
# "claude bg-spare"), or a node or bun running Claude Code, and whose executable is that CLI's (director_exe); or this
# user's agy as the Gemini engine starts it: exec'd from /proc/self/fd/<n>, so its comm is all digits and only its
# executable says agy, with GEMINI_WORKER in its environment. Such an agy without the marker, or whose executable or
# environment cannot be read, fails the walk; an agy run by its name is no harness. Another user's processes are walked
# through but never read past their stat. Returns 1, with DIRECTOR_WHY, when there is none, or when the walk cannot
# finish: an ancestor that vanishes or cannot be read, one that calls itself a harness without being one (another
# user's included), or more than 128 of them.
director_find() {
  local p n kind r u x e a
  DIRECTOR_KIND="" DIRECTOR_PID="" DIRECTOR_START="" DIRECTOR_THREAD="" DIRECTOR_RANK=0 DIRECTOR_ABOVE=3 DIRECTOR_WHY=""
  [[ -r /proc/$$/stat ]] || { DIRECTOR_WHY="the director is read from /proc, so this runs on Linux only"; return 1; }
  director_stat self || { DIRECTOR_WHY="this process cannot be read"; return 1; }
  p=${DS_PPID}
  for ((n = 0; ; n++)); do
    ((p > 0)) || break
    ((n < 128)) || { DIRECTOR_WHY="more than 128 ancestors"; return 1; }
    director_uid "${p}"
    u=$?
    ((u < 2)) || { DIRECTOR_WHY="ancestor ${p} vanished"; return 1; }
    director_stat "${p}" || { DIRECTOR_WHY="ancestor ${p} vanished or cannot be read"; return 1; }
    kind="" DN_INDEX=0
    case ${DS_COMM} in
      claude | codex) kind=${DS_COMM} ;;
      node | bun)
        if ((u == 0)); then
          director_node_claude "${p}" "${DS_COMM}"
          case $? in
            0) kind=claude ;;
            2) DIRECTOR_WHY="ancestor ${p} runs ${DS_COMM}, and whether that is Claude Code cannot be read"; return 1 ;;
          esac
        fi
        ;;
      *[!0-9]* | '')
        if ((u == 0)); then
          a=""
          IFS= read -r -d '' a 2> /dev/null < "/proc/${p}/cmdline"
          a=${a%% *}
          [[ ${a##*/} == claude ]] && kind=claude
        fi
        ;;
      *)
        if ((u == 0)); then
          x=$(readlink "/proc/${p}/exe" 2> /dev/null) ||
            { DIRECTOR_WHY="ancestor ${p} has a numeric name and an executable that cannot be read"; return 1; }
          x=${x% (deleted)}
          if [[ ${x##*/} == agy ]]; then
            director_env "${p}" || { DIRECTOR_WHY="ancestor ${p} runs agy, and its environment cannot be read"; return 1; }
            for e in ${DW_ENV[@]+"${DW_ENV[@]}"}; do [[ ${e} == GEMINI_WORKER=?* ]] && kind=agy; done
            [[ -n ${kind} ]] ||
              { DIRECTOR_WHY="ancestor ${p} runs agy, and the environment it started with holds no GEMINI_WORKER: an agy directs only with that marker"; return 1; }
          fi
        fi
        ;;
    esac
    ((u == 0)) || [[ -z ${kind} ]] || { DIRECTOR_WHY="ancestor ${p} is another user's ${kind}"; return 1; }
    if [[ -n ${kind} ]]; then
      director_exe "${kind}" "${p}" || {
        DIRECTOR_WHY="ancestor ${p} is named ${kind}, but its executable is not that CLI's"
        return 1
      }
      r=$(director_argv_rank "${kind}" "${p}" "${DN_INDEX}") || {
        DIRECTOR_WHY="the argv of ancestor ${p} cannot be read"
        return 1
      }
      if [[ -z ${DIRECTOR_PID} ]]; then
        DIRECTOR_KIND=${kind} DIRECTOR_PID=${p} DIRECTOR_START=${DS_START} DIRECTOR_RANK=${r}
      else
        ((r < DIRECTOR_ABOVE)) && DIRECTOR_ABOVE=${r}
      fi
      ((r < DIRECTOR_RANK)) && DIRECTOR_RANK=${r}
    fi
    p=${DS_PPID}
  done
  [[ -n ${DIRECTOR_PID} ]] || { DIRECTOR_WHY="no Claude Code or Codex session above this command"; return 1; }
  [[ ${DIRECTOR_KIND} == codex ]] && DIRECTOR_THREAD=${CODEX_THREAD_ID:-}
  return 0
}

# Prints DIRECTOR_RANK. When the walk fails it prints the lower of 0 and the lowest rung seen before it stopped, and
# returns 1: a number compared against a rung never exceeds one the walk saw.
director_rank() {
  if director_find; then
    printf '%s\n' "${DIRECTOR_RANK}"
    return 0
  fi
  printf '%s\n' "$((DIRECTOR_RANK < 0 ? DIRECTOR_RANK : 0))"
  return 1
}

# True when Codex's sandbox runs this command: its marker in this environment or in any ancestor's.
director_sandboxed() {
  director_marked CODEX_SANDBOX_NETWORK_DISABLED CODEX_SANDBOX
}

# True when a worker or a consult started this command. DIRECTOR_MARK names the marker found.
director_is_worker() {
  # shellcheck disable=SC2086 # a list of names
  director_marked ${WORKER_MARKERS}
}

# True when any name given is set non-empty here or in the environment an ancestor was started with, which a command
# below it cannot unset; sets DIRECTOR_MARK. Only ancestors are read: a process that leaves the tree, by a
# double fork, is no longer below a mark. Another user's processes and a login's are walked through unread. A mark
# found anywhere names itself; with none found, a walk that cannot finish or passed an unreadable ancestor counts as
# marked, with DIRECTOR_MARK saying why, so a caller that refuses on a mark refuses then too. Off Linux only this
# environment is read.
director_marked() {
  local v
  DIRECTOR_MARK=""
  for v in "$@"; do [[ -n ${!v:-} ]] && { DIRECTOR_MARK=${v}; return 0; }; done
  [[ -r /proc/$$/stat ]] || return 1
  DM_NAMES=("$@")
  director_walk_env director_mark_one
  case $? in
    0) return 1 ;;
    1) return 0 ;;
  esac
  DIRECTOR_MARK=${DW_WHY}
  return 0
}

director_mark_one() {
  local e v
  for e in ${DW_ENV[@]+"${DW_ENV[@]}"}; do
    for v in "${DM_NAMES[@]}"; do [[ ${e} == "${v}="?* ]] && { DIRECTOR_MARK=${v}; return 1; }; done
  done
  return 0
}

# DW_ENV: pid $1's initial environment, one entry per element; false when it cannot be opened.
director_env() {
  local e opened=0
  DW_ENV=()
  {
    opened=1
    while IFS= read -r -d '' e; do DW_ENV+=("${e}"); done
  } 2> /dev/null < "/proc/$1/environ"
  ((opened))
}

# True when pid $1, this user's, is a login's per-user process, such as sshd's or Tailscale SSH's: another user's
# process forked it and it switched to this uid without an exec, so the kernel closes its environment, which it was
# given as that other user. Such a fork keeps its parent's name; an orphan, whose parent only adopted it, does not, and
# one that pid 1 adopted is never a login.
director_login() {
  local comm
  [[ ! -O /proc/$1/environ ]] && director_stat "$1" && ((DS_PPID > 1)) || return 1
  comm=${DS_COMM}
  director_uid "${DS_PPID}"
  (($? == 1)) && director_stat "${DS_PPID}" && [[ -n ${comm} && ${DS_COMM} == "${comm}" ]]
}

# Linux only. Calls $1 with each ancestor's pid, from the parent up to pid 1, with DW_ENV holding that ancestor's
# initial environment (empty for another user's or a login's, walked through unread). Any other of this user's whose
# environment cannot be opened is passed over uncalled, so it hides no mark above it. The callback must not start
# another walk. Returns 1 when the callback returns non-zero; else 0 at the top, or 2 when the walk cannot finish or
# passed one over, with DW_WHY naming the first one passed over or the failure that ended the walk (DIRECTOR_TOO_DEEP
# at the depth limit).
DIRECTOR_TOO_DEEP="more than 128 ancestors"
director_walk_env() {
  local dw_p dw_n dw_u
  DW_WHY=""
  director_stat self || { DW_WHY="this process, which cannot be read"; return 2; }
  dw_p=${DS_PPID}
  for ((dw_n = 0; ; dw_n++)); do
    ((dw_p > 0)) || { [[ -z ${DW_WHY} ]] && return 0; return 2; }
    ((dw_n < 128)) || { DW_WHY=${DIRECTOR_TOO_DEEP}; return 2; }
    director_uid "${dw_p}"
    dw_u=$?
    ((dw_u < 2)) || { DW_WHY="ancestor ${dw_p}, which vanished"; return 2; }
    DW_ENV=()
    if ((dw_u == 1)) || director_env "${dw_p}" || director_login "${dw_p}"; then
      "$1" "${dw_p}" || return 1
    else
      DW_WHY=${DW_WHY:-"ancestor ${dw_p}, whose environment cannot be read"}
    fi
    director_stat "${dw_p}" || { DW_WHY="ancestor ${dw_p}, which vanished"; return 2; }
    dw_p=${DS_PPID}
  done
}

# --- who may start what ---------------------------------------------------------------------------------------------
# A worker's grant (AGENT_MAY_START) counts only as read from marked ancestors' initial environments, which no command
# below them can change: a command can narrow it for its children, never widen it. These checks stop accidents and
# laundering from lower rungs, not a rung-3 session, which can run any command itself.
# consult: the review and research runs of lib/consult.sh's consult_admit, which only a Gemini worker's grant gates.
# gemini: a Gemini worker, or the Gemini review leg, which every worker's grant gates.
DIRECTOR_KINDS="crew gemini writer-codex writer-claude consult"

# Sets DK_OUT to list $1 (comma-separated, "all" for every kind) normalized against the space-separated kinds $2, in
# $2's order without repeats; fails on an empty list, an empty item, an unknown kind or a line break (read stops at
# the first, so the rest would go unchecked).
director_kinds() {
  local list=$1 k item out="" ok
  local -a items=()
  DK_OUT=""
  [[ -n ${list} && ${list} != *$'\n'* && ${list} != ,* && ${list} != *, && ${list} != *,,* ]] || return 1
  IFS=, read -r -a items <<< "${list}"
  for item in ${items[@]+"${items[@]}"}; do
    [[ ${item} == all ]] && continue
    ok=0
    for k in $2; do [[ ${item} == "${k}" ]] && ok=1; done
    ((ok)) || return 1
  done
  for k in $2; do
    for item in ${items[@]+"${items[@]}"}; do
      [[ ${item} == "${k}" || ${item} == all ]] && { out+="${out:+,}${k}"; break; }
    done
  done
  DK_OUT=${out}
}

# DIRECTOR_GRANT: the kinds named by the AGENT_MAY_START of every ancestor that carries a worker marker, intersected.
# Empty when there is no such ancestor, when any lacks a well-formed grant, when the walk cannot finish or passed an
# unreadable ancestor, or off Linux.
director_grant() {
  DIRECTOR_GRANT=""
  [[ -r /proc/$$/stat ]] || return 0
  DG_HAVE=",${DIRECTOR_KINDS// /,},"
  DG_SEEN=0
  director_walk_env director_grant_one
  (($? == 0 && DG_SEEN)) || return 0
  DG_HAVE=${DG_HAVE#,}
  DIRECTOR_GRANT=${DG_HAVE%,}
}

director_grant_one() {
  local e marked=0 grant="" g k
  for e in ${DW_ENV[@]+"${DW_ENV[@]}"}; do
    case ${e} in
      CREW_WORKER=?* | GEMINI_WORKER=?*) marked=1 ;;
      AGENT_MAY_START=*) grant=${e#AGENT_MAY_START=} ;;
    esac
  done
  ((marked)) || return 0
  DG_SEEN=1
  director_kinds "${grant}" "${DIRECTOR_KINDS}" || return 1
  g=",${DK_OUT},"
  for k in ${DIRECTOR_KINDS}; do [[ ${g} == *",${k},"* ]] || DG_HAVE=${DG_HAVE/,${k},/,}; done
  return 0
}

# A refusal's cause when director_marked matched $1 or, for a walk that could not finish, something else.
director_mark_why() {
  [[ ${DIRECTOR_MARK} == "$1" ]] && DIRECTOR_WHY=$2 || DIRECTOR_WHY="the command's ancestry cannot be read (${DIRECTOR_MARK})"
}

# True when this caller may start a child of kind $1; sets DIRECTOR_WHY otherwise.
director_may_start() {
  local m
  DIRECTOR_WHY=""
  director_marked AGENT_CONSULT && { director_mark_why AGENT_CONSULT "a consult or review leg starts nothing (AGENT_CONSULT)"; return 1; }
  director_marked AGENT_WRITER && { director_mark_why AGENT_WRITER "a writer starts nothing (AGENT_WRITER)"; return 1; }
  director_marked CREW_WORKER GEMINI_WORKER || return 0
  m=${DIRECTOR_MARK}
  [[ ${m} == CREW_WORKER || ${m} == GEMINI_WORKER ]] || { DIRECTOR_WHY="the command's ancestry cannot be read (${m})"; return 1; }
  director_find || { DIRECTOR_WHY="under a worker (${m}), no director: ${DIRECTOR_WHY}"; return 1; }
  ((DIRECTOR_RANK == 3)) ||
    { DIRECTOR_WHY="a worker (${m}) starts a child only when its launch flags prove rung 3; they prove rung ${DIRECTOR_RANK}"; return 1; }
  director_grant
  [[ ,${DIRECTOR_GRANT}, == *",$1,"* ]] ||
    { DIRECTOR_WHY="a worker (${m}) starts only what its grant names (AGENT_MAY_START: ${DIRECTOR_GRANT:-none}), not $1"; return 1; }
}

# Under a Gemini worker on the subscription, HOME is the home the engine gave agy; a launcher's state and its children's
# accounts belong in the one above it. The marker counts here or in an ancestor's starting environment, so a command
# that cleared its own still gets that home. A string operation: nothing under that home is read.
director_home() {
  local h=${HOME:-}
  DIRECTOR_WHY=""
  while [[ ${h} == */ ]]; do h=${h%/}; done
  [[ ${h} == */.gemini-accounts/sub ]] || return 0
  director_marked GEMINI_WORKER && [[ ${DIRECTOR_MARK} == GEMINI_WORKER ]] || return 0
  h=${h%/.gemini-accounts/sub}
  [[ -n ${h} ]] || { DIRECTOR_WHY="HOME is a Gemini subscription home with nothing above it: ${HOME}"; return 1; }
  export HOME="${h}"
}

# Keeps PATH's absolute entries other than shims dir $1, which leads a Gemini worker's PATH: a relative one would let a
# worktree supply the binaries. False, with PATH unchanged, when none is left, since an empty PATH looks in the working dir.
director_unshim() {
  local -a parts=()
  local e clean=""
  IFS=: read -r -a parts <<< "${PATH:-}"
  for e in ${parts[@]+"${parts[@]}"}; do
    [[ ${e} == /* && ! ${e} -ef $1 ]] && clean+="${clean:+:}${e}"
  done
  [[ -n ${clean} ]] || return 1
  export PATH="${clean}"
}

# True when this caller may hand a child the grant $1, over the child's possible kinds $2 (default: every kind); sets
# DIRECTOR_GRANT to it normalized, or DIRECTOR_WHY. Under a worker it must lie within the caller's own grant.
director_may_grant() {
  local kinds=${2:-${DIRECTOR_KINDS}} want k
  DIRECTOR_WHY=""
  director_kinds "$1" "${kinds}" ||
    { DIRECTOR_WHY="a grant is a comma-separated list of: ${kinds// /, }; or all"; return 1; }
  want=${DK_OUT}
  if director_marked CREW_WORKER GEMINI_WORKER; then
    director_grant
    for k in ${want//,/ }; do
      [[ ,${DIRECTOR_GRANT}, == *",${k},"* ]] ||
        { DIRECTOR_WHY="a grant only narrows: ${k} is not in this worker's grant (${DIRECTOR_GRANT:-none})"; return 1; }
    done
  fi
  DIRECTOR_GRANT=${want}
}

# True when this caller may send to, wait on or stop a child; the launcher's owner check decides the rest. Under a
# Gemini worker only its own agy, the nearest harness, steers. Off Linux a worker's owner cannot be proven, so a worker
# steers nothing there.
director_may_steer() {
  DIRECTOR_WHY=""
  if director_marked AGENT_CONSULT AGENT_WRITER; then
    case ${DIRECTOR_MARK} in
      AGENT_CONSULT) DIRECTOR_WHY="a consult or review leg steers nothing (AGENT_CONSULT)" ;;
      AGENT_WRITER) DIRECTOR_WHY="a writer steers nothing (AGENT_WRITER)" ;;
      *) DIRECTOR_WHY="the command's ancestry cannot be read (${DIRECTOR_MARK})" ;;
    esac
    return 1
  fi
  if director_marked GEMINI_WORKER; then
    [[ ${DIRECTOR_MARK} == GEMINI_WORKER ]] ||
      { DIRECTOR_WHY="the command's ancestry cannot be read (${DIRECTOR_MARK})"; return 1; }
    director_find && [[ ${DIRECTOR_KIND} == agy ]] ||
      { DIRECTOR_WHY="under a Gemini worker only its own agy session steers, and it is not the nearest harness here"; return 1; }
  fi
  [[ -r /proc/$$/stat ]] || ! director_marked CREW_WORKER ||
    { DIRECTOR_WHY="off Linux a worker steers nothing (${DIRECTOR_MARK}): its owner cannot be proven there"; return 1; }
}

# 0 when pid $1 is this user's, 1 when another user's, 2 when it is gone. Read from status, which names the real owner
# of a process that made itself non-dumpable (its other /proc entries then show root). The kernel builds a /proc file
# again at every seek, so a line-at-a-time read, which seeks back after each line, comes out torn when a field such as
# State changes width between lines; one read to the end never seeks, and sees one snapshot. Only a complete Uid line,
# four decimal fields and its newline, counts.
director_uid() {
  local s="" re=$'\nUid:\t([0-9]+)\t[0-9]+\t[0-9]+\t[0-9]+\n'
  IFS= read -r -d '' s 2> /dev/null < "/proc/$1/status"
  [[ ${s} =~ ${re} ]] || return 2
  [[ ${BASH_REMATCH[1]} == "${UID}" ]]
}

# DS_COMM, DS_PPID and DS_START of pid $1 (self: the calling shell, a subshell included). The stat line is split after
# its last ")": a comm may hold spaces or parens.
director_stat() {
  local s="" IFS=$' \t\n'
  DS_COMM="" DS_PPID="" DS_START=""
  IFS= read -r DS_COMM 2> /dev/null < "/proc/$1/comm" || return 1
  # To end of file, not of line: one snapshot (director_uid), and a comm may hold a newline.
  IFS= read -r -d '' s 2> /dev/null < "/proc/$1/stat"
  [[ ${s} == *") "* ]] || return 1
  s=${s##*) }
  # shellcheck disable=SC2086 # the fields after comm, split on spaces
  set -- ${s}
  DS_PPID=$2 DS_START=${20:-}
  [[ ${DS_PPID} =~ ^[0-9]+$ && ${DS_START} =~ ^[0-9]+$ ]]
}

# 0 when node or bun process $1 (runtime $2) runs Claude Code's npm entry point as its script, with DN_INDEX its argv
# index; 1 when it runs something else; 2 when that cannot be told (director_node_entry).
director_node_claude() {
  local -a argv=()
  local a
  while IFS= read -r -d '' a; do argv+=("${a}"); done 2> /dev/null < "/proc/$1/cmdline"
  director_node_entry "$2" "/proc/$1/cwd" ${argv[@]+"${argv[@]}"}
}

# Runtime $1 (node or bun), the dir $2 relative paths start from, and argv $3...: 0 when its script operand resolves to
# Claude Code's npm cli.js (an npm bin link names it), with DN_INDEX the operand's argv index. The operand is the first
# argument after "--", or after bun's "run" once. A runtime option before it may take the next argument as its value or
# leave no script at all (an eval), so then the operand is unsure, and any argument that could be Claude Code's entry
# point returns 2. 2 also for an empty argv, or an operand that names Claude Code but no longer resolves (an upgrade
# removed it); 1 otherwise. argv and the paths are read as they are now: a process can rewrite its own argv.
director_node_entry() {
  local rt=$1 cwd=$2 i j v unsure=0 sub=0
  shift 2
  local -a argv=("$@")
  DN_INDEX=0
  ((${#argv[@]})) || return 2
  for ((i = 1; i < ${#argv[@]}; i++)); do
    case ${argv[i]} in
      --) ((i += 1)); break ;;
      -*) unsure=1 ;;
      run) if [[ ${rt} == bun ]] && ((!sub)); then sub=1; else break; fi ;;
      *) break ;;
    esac
  done
  if ((!unsure)); then
    ((i < ${#argv[@]})) || return 1
    director_node_cli "${cwd}" "${argv[i]}"
    v=$?
    ((v)) || DN_INDEX=${i}
    return "${v}"
  fi
  # The argument at i, and any right after a "--", may be the operand whatever it looks like.
  for ((j = i; j < ${#argv[@]}; j++)); do
    ((j > i)) && [[ ${argv[j]} == -* && ${argv[j - 1]} != -- ]] && continue
    director_node_cli "${cwd}" "${argv[j]}"
    (($? == 1)) || return 2
  done
  return 1
}

# 0 when path $2 (relative to dir $1) resolves to Claude Code's npm cli.js; 2 when it names that file, or a bin link
# called claude, but does not resolve; 1 otherwise.
director_node_cli() {
  local a=$2 r
  [[ ${a} == /* ]] || a=$1/${a}
  r=$(readlink -e -- "${a}" 2> /dev/null) || r=""
  [[ ${r} == */@anthropic-ai/claude-code/cli.js ]] && return 0
  [[ -z ${r} && (${a} == */@anthropic-ai/claude-code/cli.js || ${a} == */claude) ]] && return 2
  return 1
}

# True when pid $2's executable is CLI $1's: the native codex binary, the native claude binary (named claude, or a
# version file under claude/versions/), or node/bun running Claude Code's npm entry point. A symlink named after the
# CLI that resolves to an interpreter fails; a copy of another binary under the CLI's name passes. That stops
# accidents, not a same-user process running unsandboxed, which could start the real CLI as well.
director_exe() {
  local x
  x=$(readlink "/proc/$2/exe" 2> /dev/null) || return 1
  # An executable replaced on disk while it runs (an upgrade) reads with this suffix.
  x=${x% (deleted)}
  case $1:${x##*/} in
    codex:codex | claude:claude | agy:agy) return 0 ;;
    claude:node | claude:bun) director_node_claude "$2" "${x##*/}" ;;
    claude:*) [[ ${x} == */claude/versions/* ]] ;;
    *) return 1 ;;
  esac
}

# Prints the rung pid $2's argv proves for CLI $1, read from after index $3 (Claude Code's entry point under node or
# bun, else 0). Options are read in order up to "--", and an option that takes a value (director_takes_value, or an
# attached or "=" form) consumes it, so a value or a prompt that looks like a flag never counts as one.
director_argv_rank() {
  local -a argv=()
  local a i v l=0
  [[ $1 == agy ]] && { director_agy_rank "$2"; return; }
  while IFS= read -r -d '' a; do argv+=("${a}"); done 2> /dev/null < "/proc/$2/cmdline"
  ((${#argv[@]})) || return 1
  # Index 0 holds what the root options set, 1 what the options of Codex's exec or review set.
  DA_SKIP=(0 0) DA_AFM=(0 0) DA_SANDBOX=("" "") DA_APPROVAL=("" "") DA_TUI_APPROVAL="" DA_MODE="" DA_SUB=-1
  for ((i = ${3:-0} + 1; i < ${#argv[@]}; i++)); do
    a=${argv[i]}
    [[ ${a} == -- ]] && break
    case $1:${a} in
      claude:--dangerously-skip-permissions | codex:--dangerously-bypass-approvals-and-sandbox) DA_SKIP[l]=1 ;;
      codex:--approve-for-me) DA_AFM[l]=1 ;;
      claude:--permission-mode=*) DA_MODE=${a#*=} ;;
      codex:--sandbox=*) director_codex_short "${l}" s "${a#*=}" ;;
      codex:--ask-for-approval=*) director_codex_short "${l}" a "${a#*=}" ;;
      codex:--config=*) director_codex_short "${l}" c "${a#*=}" ;;
      codex:-s?* | codex:-a?* | codex:-c?*) director_codex_short "${l}" "${a:1:1}" "${a:2}" ;;
      claude:--permission-mode | codex:-s | codex:--sandbox | codex:-a | codex:--ask-for-approval | codex:-c | \
        codex:--config)
        v=${argv[i + 1]:-}
        ((i++))
        case ${a} in
          --permission-mode) DA_MODE=${v} ;;
          --sandbox) director_codex_short "${l}" s "${v}" ;;
          --ask-for-approval) director_codex_short "${l}" a "${v}" ;;
          --config) director_codex_short "${l}" c "${v}" ;;
          *) director_codex_short "${l}" "${a:1:1}" "${v}" ;;
        esac
        ;;
      claude:-[!-]?*) director_claude_cluster "${a}" && ((i++)) ;;
      *:-*=*) ;;
      *:-*) director_takes_value "$1" "${a}" && ((i++)) ;;
      codex:*)
        # A subcommand may follow the TUI's optional prompt.
        if ((DA_SUB < 0 || DA_SUB == 3)); then
          director_codex_sub "${a}"
          v=$?
          ((DA_SUB < 0 || v != 3)) && DA_SUB=${v}
          ((DA_SUB == 0)) && l=1
        fi
        ;;
    esac
  done
  [[ $1 == claude ]] && { director_claude_rank; return; }
  director_codex_rank
}

# agy's rung from pid $1's argv: 3 only for --dangerously-skip-permissions given as an option, else 0. Options read as
# Claude Code's, with --conversation taking a value. What --permission-mode does to agy is unknown, so it proves
# nothing and voids the flag beside it.
director_agy_rank() {
  local -a argv=()
  local a i skip=0
  while IFS= read -r -d '' a; do argv+=("${a}"); done 2> /dev/null < "/proc/$1/cmdline"
  ((${#argv[@]})) || return 1
  for ((i = 1; i < ${#argv[@]}; i++)); do
    a=${argv[i]}
    case ${a} in
      --) break ;;
      --dangerously-skip-permissions) skip=1 ;;
      --permission-mode | --permission-mode=*) echo 0; return 0 ;;
      --conversation) ((i++)) ;;
      -*=*) ;;
      -[!-]?*) director_claude_cluster "${a}" && ((i++)) ;;
      -*) director_takes_value claude "${a}" && ((i++)) ;;
    esac
  done
  ((skip)) && echo 3 || echo 0
}

# Claude Code reads "-xyz" a letter at a time, and the first letter whose option takes a value takes the rest of the
# token, or the next argument when nothing is left: true in that last case.
director_claude_cluster() {
  local i
  for ((i = 1; i < ${#1}; i++)); do
    case ${1:i:1} in
      n) ((i == ${#1} - 1)); return ;;
      d | r | w) return 1 ;;
    esac
  done
  return 1
}

# A mode given beside the skip flag is taken, as the lower of the two.
director_claude_rank() {
  case ${DA_MODE} in
    plan) echo -1 ;;
    bypassPermissions) echo 3 ;;
    auto) echo 2 ;;
    acceptEdits) echo 1 ;;
    '') ((DA_SKIP[0])) && echo 3 || echo 0 ;;
    *) echo 0 ;;
  esac
}

# The rung of the DA_* arrays for Codex. -a reaches only the TUI, with or without a prompt or a resume (codex 0.177
# drops it before exec). exec's or review's own options replace the root's, so with both set the lower rung of the two
# is taken. Any other subcommand starts no session these flags describe: 0.
director_codex_rank() {
  local k0 k1
  ((DA_SUB == 2)) && { echo 0; return; }
  ((DA_SUB != 0)) && [[ -n ${DA_TUI_APPROVAL} ]] && director_codex_set a 0 "${DA_TUI_APPROVAL}"
  k0=$(director_codex_level 0)
  [[ ${DA_SKIP[1]}${DA_AFM[1]}${DA_SANDBOX[1]}${DA_APPROVAL[1]} == 00 ]] && { echo "${k0}"; return; }
  k1=$(director_codex_level 1)
  if [[ ${DA_SKIP[0]}${DA_AFM[0]}${DA_SANDBOX[0]}${DA_APPROVAL[0]} != 00 ]] && ((k0 < k1)); then k1=${k0}; fi
  echo "${k1}"
}

director_codex_level() {
  local l=$1
  if [[ ${DA_SANDBOX[l]} == read-only ]]; then
    echo -1
  elif ((DA_SKIP[l])) && [[ ${DA_SANDBOX[l]:-danger-full-access} == danger-full-access &&
    ${DA_APPROVAL[l]:-never} == never ]]; then
    echo 3
  elif ((DA_AFM[l])); then
    echo 2
  else
    case ${DA_SANDBOX[l]}:${DA_APPROVAL[l]} in
      danger-full-access:never) echo 3 ;;
      workspace-write:never) echo 1 ;;
      *) echo 0 ;;
    esac
  fi
}

# Classifies Codex's first positional $1 by return code: 0 exec or review, whose own options replace the root's; 1 a
# TUI subcommand; 2 any other subcommand; 3 a prompt to the TUI.
director_codex_sub() {
  case $1 in
    exec | e | review) return 0 ;;
    resume | fork) return 1 ;;
    agents | login | logout | mcp | mcp-server | plugin | app-server | remote-control | completion | update | doctor | \
      sandbox | debug | queue | archive | delete | migrate-rollouts | migrate-nfs-db | unarchive | exec-server | \
      features | help | apply | cloud) return 2 ;;
  esac
  return 3
}

# Codex's -s, -a or -c (level $1, letter $2) with value $3.
director_codex_short() {
  local v=${3#=}
  case $2 in
    s) director_codex_set s "$1" "${v}" ;;
    a) [[ -z ${DA_TUI_APPROVAL} || ${DA_TUI_APPROVAL} == "${v}" ]] && DA_TUI_APPROVAL=${v} || DA_TUI_APPROVAL=mixed ;;
    c) director_codex_kv "$1" "${v}" ;;
  esac
}

# Sets the sandbox ($1 s) or approval ($1 a) at level $2 to value $3, keeping the tighter of two sandbox values and
# marking two different approvals as mixed. A sandbox value spelled any other way (Codex decodes TOML escapes) counts
# as read-only, which no writer is started under.
director_codex_set() {
  local cur v=$3
  [[ $1 == s ]] && cur=${DA_SANDBOX[$2]} || cur=${DA_APPROVAL[$2]}
  [[ $1 != s || ${v} == workspace-write || ${v} == danger-full-access ]] || v=read-only
  if [[ -z ${cur} || ${cur} == "${v}" ]]; then
    cur=${v}
  elif [[ $1 == s ]]; then
    [[ ${cur} == read-only || ${v} == read-only ]] && cur=read-only || cur=workspace-write
  else
    cur=mixed
  fi
  if [[ $1 == s ]]; then DA_SANDBOX[$2]=${cur}; else DA_APPROVAL[$2]=${cur}; fi
}

# A -c key=value at level $1 that sets the sandbox or the approval policy. Codex trims both sides and drops a value's
# TOML quotes; a quoted key is not read as one, so what it sets never counts. A dotted key under approval_policy
# replaces the policy with a table (Codex's granular form), which proves nothing.
director_codex_kv() {
  local k=${2%%=*} v=${2#*=}
  [[ $2 == *=* ]] || return 0
  k=${k%"${k##*[![:space:]]}"} k=${k#"${k%%[![:space:]]*}"}
  v=${v%"${v##*[![:space:]]}"} v=${v#"${v%%[![:space:]]*}"}
  [[ ${v} == \"*\" || ${v} == \'*\' ]] && v=${v:1:${#v}-2}
  case ${k} in
    sandbox_mode) director_codex_set s "$1" "${v}" ;;
    approval_policy) director_codex_set a "$1" "${v}" ;;
    approval_policy.*) director_codex_set a "$1" mixed ;;
  esac
}

# True when option $2 of CLI $1 takes the next argument as its value: each CLI's --help, and for Claude Code the
# options its CLI reference documents that --help omits.
director_takes_value() {
  case $1:$2 in
    claude:--add-dir | claude:--advisor | claude:--agent | claude:--agents | claude:--allowedTools | \
      claude:--allowed-tools | claude:--correlation-id | claude:--metadata | claude:--ref | \
      claude:--append-subagent-system-prompt | claude:--append-subagent-system-prompt-file | \
      claude:--append-system-prompt | claude:--append-system-prompt-file | claude:--autocompact | claude:--betas | \
      claude:--channels | claude:--dangerously-load-development-channels | claude:--exec | claude:--max-turns | \
      claude:--teammate-mode | \
      claude:--debug-file | claude:--disallowedTools | claude:--disallowed-tools | claude:--effort | \
      claude:--environment | claude:--fallback-model | claude:--file | claude:--input-format | claude:--json-schema | \
      claude:--max-budget-usd | claude:--mcp-config | claude:--model | claude:-n | claude:--name | \
      claude:--output-format | claude:--permission-prompts | claude:--plugin-dir | claude:--plugin-url | \
      claude:--remote-control-session-name-prefix | claude:--session-id | claude:--setting-sources | \
      claude:--settings | claude:--system-prompt | claude:--system-prompt-file | claude:--system-prompt-snapshot | \
      claude:--tools) return 0 ;;
    codex:--enable | codex:--disable | codex:--remote | codex:--remote-auth-token-env | codex:--env | codex:-i | \
      codex:--image | codex:-m | codex:--model | codex:--local-provider | codex:-p | codex:--profile | codex:-C | \
      codex:--cd | codex:--add-dir | codex:--thread-source | codex:--cyber-access-program | codex:--output-schema | \
      codex:--color | codex:-o | codex:--output-last-message | codex:--base | codex:--commit | \
      codex:--title) return 0 ;;
  esac
  return 1
}
