# shellcheck shell=bash
# What `claude-usage run` does to the environment and argv before it execs claude, and `claude-usage prune`. Sourced by
# bin/claude-usage after lib/usage.sh and lib/consult.sh; it uses that script's ACCOUNTS_ROOT, MAIN_DIR, SESSION_ID_RE,
# session_homes, proc_start, newest_of, home_label, run_claude and die. Bash 3.2 syntax: claude-usage runs on stock macOS too.

# --resume <id> and --continue only see the sessions of the account claude runs
# on. Copies the newest copy of the session into <home> unless <home> already
# holds it, and turns --continue into --resume <id>; leaves argv in RUN_ARGS.
# Transcripts only grow, so a copy on <home> that is not a prefix of the newer
# one holds turns that exist nowhere else and is kept. The sidecar dir goes
# first: a cut-short copy leaves <home>'s transcript older, and the next run
# copies again.
carry_session() {
  local home=$1 i id="" at=-1 key h f src dst tmp="" files=()
  shift
  RUN_ARGS=("$@")
  for ((i = 0; i < $#; i++)); do
    case ${RUN_ARGS[i]} in
      --) break ;;
      --resume | -r) id=${RUN_ARGS[i + 1]:-} ;;
      --resume=*) id=${RUN_ARGS[i]#--resume=} ;;
      --continue | -c) at=${i} ;;
    esac
  done
  if [[ ${id} =~ ${SESSION_ID_RE} ]]; then
    at=-1
    files=("${home}"/projects/*/"${id}".jsonl)
    while IFS= read -r h; do
      [[ ${h} == "${home}" ]] || files+=("${h}"/projects/*/"${id}".jsonl)
    done < <(session_homes)
  elif ((at >= 0)); then
    # Claude Code truncates and hashes keys over 200 characters; those are left
    # to its own lookup on this account.
    key=$(pwd -P)
    key=${key//[^A-Za-z0-9]/-}
    ((${#key} > 200)) && return 0
    while IFS= read -r h; do
      for f in "${h}/projects/${key}"/*.jsonl; do
        [[ $(basename "${f}" .jsonl) =~ ${SESSION_ID_RE} ]] || continue
        if [[ ${h} == "${home}" ]]; then files=("${f}" ${files[@]+"${files[@]}"}); else files+=("${f}"); fi
      done
    done < <(session_homes)
  fi
  ((${#files[@]})) || return 0
  src=$(newest_of "${files[@]}") || return 0
  [[ ${src} == "${home}"/* ]] && return 0
  id=$(basename "${src}" .jsonl)
  ((at >= 0)) && RUN_ARGS=("${RUN_ARGS[@]:0:at}" --resume "${id}" "${RUN_ARGS[@]:at+1}")
  dst="${home}/projects/$(basename "$(dirname "${src}")")"
  if [[ -f ${dst}/${id}.jsonl ]] && ! head -c "$(wc -c < "${dst}/${id}.jsonl")" "${src}" | cmp -s - "${dst}/${id}.jsonl"; then
    printf 'claude-usage: kept session %s as it is here: it has turns the newer copy on %s lacks\n' \
      "${id:0:8}" "$(home_label "${src}")" >&2
    return 0
  fi
  if ! mkdir -p "${dst}" ||
    { [[ -d ${src%.jsonl} ]] && ! { mkdir -p "${dst}/${id}" && cp -Rp "${src%.jsonl}/." "${dst}/${id}/"; }; } ||
    ! { tmp=$(mktemp "${dst}/.${id}.XXXXXX") && cp -p "${src}" "${tmp}" && mv -f "${tmp}" "${dst}/${id}.jsonl"; }; then
    [[ -n ${tmp} ]] && rm -f "${tmp}"
    die "could not copy session ${id} into $(home_label "${home}/")"
  fi
  printf 'claude-usage: carried session %s from %s\n' "${id:0:8}" "$(home_label "${src}")" >&2
}

# Free space under ~/.cache below which a launch warns: about 1.5 times what both prune windows (30 days of consults,
# 14 of Claude scratch) grew to at the measured rate, so one more window could fill the disk.
DURABLE_FLOOR_KIB=$((10 * 1024 * 1024))

claude_tmp_root() { printf '%s' "${HOME%/}/.cache/claude-tmp"; }

# True only on a definite "loggedIn": false from ~/.claude: a check that fails or times out proves nothing.
slot_out() { [[ $(run_claude "${MAIN_DIR}" auth status --json 2> /dev/null) == *'"loggedIn": false'* ]]; }

# True when ACCOUNTS_ROOT is the default roster, ~/.claude-accounts, compared physically when it exists.
claude_default_roster() {
  local d="${HOME}/.claude-accounts"
  [[ ${ACCOUNTS_ROOT} == "${d}" ]] && return 0
  [[ -d ${d} ]] && [[ $(cd -P -- "${d}" 2> /dev/null && pwd -P) == "${ACCOUNTS_ROOT}" ]]
}

# Points CLAUDE_CODE_TMPDIR at the managed root so a session's scratch survives a restart. Another roster drops a value
# naming it: its prune cannot see that roster's sessions. Only with a private XDG_RUNTIME_DIR, where Claude then keeps
# its peer socket; without one the socket would follow CLAUDE_CODE_TMPDIR, out of its peers' sight. Stderr only.
claude_tmp_env() {
  local r x=${XDG_RUNTIME_DIR:-} p t=${CLAUDE_CODE_TMPDIR:-}
  [[ ${HOME:-} == /* ]] || return 0
  r=$(claude_tmp_root)
  while [[ $t == ?*/ ]]; do t=${t%/}; done
  if [[ -n ${CLAUDE_CODE_TMPDIR+set} ]]; then
    claude_default_roster || [[ -z ${t} || (${t} != "${r}" && ! ${t} -ef ${r}) ]] && return 0
    unset CLAUDE_CODE_TMPDIR
    printf 'claude-usage: dropped CLAUDE_CODE_TMPDIR: %s holds the default roster'"'"'s sessions only\n' "${r}" >&2
    return 0
  fi
  claude_default_roster && [[ ${x} == /* && -w ${x} ]] && consult_private "${x}" || return 0
  [[ ! -e ${x}/cc-socks && ! -L ${x}/cc-socks ]] || consult_private "${x}/cc-socks" || return 0
  mkdir -p -- "${HOME%/}/.cache" 2> /dev/null
  mkdir -m 700 -- "${r}" 2> /dev/null
  if ! consult_private "${r}" || ! p=$(cd -P -- "${r}" && pwd -P); then
    printf 'claude-usage: %s must be a directory of yours, mode 700, with no ACL: the temp dir stays\n' "${r}" >&2
    return 0
  fi
  # A socket path must fit in about 104 bytes; Claude adds about 20 to its temp dir.
  (($(printf '%s' "${p}" | wc -c) <= 80)) && export CLAUDE_CODE_TMPDIR="${p}"
}

# One stderr line when the filesystem holding ~/.cache has less than DURABLE_FLOOR_KIB free.
durable_space_warn() {
  local d="${HOME%/}/.cache" w f kib=""
  [[ -d ${d} ]] || d=${HOME}
  read -r -a f <<< "$(df -Pk -- "${d}" 2> /dev/null | sed -n 2p)"
  # The first total, used, available, N% run followed by the absolute mount point: a device name may hold spaces,
  # numbers, a % or such a run itself. Available is negative on a disk filled past its reserve.
  for ((w = 3; w < ${#f[@]} - 1; w++)); do
    [[ ${f[w]} =~ ^[0-9]+%$ && ${f[w + 1]} == /* && ${f[w - 1]} =~ ^-?[0-9]+$ && ${f[w - 2]} =~ ^[0-9]+$ &&
      ${f[w - 3]} =~ ^[0-9]+$ ]] && { kib=${f[w - 1]}; break; }
  done
  [[ -n ${kib} ]] && ((kib < DURABLE_FLOOR_KIB)) || return 0
  printf 'claude-usage: %d MiB free under %s, below the %d GiB floor: see claude-usage prune\n' \
    $((kib / 1024)) "${HOME%/}/.cache" $((DURABLE_FLOOR_KIB / 1048576)) >&2
}

# Sets LIVE_SIDS to the session ids that live processes register in sessions/*.json under every config dir. Fails, with
# one stderr line, when a registry cannot be read whole: a session it hides could be live.
claude_live_sids() {
  local h f out pid start sid now
  LIVE_SIDS=""
  command -v jq > /dev/null || { echo "claude-usage: jq is missing, so no Claude dir is pruned" >&2; return 1; }
  # A dir that exists but cannot be both listed and searched would hide what it holds.
  if [[ -e ${ACCOUNTS_ROOT} && ! (-r ${ACCOUNTS_ROOT} && -x ${ACCOUNTS_ROOT}) ]]; then
    echo "claude-usage: cannot list ${ACCOUNTS_ROOT}, so no Claude dir is pruned" >&2
    return 1
  fi
  while IFS= read -r h; do
    [[ ! -e ${h} || -x ${h} ]] || { echo "claude-usage: cannot search ${h}, so no Claude dir is pruned" >&2; return 1; }
    [[ -e ${h}/sessions || -L ${h}/sessions ]] || continue
    [[ -r ${h}/sessions && -x ${h}/sessions ]] || { echo "claude-usage: cannot list ${h}/sessions, so no Claude dir is pruned" >&2; return 1; }
    for f in "${h}"/sessions/*.json; do
      [[ -f ${f} && ! -L ${f} ]] || continue
      if ! out=$(jq -r '(.pid // ""), (.procStart // ""), (.sessionId // "")' "${f}" 2> /dev/null); then
        echo "claude-usage: cannot read ${f}, so no Claude dir is pruned" >&2
        return 1
      fi
      { IFS= read -r pid; IFS= read -r start; IFS= read -r sid; } <<< "${out}"
      [[ -n ${pid} && -n ${start} ]] || { echo "claude-usage: ${f} has no pid and procStart, so no Claude dir is pruned" >&2; return 1; }
      [[ ${pid} =~ ^[0-9]+$ ]] || continue
      # One reading decides: a second one could see a start time the first missed. A live pid whose start time cannot
      # be read could be this very session; one that started at another time is a reused pid.
      now=$(proc_start "${pid}")
      if [[ -z ${now} ]]; then
        kill -0 "${pid}" 2> /dev/null && { echo "claude-usage: cannot read the start time of live pid ${pid}, so no Claude dir is pruned" >&2; return 1; }
        continue
      fi
      [[ ${now} == "$(tr -s ' ' <<< "${start}" | sed 's/^ //;s/ $//')" ]] || continue
      [[ ${sid} =~ ${SESSION_ID_RE} ]] || { echo "claude-usage: live ${f} has no session id, so no Claude dir is pruned" >&2; return 1; }
      LIVE_SIDS="${LIVE_SIDS}${sid}"$'\n'
    done
  done < <(session_homes)
}

# Prints each Claude session dir under the managed root, <root>/claude-<uid>/<slug>/<session id>, with nothing in it
# touched for 14 days and no live session registering its id; when $1 is 1, removes it after reading the live sessions
# again, and prints it after, as consult_prune does. Every level must be a real dir. Returns 1 when a removal fails, 2
# when the root is unsafe.
claude_prune() {
  local r u s d f g rc=0
  r=$(claude_tmp_root)
  [[ ${HOME:-} == /* ]] || { echo "ERROR: HOME is not an absolute path: ${HOME:-}" >&2; return 2; }
  claude_default_roster || { echo "claude-usage: Claude dirs are pruned on the default roster only" >&2; return 0; }
  [[ -e ${r} || -L ${r} ]] || return 0
  consult_private "${r}" || { echo "ERROR: ${r} must be a directory of yours, mode 700, with no ACL" >&2; return 2; }
  r=$(cd -P -- "${r}" && pwd -P) || { echo "ERROR: cannot enter ${r}" >&2; return 2; }
  u="${r}/claude-$(id -u)"
  [[ -d ${u} && ! -L ${u} ]] && claude_live_sids || return 0
  for s in "${u}"/*; do
    [[ -d ${s} && ! -L ${s} ]] || continue
    g=0
    for d in "${s}"/*; do
      [[ -d ${d} && ! -L ${d} && ${d##*/} =~ ${SESSION_ID_RE} ]] || continue
      f=$(find -P "${d}" -mmin -20160 -print -quit 2> /dev/null) && [[ -z ${f} ]] || continue
      [[ $'\n'${LIVE_SIDS} == *$'\n'"${d##*/}"$'\n'* ]] && continue
      if (($1)); then
        claude_live_sids || return "${rc}"
        [[ $'\n'${LIVE_SIDS} == *$'\n'"${d##*/}"$'\n'* ]] && continue
      fi
      if (($1)); then rm -rf -- "${d}" && g=1 || { rc=1; continue; }; fi
      printf '%s\n' "${d}"
    done
    if ((g)); then rmdir -- "${s}" 2> /dev/null; fi
  done
  return "${rc}"
}

# Exit 1 when a removal fails, 2 when a root is unsafe.
cmd_prune() {
  local del=0 rc=0 s=0
  if (($# > 1)) || [[ $# -eq 1 && $1 != --delete ]]; then die "usage: claude-usage prune [--delete]"; fi
  (($#)) && del=1
  consult_prune 30 "${del}" || rc=$?
  claude_prune "${del}" || s=$?
  exit $((s > rc ? s : rc))
}
