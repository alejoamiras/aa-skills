# shellcheck shell=bash
# The check run before agy starts: hooks, MCP servers and plugins in the customizations it loads run code before any
# message.

# True when file $1 is, by identity, a login agy keeps in the subscription home under home $2, or when a dir on the way
# cannot be searched or the last one listed whole, so that nothing rules it out. agy has renamed its login between versions: any *oauth-token* name counts.
agy_login_is() {
  local d=$2 f whole="" names=()
  for f in .gemini-accounts sub .gemini antigravity-cli; do
    d+="/${f}"
    [[ -d ${d} ]] || return 1
    [[ -x ${d} ]] || return 0
  done
  [[ -r ${d} ]] || return 0
  # find, not a glob: a caller can export shell options that change what a glob matches. An empty name ends a whole
  # listing. $1 is compared after the loop, where /dev/stdin is the caller's again.
  while IFS= read -r -d '' f; do
    if [[ -n ${f} ]]; then names+=("${f}"); else whole=1; fi
  done < <(/usr/bin/find "${d}/" -maxdepth 1 -name '*oauth-token*' -print0 2> /dev/null && printf '\0')
  [[ -n ${whole} ]] || return 0
  for f in ${names[@]+"${names[@]}"}; do [[ $1 -ef ${f} ]] && return 0; done
  return 1
}

# Every folder name agy reads customizations from; the last three are legacy names it still honours.
AGY_REPO_DIRS=".agents .agent _agents _agent"

# Prints why agy started in dir $1 would run code before any message and succeeds; fails, printing nothing, when it
# would not. Checks $1 and each folder above it up to the root agy stops at, and for a linked worktree on to its main
# checkout's root; a dir in no repository is checked alone.
agy_repo_runs_code() {
  local start top root gitdir common p
  agy_repo_line agy_repo_pwd "$1" || {
    printf '%s cannot be read\n' "$1"
    return 0
  }
  start=${AGY_REPO_LINE}
  top=$start
  agy_repo_root "${start}" && top=${AGY_REPO_LINE}
  root=$top
  if [[ -e ${top}/.git || -L ${top}/.git ]]; then
    agy_repo_line agy_repo_git "${top}" rev-parse --show-toplevel && agy_repo_line agy_repo_pwd "${AGY_REPO_LINE}" &&
      [[ ${AGY_REPO_LINE} == "${top}" ]] &&
      agy_repo_line agy_repo_git "${top}" rev-parse --path-format=absolute --git-dir && gitdir=${AGY_REPO_LINE} &&
      agy_repo_line agy_repo_git "${top}" rev-parse --path-format=absolute --git-common-dir && common=${AGY_REPO_LINE} || {
      printf '%s has a .git entry, but git cannot read its repository\n' "${top}"
      return 0
    }
    if [[ ${gitdir} != "${common}" ]]; then
      # A linked worktree: its main checkout holds the common dir as .git. A bare repository has no checkout above,
      # and one whose git dir is kept apart records none.
      root=${common%/.git}
      if [[ $(agy_repo_git "${top}" config --type=bool --get core.bare) == true ]]; then
        root=$top
      elif [[ ${common} == */.git && ${root} == /* && ${root}/.git -ef ${common} ]] && agy_repo_line agy_repo_pwd "${root}"; then
        root=${AGY_REPO_LINE}
        [[ ${top} == "${root}"/* ]] || root=$top
      else
        printf 'git records no main checkout for %s, so the folders above it cannot be checked\n' "${top}"
        return 0
      fi
    fi
  fi
  p=$start
  while :; do
    agy_repo_dirs "${p}" && return 0
    # agy reads .gemini/config.json at the repository root only; both roots the walk may stop at are checked.
    if [[ ${p} == "${top}" || ${p} == "${root}" ]]; then agy_repo_personal "${p}" && return 0; fi
    [[ ${p} == "${root}" || -z ${p} ]] && return 1
    p=${p%/*}
  done
}

# Sets AGY_REPO_LINE to the nearest dir from $1 up holding a .git entry or a .jj folder, the root agy's discovery stops
# at; fails when there is none.
agy_repo_root() {
  local p=$1
  while :; do
    if [[ -e ${p}/.git || -L ${p}/.git || -d ${p}/.jj ]]; then
      AGY_REPO_LINE=${p:-/}
      return 0
    fi
    [[ -n ${p} ]] || return 1
    p=${p%/*}
  done
}

# Runs "$@" and sets AGY_REPO_LINE to its one line of output, a newline a path ends with kept, which $(…) would strip.
agy_repo_line() {
  AGY_REPO_LINE=$("$@" && printf x) && [[ ${AGY_REPO_LINE} == *$'\n'x ]] || return 1
  AGY_REPO_LINE=${AGY_REPO_LINE%$'\n'x}
}
agy_repo_pwd() { cd -P -- "$1" 2> /dev/null && pwd -P; }
# git in dir $1 with no inherited GIT_* setting, which could point its discovery elsewhere.
agy_repo_git() {
  local v
  (
    for v in $(compgen -e); do [[ ${v} == GIT_* ]] && unset "${v}"; done
    exec git -c core.fsmonitor=false -C "$@"
  ) 2> /dev/null
}

agy_repo_dirs() {
  local d c f e
  for d in ${AGY_REPO_DIRS}; do
    c=$1/${d}
    if [[ -L ${c} ]]; then
      printf '%s is a symlink\n' "${c}"
      return 0
    fi
    [[ -d ${c} ]] || continue
    # A manifest can register plugins outside plugins/.
    for f in hooks.json mcp_config.json plugins.json; do
      if [[ -e ${c}/${f} || -L ${c}/${f} ]]; then
        printf '%s/%s would run code before any message\n' "${c}" "${f}"
        return 0
      fi
    done
    [[ -e ${c}/plugins || -L ${c}/plugins ]] || continue
    if [[ -L ${c}/plugins || ! -d ${c}/plugins || ! -r ${c}/plugins || ! -x ${c}/plugins ]]; then
      printf '%s/plugins would run code before any message\n' "${c}"
      return 0
    fi
    # A plugin is a folder, and can bundle hooks and MCP servers.
    for e in "${c}/plugins"/* "${c}/plugins"/.[!.]* "${c}/plugins"/..?*; do
      [[ -e ${e} || -L ${e} ]] || continue
      [[ -f ${e} && ! -L ${e} ]] && continue
      printf '%s would run code before any message\n' "${e}"
      return 0
    done
  done
  return 1
}

# Prints why the folder that .gemini/config.json in dir $1 names as personal_customization_dir would run code, or why
# the file cannot be read, and succeeds; fails when it names none or the one it names runs nothing. agy expands {user}
# from USER, else the account name, and resolves a relative path from the dir holding .gemini/.
agy_repo_personal() {
  local f d u out=""
  f=$1/.gemini/config.json
  [[ -e ${f} || -L ${f} ]] || return 1
  if [[ -L ${f} ]]; then
    printf '%s is a symlink\n' "${f}"
    return 0
  fi
  # -j and the trailing x keep a path's last newline, which $(…) would strip.
  d=$(jq -j -s 'if length != 1 or (.[0] | type) != "object" then error("one object")
    else .[0].personal_customization_dir | if . == null then "" elif type == "string" then . else error("a string") end end' \
    "${f}" 2> /dev/null && printf x) || {
    printf '%s cannot be read as one JSON object, so the folder it may name is unchecked\n' "${f}"
    return 0
  }
  d=${d%x}
  [[ -n ${d} ]] || return 1
  u=${USER:-$(id -un)}
  while [[ ${d} == *'{user}'* ]]; do
    out+=${d%%'{user}'*}${u}
    d=${d#*'{user}'}
  done
  d=${out}${d}
  [[ ${d} == /* ]] || d=$1/${d}
  agy_repo_dirs "${d}"
}
