#!/usr/bin/env bash
# Smoke test for lib/agy-repo.sh: throwaway repositories, a linked worktree under .claude/worktrees/ and a plain dir,
# each planted with one startup place at a time, checked through agy_repo_runs_code.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
S="$(mktemp -d)" && S="$(cd "$S" && pwd -P)" || { echo "FAIL  fixture setup: a temp dir"; exit 1; }
trap 'rm -rf "${S}"' EXIT
FAIL=0
ar_t() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
# shellcheck source=../lib/agy-repo.sh
. "${ROOT}/lib/agy-repo.sh"
# The folder names Google documents for customizations, kept apart from the lib's own list.
AR_DIRS=".agents .agent _agents _agent"
ar_runs() { agy_repo_runs_code "$1" > "${S}/why" && grep -qF -- "$2" "${S}/why"; }
ar_passes() { ! agy_repo_runs_code "$1" > "${S}/why" && [ ! -s "${S}/why" ]; }

M="${S}/up/main"
{ mkdir -p "${M}" && git -C "${M}" init -q && git -C "${M}" -c user.name=t -c user.email=t@t -c commit.gpgsign=false \
  commit -q --allow-empty -m init && git -C "${M}" worktree add -q "${M}/.claude/worktrees/wt" -b wt &&
  mkdir -p "${S}/plain"; } || { echo "FAIL  fixture setup: a repository and its linked worktree"; exit 1; }
W="${M}/.claude/worktrees/wt"

ar_t "a repository with no customization passes" ar_passes "${M}"
ar_t "a linked worktree with no customization passes" ar_passes "${W}"

# Text only: rules, skills, custom agents and their manifests, in every folder name, and in the folders above.
for d in ${AR_DIRS}; do
  mkdir -p "${W}/${d}/rules" "${W}/${d}/skills/s" "${W}/${d}/agents" "${W}/${d}/plugins" "${M}/${d}/rules" &&
    echo r > "${W}/${d}/rules/r.md" && echo s > "${W}/${d}/skills/s/SKILL.md" && echo a > "${W}/${d}/agents/a.md" &&
    echo '{}' > "${W}/${d}/skills.json" && echo '{}' > "${W}/${d}/rules.json" && echo '{}' > "${W}/${d}/agents.json" &&
    echo r > "${M}/${d}/rules/r.md"
done
echo r > "${W}/AGENTS.md" && echo r > "${W}/GEMINI.md" && echo r > "${M}/AGENTS.md"
ar_t "rules, skills, custom agents, their manifests and an empty plugins/ pass" ar_passes "${W}"
rm -rf "${W:?}"/.agents "${W:?}"/.agent "${W:?}"/_agents "${W:?}"/_agent "${M:?}"/.agents "${M:?}"/.agent "${M:?}"/_agents "${M:?}"/_agent

# label|what to plant (sh -c with $0 the dir, $1 the temp dir)|what the reason names
while IFS='|' read -r label plant names; do
  for d in ${AR_DIRS}; do
    sh -c "${plant}" "${W}" "${S}" "${d}"
    ar_t "refuse: ${d}: ${label}" ar_runs "${W}" "${W}/${d}${names}"
    rm -rf "${W:?}/${d}"
  done
done << 'EOF'
the folder is a symlink|ln -s "$1" "$0/$2"|
hooks.json|mkdir "$0/$2" && echo '{}' > "$0/$2/hooks.json"|/hooks.json
mcp_config.json|mkdir "$0/$2" && echo '{}' > "$0/$2/mcp_config.json"|/mcp_config.json
plugins.json|mkdir "$0/$2" && echo '{}' > "$0/$2/plugins.json"|/plugins.json
a plugin|mkdir -p "$0/$2/plugins/p" && echo '{}' > "$0/$2/plugins/p/plugin.json"|/plugins/p
a hidden plugin|mkdir -p "$0/$2/plugins/.p" && echo '{}' > "$0/$2/plugins/.p/plugin.json"|/plugins/.p
plugins/ is a symlink|mkdir "$0/$2" && ln -s "$1" "$0/$2/plugins"|/plugins
hooks.json is a dangling symlink|mkdir "$0/$2" && ln -s "$1/none" "$0/$2/hooks.json"|/hooks.json
EOF

# The walk: every folder from a linked worktree up to its main checkout's root, and no further.
mkdir -p "${M}/.agents" && echo '{}' > "${M}/.agents/hooks.json"
ar_t "refuse: the main checkout's root, from a linked worktree" ar_runs "${W}" "${M}/.agents/hooks.json"
rm -rf "${M:?}/.agents"
mkdir -p "${M}/.claude/_agent" && echo '{}' > "${M}/.claude/_agent/mcp_config.json"
ar_t "refuse: a folder between a linked worktree and its main checkout's root" ar_runs "${W}" "${M}/.claude/_agent/mcp_config.json"
rm -rf "${M:?}/.claude/_agent"
mkdir -p "${S}/up/.agents" && echo '{}' > "${S}/up/.agents/hooks.json"
ar_t "a folder above the main checkout's root is outside the walk" ar_passes "${W}"
ar_t "a dir that is not a top level is checked alone" ar_passes "${S}/up/main/.claude"
rm -rf "${S:?}/up/.agents"
mkdir -p "${S}/plain/.agents" && echo '{}' > "${S}/plain/.agents/hooks.json"
ar_t "refuse: a plain dir is checked itself" ar_runs "${S}/plain" "${S}/plain/.agents/hooks.json"
rm -rf "${S:?}/plain/.agents"

# A personal customization folder named by .gemini/config.json, at any level of the walk.
mkdir -p "${M}/.gemini" "${M}/people/${USER:-$(id -un)}/.agents/rules" &&
  echo r > "${M}/people/${USER:-$(id -un)}/.agents/rules/r.md" &&
  printf '{"personal_customization_dir": "people/{user}"}\n' > "${M}/.gemini/config.json"
ar_t "a personal folder that holds only rules passes" ar_passes "${W}"
echo '{}' > "${M}/people/${USER:-$(id -un)}/.agents/hooks.json"
ar_t "refuse: a personal folder with hooks.json" ar_runs "${W}" "${M}/people/${USER:-$(id -un)}/.agents/hooks.json"
mkdir -p "${S}/abs/_agents" && echo '{}' > "${S}/abs/_agents/mcp_config.json" &&
  printf '{"personal_customization_dir": "%s"}\n' "${S}/abs" > "${M}/.gemini/config.json"
ar_t "refuse: an absolute personal folder with mcp_config.json" ar_runs "${W}" "${S}/abs/_agents/mcp_config.json"
echo 'not json' > "${M}/.gemini/config.json"
ar_t "refuse: a config.json that is not JSON" ar_runs "${W}" "${M}/.gemini/config.json"
rm -f "${M}/.gemini/config.json" && ln -s "${S}/abs" "${M}/.gemini/config.json"
ar_t "refuse: a config.json that is a symlink" ar_runs "${W}" "${M}/.gemini/config.json"
rm -f "${M}/.gemini/config.json" && echo '{"other": 1}' > "${M}/.gemini/config.json"
ar_t "a config.json that names no personal folder passes" ar_passes "${W}"

ar_t "a path that cannot be read is refused" ar_runs "${S}/missing" "${S}/missing"

exit "${FAIL}"
