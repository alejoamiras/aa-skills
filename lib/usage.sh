# shellcheck shell=bash
# Helpers bin/claude-usage, bin/codex-usage and bin/gemini-usage share; each sources this file, so it must run on
# bash 3.2 (stock macOS). The sourcing tool sets TOOL, MAIN_DIR, ACCOUNTS_ROOT, LABELS_FILE, CACHE_DIR, LOCK_DIR,
# NEVER, RESERVED (selector words no account may be named), RESERVED_IN (where they select) and SNAPSHOTS
# (the cache files a rename voids), and defines die, valid_name and account_rows; slot_out also calls claude-usage's
# run_claude or codex-usage's rpc_probe and JQ_PARSE.

# shellcheck disable=SC2034 # the tools read these
if [[ -t 1 ]]; then
  BOLD=$'\033[1m'; DIM=$'\033[2m'; RED=$'\033[31m'; YEL=$'\033[33m'
  GRN=$'\033[32m'; RST=$'\033[0m'
else
  BOLD=''; DIM=''; RED=''; YEL=''; GRN=''; RST=''
fi

# Directory key -> display label. The slot is always "main": its display name
# comes from the roster account matched to it, never from an alias.
label_for() {
  local key="$1" k v
  [[ ${key} == main ]] && { printf 'main'; return; }
  if [[ -f ${LABELS_FILE} ]]; then
    while IFS='=' read -r k v || [[ -n ${k} ]]; do
      [[ ${k} == "${key}" && -n ${v} ]] && { printf '%s' "${v}"; return; }
    done < "${LABELS_FILE}"
  fi
  printf '%s' "${key}"
}

# Display label -> directory key. Falls through unchanged so every command
# accepts either name.
key_for() {
  local want="$1" k v
  if [[ -f ${LABELS_FILE} ]]; then
    while IFS='=' read -r k v || [[ -n ${k} ]]; do
      [[ ${k} == main ]] && continue   # a pre-roster alias for the slot; ignored
      [[ ${v} == "${want}" && -n ${k} ]] && { printf '%s' "${k}"; return; }
    done < "${LABELS_FILE}"
  fi
  printf '%s' "${want}"
}

# True only on a definite logged-out answer from the slot: a check that fails or times out proves nothing. Asked once
# per process, so a second check that times out cannot undo the first's answer.
SLOT_OUT=""
slot_out() {
  if [[ -z ${SLOT_OUT} ]]; then
    case ${TOOL} in
      claude-usage) [[ $(run_claude "${MAIN_DIR}" auth status --json 2> /dev/null) == *'"loggedIn": false'* ]] ;;
      codex-usage) [[ $(rpc_probe "${MAIN_DIR}" | jq -r -s "${JQ_PARSE}" 2> /dev/null | cut -f9) == loggedout ]] ;;
      *) false ;;
    esac && SLOT_OUT=1 || SLOT_OUT=0
  fi
  ((SLOT_OUT))
}

# Exits 1 when the probes left no row to show; $1 is the command that logs into the slot. Every account but a logged-out
# slot probes to a row, so with an account to probe, the slot is why.
die_no_rows() {
  [[ -n $(account_rows) ]] || die "no accounts found. Add one: ${TOOL} add <name>"
  die "no accounts to show: nothing logged into ~/${MAIN_DIR##*/} — run: $1, or ${TOOL} add <name>"
}

resolve_dir() {
  local key; key=$(key_for "$1")
  valid_name "${key}" || die "invalid account name: $1"
  [[ ${key} == main ]] && { printf '%s' "${MAIN_DIR}"; return 0; }
  [[ -d ${ACCOUNTS_ROOT}/${key} ]] || die "unknown account: $1 (try: ${TOOL} list)"
  printf '%s' "${ACCOUNTS_ROOT}/${key}"
}

refuse_reserved() {
  local r
  [[ $1 == main ]] && die "'main' is reserved for ~/${MAIN_DIR##*/}"
  for r in "${RESERVED[@]}"; do
    [[ $1 == "${r}" ]] && die "'$1' is reserved: it means \"pick for me\" in ${RESERVED_IN}"
  done
  return 0
}

# Remove one mapping by exact key match, never by pattern.
drop_label() {
  local key="$1" line tmp
  [[ -f ${LABELS_FILE} ]] || return 0
  tmp="${LABELS_FILE}.$$"
  : > "${tmp}"
  while IFS= read -r line || [[ -n ${line} ]]; do
    [[ ${line} == "${key}="* ]] && continue
    printf '%s\n' "${line}" >> "${tmp}"
  done < "${LABELS_FILE}"
  mv -f "${tmp}" "${LABELS_FILE}"
}

cmd_rename() {
  local old="${1:-}" new="${2:-}" key line tmp taken
  [[ -n ${old} && -n ${new} ]] || die "usage: ${TOOL} rename <current-name> <new-name>"
  valid_name "${new}" || die "invalid name: ${new} (letters, digits, . _ - only; no leading dot)"

  key=$(key_for "${old}")
  [[ ${key} == main ]] && die "main is the ~/${MAIN_DIR##*/} slot, not an account: it takes the name of the roster account logged into it (${TOOL} add <name>)"
  [[ -d ${ACCOUNTS_ROOT}/${key} ]] || die "unknown account: ${old} (try: ${TOOL} list)"
  refuse_reserved "${new}"
  taken=$(key_for "${new}")
  [[ ${taken} != "${key}" && -d ${ACCOUNTS_ROOT}/${taken} ]] &&
    die "name already in use: ${new}"

  mkdir -p "${ACCOUNTS_ROOT}"
  tmp="${LABELS_FILE}.$$"
  : > "${tmp}"
  if [[ -f ${LABELS_FILE} ]]; then
    while IFS= read -r line || [[ -n ${line} ]]; do
      [[ ${line} == "${key}="* ]] && continue
      printf '%s\n' "${line}" >> "${tmp}"
    done < "${LABELS_FILE}"
  fi
  [[ ${new} != "${key}" ]] && printf '%s=%s\n' "${key}" "${new}" >> "${tmp}"
  mv -f "${tmp}" "${LABELS_FILE}"

  rm -f "${SNAPSHOTS[@]}"   # the cached rows carry the old name
  printf '%s → %s\n' "${old}" "${new}"
}

# Seconds since a file or dir was written, or NEVER when there is none.
file_age() {
  local mt now
  [[ -e $1 ]] || { printf '%s' "${NEVER}"; return; }
  # `stat -f` means "format" to BSD stat and "filesystem" to GNU stat, so the
  # wrong one returns junk instead of failing. Validate rather than trust.
  mt=$(stat -c %Y "$1" 2> /dev/null)
  [[ ${mt} =~ ^[0-9]+$ ]] || mt=$(stat -f %m "$1" 2> /dev/null)
  [[ ${mt} =~ ^[0-9]+$ ]] || { printf '%s' "${NEVER}"; return; }
  now=$(date +%s)
  printf '%s' "$((now - mt))"
}

# One mkdir(2): uutils mkdir 0.10.0 (Ubuntu 26.04) tells both sides of a creation race they won. With no
# /usr/bin/perl it is mkdir(1), exclusive on BSD, GNU and BusyBox. An inherited PERL5OPT could skip the -e.
claim_dir() {
  if [[ -x /usr/bin/perl ]]; then PERL5OPT='' /usr/bin/perl -e 'mkdir $ARGV[0] or exit 1' -- "$1"; else mkdir "$1"; fi
}

# Drop the lock only while we still hold it: one stolen after a stall belongs
# to another process now.
release_lock() {
  [[ $(cat "${LOCK_DIR}/pid" 2> /dev/null) == "$$" ]] && rm -rf "${LOCK_DIR}"
  return 0
}

# The refresh lock, released on exit; 1 when another refresher holds it. The claim is exclusive, so of
# the N agents that may fire a refresh at once exactly one proceeds; the rest return at once rather than
# stampeding the accounts with duplicate probes.
take_refresh_lock() {
  mkdir -p "${CACHE_DIR}"
  if ! claim_dir "${LOCK_DIR}" 2> /dev/null; then
    local holder aged capped grave
    holder=$(cat "${LOCK_DIR}/pid" 2> /dev/null)
    [[ -n $(find "${LOCK_DIR}" -maxdepth 0 -mmin +5 2> /dev/null) ]] && aged=1 || aged=""
    # A recycled pid could otherwise keep a dead lock alive forever, so age
    # eventually wins regardless of liveness.
    [[ -n $(find "${LOCK_DIR}" -maxdepth 0 -mmin +30 2> /dev/null) ]] && capped=1 || capped=""
    if [[ -z ${capped} ]]; then
      [[ ${holder} =~ ^[0-9]+$ ]] && kill -0 "${holder}" 2> /dev/null && return 1
      [[ -n ${aged} ]] || return 1
    fi
    # Claim the stale lock by renaming it: of the racers renaming this one lock, exactly one succeeds
    # and the rest back off. A racer that judged it stale before another reclaimed it renames that
    # fresh lock instead, so refreshers can overlap.
    grave="${LOCK_DIR}.dead.$$"
    mv "${LOCK_DIR}" "${grave}" 2> /dev/null || return 1
    rm -rf "${grave}"
    claim_dir "${LOCK_DIR}" 2> /dev/null || return 1
  fi
  printf '%s' "$$" > "${LOCK_DIR}/pid"
  trap 'release_lock' EXIT
  # A racer may have stolen and recreated the lock since our claim: whoever wrote the pid last owns
  # it, and a steal after this check goes unseen.
  [[ $(cat "${LOCK_DIR}/pid" 2> /dev/null) == "$$" ]] || return 1
  rm -rf "${LOCK_DIR:?}".dead.* 2> /dev/null   # graves from refreshers that died mid-steal
  return 0
}

# Headroom, not consumption: red is the "about to be cut off" band. "-" (not reported) and "?"
# (unreadable) are dimmed as they are.
paint_left() {
  local left="$1" colour
  [[ ${left} == "-" || ${left} == "?" ]] && { printf '%s%s%s' "${DIM}" "${left}" "${RST}"; return; }
  if   ((left <= 15)); then colour="${RED}"
  elif ((left <= 50)); then colour="${YEL}"
  else                      colour="${GRN}"
  fi
  printf '%s%s%%%s' "${colour}" "${left}" "${RST}"
}

# Pad a cell to a visible width: printf's %-Ns counts ANSI escapes as
# characters, so colour + %-Ns silently shreds the column alignment.
pad_cell() {
  local painted="$1" plain="$2" width="$3" align="$4" pad
  pad=$((width - ${#plain}))
  ((pad < 0)) && pad=0
  if [[ ${align} == right ]]; then
    printf '%*s%s' "${pad}" "" "${painted}"
  else
    printf '%s%*s' "${painted}" "${pad}" ""
  fi
}

# Horizontal border: corner chars, then one width per column.
hrule() {
  local l="$1" m="$2" r="$3"; shift 3
  local out="${l}" w first=1 i
  for w in "$@"; do
    ((first)) || out+="${m}"
    first=0
    for ((i = 0; i < w + 2; i++)); do out+="─"; done
  done
  printf '%s%s\n' "${out}" "${r}"
}

jq_str() {
  printf '%s' "$1" | tr -d '\000-\037' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

# How a reset reads: "relative" is the time left (1d6h), "exact" a date and time. --exact sets it.
TIMES=relative

# Reads --exact, given first or after table, best or statusline. Status 0 when it came first, for the
# caller to shift it away.
exact_flag() {
  case "${1:-} ${2:-}" in
    "--exact "*) TIMES=exact; return 0 ;;
    "table --exact" | "best --exact" | "statusline --exact") TIMES=exact ;;
  esac
  return 1
}

# <seconds> as 3d4h, 2h13m, 7m or <1m, "now" when not positive. It reads no clock: a caller that judged a moment
# against its own read formats from that read with this, not with until_reset or elapsed.
span() {
  local d h m
  (($1 > 0)) || { printf 'now'; return; }
  d=$(($1 / 86400)); h=$((($1 % 86400) / 3600)); m=$((($1 % 3600) / 60))
  if   ((d > 0)); then printf '%dd%dh' "${d}" "${h}"
  elif ((h > 0)); then printf '%dh%dm' "${h}" "${m}"
  elif ((m > 0)); then printf '%dm' "${m}"
  else                 printf '<1m'
  fi
}

# Compact time until <epoch>: 3d4h, 2h13m, 7m, <1m, now; "-" for anything but an epoch.
until_reset() {
  [[ $1 =~ ^[0-9]+$ ]] || { printf -- '-'; return; }
  span "$(( $1 - $(date +%s) ))"
}

# Elapsed since <epoch>, in until_reset's compact format.
elapsed() { span "$(( $(date +%s) - $1 ))"; }

# The same inside a sentence: "in 3d4h", or "now" once it has passed.
in_reset() {
  local t; t=$(until_reset "$1")
  if [[ ${t} == now || ${t} == "-" ]]; then printf '%s' "${t}"; else printf 'in %s' "${t}"; fi
}

# Epoch -> formatted date. GNU first: GNU's -r reads a FILE's mtime, so a file
# named like the number would answer for it.
fmt_epoch() { date -d "@$1" "+$2" 2> /dev/null || date -r "$1" "+$2" 2> /dev/null; }

# The same in the CLI's spelling of a time: lowercase am/pm, ":00" dropped ("5pm", "5:30pm").
fmt_clock() { fmt_epoch "$1" "$2" | sed -E -e 's/AM$/am/' -e 's/PM$/pm/' -e 's/:00(am|pm)$/\1/'; }

# Epoch -> its wall time in this machine's zone: the time alone when it falls today ("5:30pm"),
# with the day otherwise ("Oct 12 5:30pm").
clock_when() {
  if [[ $(fmt_epoch "$1" '%F') == "$(date '+%F')" ]]; then fmt_clock "$1" '%-I:%M%p'; else fmt_clock "$1" '%b %-d %-I:%M%p'; fi
}
