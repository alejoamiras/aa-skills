# shellcheck shell=bash
# Offers Google's newer agy when the owner starts a bare tui, at most once a day, and on a yes installs it beside the
# pinned one and switches the pin with one rename. worker-gemini.sh sources this inside a subshell and ignores its
# status, so agy starts either way, and a failure before the switch leaves the pin as it was.

AUP_MANIFEST="https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_"
AUP_URL_RE='^https://storage\.googleapis\.com/antigravity-public/antigravity-cli/[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*\.tar\.gz$'
AUP_VERSION_RE='^(0|[1-9][0-9]{0,5})(\.(0|[1-9][0-9]{0,5})){1,3}$'
AUP_TOOLS=/usr/bin:/bin
AUP_MANIFEST_CAP=65536
AUP_ARCHIVE_CAP=1073741824
AUP_BIN_CAP=1073741824

# No HOME and a fixed PATH, so no ~/.curlrc, ~/.jq, TAR_OPTIONS or caller PATH steers a tool; fd 3 is the terminal.
aup_t() { /usr/bin/env -i PATH="${AUP_TOOLS}" LC_ALL=C "$@" 3<&-; }

aup_size() {
  local s
  s=$(aup_t stat -c %s -- "$1") && printf '%s' "${s}"
}

# $1 a dir that is not a link, of this user, with none of the mode bits $2 (octal).
aup_dir() {
  local s
  [[ -d $1 && ! -L $1 ]] && s=$(aup_t stat -c '%u %a' -- "$1") && [[ ${s%% *} == "${UID}" ]] && ((!(8#${s#* } & 8#$2)))
}

# The status of the one response a header dump holds: no redirect is followed.
aup_code() {
  local l=""
  { IFS= read -r l < "$1"; } 2> /dev/null
  [[ ${l} =~ ^HTTP/[0-9.]+\ ([0-9]{3}) ]] && printf '%s' "${BASH_REMATCH[1]}"
}

aup_pin_path() {
  local l
  { IFS= read -r l < "${AUP_A}/gemini-agy"; } 2> /dev/null && [[ ${l} == path=/* ]] && printf '%s' "${l#path=}"
}

# A rename can land before a pending signal's trap runs, so the pin, not a flag, says whether the candidate is live.
aup_cleanup() {
  local live
  ((${#AUP_TEMPS[@]} == 0)) || aup_t rm -rf -- "${AUP_TEMPS[@]}"
  [[ -n ${AUP_CAND} ]] && live=$(aup_pin_path) && [[ ${live} != "${AUP_CAND}/agy" ]] && aup_t rm -rf -- "${AUP_CAND}"
  return 0
}

# Group write is allowed on the dirs this shares, as umask 002 with a private group makes them; the dirs it makes are
# its own alone.
aup_paths() {
  local home=${HOME%"${HOME##*[!/]}"} pw
  pw=$(aup_t getent passwd "${UID}") || return 1
  pw=${pw#*:*:*:*:*:}
  [[ -n ${home} && ${home} == "${pw%:*}" ]] || return 1
  AUP_HOME=${home}
  AUP_C=$(cd -P -- "${home}/.cache/gemini-worker" 2> /dev/null && pwd -P) && aup_dir "${AUP_C}" 002 || return 1
  aup_t mkdir -m 700 -- "${AUP_C}/.locks" 2> /dev/null
  aup_dir "${AUP_C}/.locks" 022 || return 1
  AUP_A=$(cd -P -- "${home}/.agents" 2> /dev/null && pwd -P) && aup_dir "${AUP_A}" 002
}

# Worker names cannot start with a dot, so this lock never meets a worker's.
aup_lock() {
  { exec 4>> "${AUP_C}/.locks/.agy-update"; } 2> /dev/null && aup_t flock -n 4
}

# Leftovers of a run that was killed: only names this file makes, under the lock.
aup_sweep() {
  local f
  for f in "$@"; do
    [[ ${f##*/} =~ ^\.(agy-dl|agy-update|gemini-agy|agy)\.[A-Za-z0-9]{6}$ && ${f} != "${AUP_DL}" ]] &&
      aup_t rm -rf -- "${f}"
  done
  return 0
}

# Sets AUP_CHECKED and AUP_DECL (version -> epoch).
aup_state_read() {
  local now=$1 f="${AUP_C}/.agy-update" s l v t
  AUP_CHECKED=0
  AUP_DECL=()
  [[ -f ${f} && ! -L ${f} && -r ${f} ]] && s=$(aup_size "${f}") && ((s <= 65536)) || return 0
  while IFS= read -r l || [[ -n ${l} ]]; do
    if [[ ${l} =~ ^checked\ ([1-9][0-9]{0,11})$ ]]; then
      t=${BASH_REMATCH[1]}
      ((t <= now)) && AUP_CHECKED=${t}
    elif [[ ${l} =~ ^declined\ ([0-9.]+)\ ([1-9][0-9]{0,11})$ ]]; then
      v=${BASH_REMATCH[1]} t=${BASH_REMATCH[2]}
      [[ ${v} =~ ${AUP_VERSION_RE} ]] || { AUP_CHECKED=0 AUP_DECL=(); return 0; }
      ((t <= now && now - t < 604800)) && AUP_DECL[${v}]=${t}
    else
      AUP_CHECKED=0 AUP_DECL=()
      return 0
    fi
  done < "${f}"
}

# $2, when given, is declined now. One write whose status is checked, then one rename.
aup_state_write() {
  local now=$1 tmp v body
  [[ -n ${2:-} ]] && AUP_DECL[$2]=${now}
  printf -v body 'checked %s\n' "${now}"
  for v in "${!AUP_DECL[@]}"; do printf -v body '%sdeclined %s %s\n' "${body}" "${v}" "${AUP_DECL[${v}]}"; done
  tmp=$(aup_t mktemp -- "${AUP_C}/.agy-update.XXXXXX") || return 1
  AUP_TEMPS+=("${tmp}")
  printf '%s' "${body}" 2> /dev/null > "${tmp}" && aup_t mv -Tf -- "${tmp}" "${AUP_C}/.agy-update"
}

# The pin under the engine's rule (openPinned in engines/agy.ts), plus a canonical label to compare: AUP_OLD the
# label, AUP_SUM the hash of the very bytes parsed, so the commit's re-read compares against the pin that was offered on.
aup_pin_read() {
  local f="${AUP_A}/gemini-agy" s c="" re=$'^path=(/[^\n]*)\nsha256=([0-9a-f]{64})\nversion=([^\n]+)\n?$'
  [[ -f ${f} && ! -L ${f} && -r ${f} ]] && s=$(aup_t stat -c '%u %a %s' -- "${f}") || return 1
  read -r -a s <<< "${s}"
  [[ ${s[0]} == "${UID}" ]] && ((!(8#${s[1]} & 8#022) && s[2] <= 4096)) || return 1
  IFS= read -r -d '' c < "${f}"
  [[ ${c} =~ ${re} ]] || return 1
  AUP_OLD=${BASH_REMATCH[3]}
  [[ ${AUP_OLD} =~ ${AUP_VERSION_RE} ]] || return 1
  AUP_SUM=$(printf '%s' "${c}" | aup_t sha256sum) && AUP_SUM=${AUP_SUM%% *}
}

# AUP_NEW, AUP_URL and AUP_SHA from Google's manifest. A network failure stays silent; an answer that is not one
# readable release prints one line.
aup_manifest() {
  local t rc m n out re=$'^([^\n]+)\n([^\n]+)\n([^\n]+)$'
  case $(aup_t uname -m) in
    x86_64) AUP_ARCH=amd64 AUP_ELF=3e00 ;;
    aarch64) AUP_ARCH=arm64 AUP_ELF=b700 ;;
    *) return 1 ;;
  esac
  t=$(aup_t mktemp -d -- "${AUP_C}/.agy-dl.XXXXXX") || return 1
  AUP_TEMPS+=("${t}") AUP_DL=${t}
  aup_t curl -q -s --proto =https --connect-timeout 3 --max-time 5 --max-filesize "${AUP_MANIFEST_CAP}" \
    -D "${t}/h" -o - "${AUP_MANIFEST}${AUP_ARCH}.json" 2> /dev/null |
    aup_t head -c $((AUP_MANIFEST_CAP + 1)) > "${t}/m"
  rc=("${PIPESTATUS[@]}")
  # 23: head closed the pipe at the cap; 63: --max-filesize. Both are judged by size below.
  [[ ${rc[0]} =~ ^(0|23|63)$ && ${rc[1]} == 0 ]] && m=$(aup_code "${t}/h") || return 1
  [[ ${m} == 200 ]] || { printf 'agy update: the release list answered HTTP %s\n' "${m}" >&2; return 1; }
  if [[ ${rc[0]} != 0 ]] || ! n=$(aup_size "${t}/m") || ((n > AUP_MANIFEST_CAP)); then
    printf 'agy update: the release list is over %s bytes\n' "${AUP_MANIFEST_CAP}" >&2
    return 1
  fi
  out=$(aup_t jq -r -s -e 'if length == 1 and (.[0] | type == "object" and (.version | type) == "string"
    and (.url | type) == "string" and (.sha512 | type) == "string")
    then .[0] | .version, .url, (.sha512 | ascii_downcase) else error("shape") end' "${t}/m" 2> /dev/null) &&
    [[ ${out} =~ ${re} ]] && AUP_NEW=${BASH_REMATCH[1]} AUP_URL=${BASH_REMATCH[2]} AUP_SHA=${BASH_REMATCH[3]} &&
    [[ ${AUP_NEW} =~ ${AUP_VERSION_RE} && ${AUP_URL} =~ ${AUP_URL_RE} && ${AUP_URL} != *..* &&
      ${AUP_SHA} =~ ^[0-9a-f]{128}$ ]] && return 0
  printf 'agy update: the release list could not be read\n' >&2
  return 1
}

# True when version $1 is newer than $2.
aup_newer() {
  local -a x y
  local i
  IFS=. read -r -a x <<< "$1"
  IFS=. read -r -a y <<< "$2"
  for i in 0 1 2 3; do
    ((10#${x[i]:-0} > 10#${y[i]:-0})) && return 0
    ((10#${x[i]:-0} < 10#${y[i]:-0})) && return 1
  done
  return 1
}

aup_fail() {
  printf 'agy update: %s; agy %s starts as before\n' "$2" "${AUP_OLD}" >&2
  aup_state_write "$1" "${AUP_NEW}"
  return 1
}

# The verified archive's one member `antigravity`, a 64-bit little-endian executable for this machine, into a temp in
# the versions dir: AUP_BIN, and AUP_BINSHA its sha256. tar reads the capped stream on stdin, where it refuses a
# compressed archive instead of decompressing it again past the cap; --numeric-owner keeps the size the third field.
aup_unpack() {
  local t=$1 l n s h
  aup_t gzip -dc -- "${t}/a.tar.gz" 2> /dev/null | aup_t head -c $((AUP_BIN_CAP + 1048577)) > "${t}/a.tar"
  [[ ${PIPESTATUS[*]} == "0 0" ]] && n=$(aup_size "${t}/a.tar") && ((n <= AUP_BIN_CAP + 1048576)) || return 1
  l=$(aup_t tar --no-recursion --numeric-owner -tvf - -- antigravity < "${t}/a.tar" 2> /dev/null) &&
    [[ ${l} != *$'\n'* ]] || return 1
  read -r -a l <<< "${l}"
  [[ ${l[0]:-} == -* && ${l[2]:-} =~ ^[1-9][0-9]{0,9}$ ]] && ((l[2] <= AUP_BIN_CAP)) || return 1
  AUP_BIN=$(aup_t mktemp -- "${AUP_V}/.agy.XXXXXX") || return 1
  AUP_TEMPS+=("${AUP_BIN}")
  aup_t tar --no-recursion -xOf - -- antigravity < "${t}/a.tar" 2> /dev/null | aup_t head -c $((l[2] + 1)) > "${AUP_BIN}"
  [[ ${PIPESTATUS[*]} == "0 0" ]] && s=$(aup_size "${AUP_BIN}") && ((s == l[2])) || return 1
  # e_ident: ELF, 64-bit, little-endian; e_type: executable or shared object; e_machine: this machine.
  h=$(aup_t od -An -tx1 -N20 -v -- "${AUP_BIN}") && h=${h//[$' \n']/} &&
    [[ ${h:0:12} == 7f454c460201 && ${h:32:4} =~ ^0[23]00$ && ${h:36:4} == "${AUP_ELF}" ]] || return 1
  aup_t chmod 755 -- "${AUP_BIN}" && AUP_BINSHA=$(aup_t sha256sum < "${AUP_BIN}") && AUP_BINSHA=${AUP_BINSHA%% *}
}

aup_prune() {
  local d live
  live=$(aup_pin_path) || return 1
  for d in "${AUP_V}"/*; do
    [[ ${d##*/} =~ ^(0|[1-9][0-9]{0,5})(\.(0|[1-9][0-9]{0,5})){1,3}\.[A-Za-z0-9]{6}$ && -d ${d} && ! -L ${d} ]] || continue
    [[ ${d} == "$1" || ${live} == "${d}/agy" ]] || aup_t rm -rf -- "${d}" || return 1
  done
}

# The binary and every dir entry on its path that this run made are durable before the pin names it, and the pin temp
# before it replaces the pin: the rename is the one commit, so every reader sees the old pair or the new one, across a
# crash too.
aup_commit() {
  local now=$1 d pt s
  local -a dur
  d=$(aup_t mktemp -d -- "${AUP_V}/${AUP_NEW}.XXXXXX") || { aup_fail "${now}" "could not stage it"; return 1; }
  AUP_CAND=${d}
  dur=("${d}/agy" "${d}" "${AUP_V}" "${AUP_V%/*}")
  [[ -z ${AUP_MADE} ]] || dur+=("${AUP_HOME}/.local" "${AUP_HOME}")
  # The basename stays agy: lib/director.sh tells a Gemini worker's process by it.
  aup_t mv -Tf -- "${AUP_BIN}" "${d}/agy" && aup_t sync -- "${dur[@]}" &&
    pt=$(aup_t mktemp -- "${AUP_A}/.gemini-agy.XXXXXX") && AUP_TEMPS+=("${pt}") &&
    printf 'path=%s\nsha256=%s\nversion=%s\n' "${d}/agy" "${AUP_BINSHA}" "${AUP_NEW}" > "${pt}" &&
    aup_t sync -- "${pt}" || { aup_fail "${now}" "could not stage it"; return 1; }
  s=$(aup_t sha256sum < "${AUP_A}/gemini-agy") && [[ ${s%% *} == "${AUP_SUM}" ]] ||
    { aup_fail "${now}" "the pin changed during the update"; return 1; }
  aup_t mv -Tf -- "${pt}" "${AUP_A}/gemini-agy" || { aup_fail "${now}" "could not switch the pin"; return 1; }
  aup_t sync -- "${AUP_A}" && aup_prune "${d}" ||
    printf 'agy update: agy %s is pinned, but cleaning up after it failed\n' "${AUP_NEW}" >&2
  printf 'agy update: %s -> %s\n' "${AUP_OLD}" "${AUP_NEW}" >&2
}

aup_install() {
  local now=$1 t=${AUP_DL} rc p n
  [[ -e ${AUP_HOME}/.local/share ]] || AUP_MADE=1
  # The pin is a line per field, so a path holding a newline cannot be pinned.
  aup_t mkdir -p -- "${AUP_HOME}/.local/share" &&
    p=$(cd -P -- "${AUP_HOME}/.local/share" 2> /dev/null && pwd -P) && [[ ${p} != *$'\n'* ]] && aup_dir "${p}" 002 &&
    { aup_t mkdir -m 700 -- "${p}/gemini-agy" 2> /dev/null || :; } && aup_dir "${p}/gemini-agy" 022 ||
    { aup_fail "${now}" "${AUP_HOME}/.local/share/gemini-agy is not a private dir of this user"; return 1; }
  AUP_V=${p}/gemini-agy
  aup_sweep "${AUP_C}"/.agy-dl.* "${AUP_C}"/.agy-update.* "${AUP_A}"/.gemini-agy.* "${AUP_V}"/.agy.*
  aup_t curl -q -f --proto =https --connect-timeout 10 --max-time 900 --max-filesize "${AUP_ARCHIVE_CAP}" -# \
    -D "${t}/h2" -o - "${AUP_URL}" | aup_t head -c $((AUP_ARCHIVE_CAP + 1)) > "${t}/a.tar.gz"
  rc=("${PIPESTATUS[@]}")
  [[ ${rc[*]} == "0 0" && $(aup_code "${t}/h2") == 200 ]] && n=$(aup_size "${t}/a.tar.gz") && ((n <= AUP_ARCHIVE_CAP)) ||
    { aup_fail "${now}" "the download failed"; return 1; }
  n=$(aup_t sha512sum < "${t}/a.tar.gz") && [[ ${n%% *} == "${AUP_SHA}" ]] ||
    { aup_fail "${now}" "the download does not match the release's SHA-512"; return 1; }
  aup_unpack "${t}" || { aup_fail "${now}" "the release holds no single agy for this machine"; return 1; }
  aup_commit "${now}"
}

aup_run() {
  local now a
  umask 077
  exec 3<&0 < /dev/null
  AUP_TEMPS=() AUP_CAND="" AUP_DL="" AUP_MADE=""
  declare -gA AUP_DECL=()
  trap aup_cleanup EXIT
  trap 'exit 129' HUP
  # Exiting from a trap, not by the signal, lets worker-gemini.sh go on to start agy after a Ctrl-C.
  trap 'exit 130' INT
  trap 'exit 143' TERM
  printf -v now '%(%s)T' -1
  aup_paths && aup_lock || return 0
  aup_state_read "${now}"
  ((AUP_CHECKED && now - AUP_CHECKED < 86400)) && return 0
  # A pin this file cannot compare stops here, before the state is written or anything fetched.
  aup_pin_read || return 0
  aup_state_write "${now}" && aup_manifest && aup_newer "${AUP_NEW}" "${AUP_OLD}" || return 0
  [[ -z ${AUP_DECL[${AUP_NEW}]:-} ]] || return 0
  printf 'agy %s is out (you have %s). Update now? [y/N] ' "${AUP_NEW}" "${AUP_OLD}" >&2
  read -r -u 3 a || { a="" && printf '\n' >&2; }
  case ${a} in
    y | Y | yes) aup_install "${now}" ;;
    *) aup_state_write "${now}" "${AUP_NEW}" ;;
  esac
  return 0
}
