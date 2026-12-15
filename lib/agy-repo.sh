# shellcheck shell=bash
# The repository check shared by skills/gemini/scripts/worker-gemini.sh, the review leg (scripts/leg-lib.sh) and the
# writer core: agy loads customizations from its working directory and each folder above it up to the repository root,
# and hooks, MCP servers and plugins among them run code before it reads any message. Rules, skills and custom agents
# are text, and pass.

# Every folder name agy reads customizations from; the last three are legacy names it still honours.
AGY_REPO_DIRS=".agents .agent _agents _agent"

# Prints why agy would run code from top level $1 before any message and succeeds; fails, printing nothing, when it
# would not. A git top level is checked with every folder above it up to its main checkout's root, which holds a linked
# worktree under .claude/worktrees/; any other dir is checked alone.
agy_repo_runs_code() {
  local top root common p
  top=$(cd -P -- "$1" 2> /dev/null && pwd -P) || {
    printf '%s cannot be read\n' "$1"
    return 0
  }
  root=$top
  p=$(git -C "${top}" rev-parse --show-toplevel 2> /dev/null) && p=$(cd -P -- "${p}" 2> /dev/null && pwd -P)
  if [[ ${p} == "${top}" ]]; then
    common=$(git -C "${top}" rev-parse --path-format=absolute --git-common-dir 2> /dev/null) || common=""
    common=$(cd -P -- "${common:-/nonexistent}" 2> /dev/null && pwd -P) || common=""
    [[ ${common} == */.git && ${top} == "${common%/.git}"/* ]] && root=${common%/.git}
  fi
  p=$top
  while :; do
    agy_repo_dirs "${p}" && return 0
    agy_repo_personal "${p}" && return 0
    [[ ${p} == "${root}" ]] && return 1
    p=${p%/*}
  done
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
    # A plugin can bundle hooks and MCP servers; an empty plugins/ loads nothing.
    for e in "${c}/plugins"/* "${c}/plugins"/.[!.]* "${c}/plugins"/..?*; do
      if [[ -e ${e} || -L ${e} ]]; then
        printf '%s would run code before any message\n' "${e}"
        return 0
      fi
    done
  done
  return 1
}

# Prints why the folder that .gemini/config.json in dir $1 names as personal_customization_dir would run code, or why
# the file cannot be read, and succeeds; fails when it names none or the one it names runs nothing. agy expands {user}
# from USER, else the account name, and resolves a relative path from the dir holding .gemini/.
agy_repo_personal() {
  local f d
  f=$1/.gemini/config.json
  [[ -e ${f} || -L ${f} ]] || return 1
  if [[ -L ${f} ]]; then
    printf '%s is a symlink\n' "${f}"
    return 0
  fi
  d=$(jq -r 'if type != "object" then error("not an object") else (.personal_customization_dir // "")
    | if type == "string" then . else error("not a string") end end' "${f}" 2> /dev/null) || {
    printf '%s cannot be read, so the folder it may name is unchecked\n' "${f}"
    return 0
  }
  [[ -n ${d} ]] || return 1
  d=${d//\{user\}/${USER:-$(id -un)}}
  [[ ${d} == /* ]] || d=$1/${d}
  agy_repo_dirs "${d}"
}
