# shellcheck shell=bash
# The check run before agy starts in a repository: agy loads customizations from its working directory and each folder
# above it up to the repository root, and hooks, MCP servers and plugins among them run code before any message.

# Every folder name agy reads customizations from; the last three are legacy names it still honours.
AGY_REPO_DIRS=".agents .agent _agents _agent"

# Prints why agy would run code from top level $1 before any message and succeeds; fails, printing nothing, when it
# would not. A git top level is checked with every folder above it up to its main worktree's root, which holds a linked
# worktree under .claude/worktrees/; any other dir is checked alone.
agy_repo_runs_code() {
  local top root gitdir common p w="" b=""
  agy_repo_line agy_repo_pwd "$1" || {
    printf '%s cannot be read\n' "$1"
    return 0
  }
  top=${AGY_REPO_LINE}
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
      # The first record is the main worktree: its path, then "bare" for a bare repository. -z, as a path can hold a
      # newline.
      { IFS= read -r -d '' w && IFS= read -r -d '' b; } < <(agy_repo_git "${top}" worktree list --porcelain -z)
      root=${w#worktree }
      # A bare repository has no main checkout above; one whose git dir is kept apart records none.
      if [[ ${w} == 'worktree '* && ${b} == bare ]]; then
        root=$top
      elif [[ ${w} == 'worktree /'* && ${root}/.git -ef ${common} ]] && agy_repo_line agy_repo_pwd "${root}"; then
        root=${AGY_REPO_LINE}
        [[ ${top} == "${root}"/* ]] || root=$top
      else
        printf 'git records no main checkout for %s, so the folders above it cannot be checked\n' "${top}"
        return 0
      fi
    fi
  fi
  p=$top
  while :; do
    agy_repo_dirs "${p}" && return 0
    if [[ ${p} == "${top}" || ${p} == "${root}" ]]; then agy_repo_personal "${p}" && return 0; fi
    [[ ${p} == "${root}" ]] && return 1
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

# Prints why a customization folder in dir $1 would run code and succeeds; fails when none would.
agy_repo_dirs() {
  local d c f e
  for d in ${AGY_REPO_DIRS}; do
    c=$1/${d}
    if [[ -L ${c} ]]; then
      printf '%s is a symlink\n' "${c}"
      return 0
    fi
    [[ -d ${c} ]] || continue
    # plugins.json lists plugins kept anywhere, this repository's outside included.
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
