#!/usr/bin/env bash
# Smoke test for lib/agy-repo.sh, one planted startup place at a time.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
S="$(mktemp -d)" && S="$(cd "$S" && pwd -P)" || { echo "FAIL  fixture setup: a temp dir"; exit 1; }
trap 'rm -rf "${S}"' EXIT
FAIL=0
ar_t() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
ar_setup() { "$@" || { echo "FAIL  fixture setup: $*"; exit 1; }; }
# shellcheck source=../lib/agy-repo.sh
. "${ROOT}/lib/agy-repo.sh"
# The folder names Google documents for customizations, kept apart from the lib's own list.
AR_DIRS=".agents .agent _agents _agent"
# A substring match, not grep -F, which would split a path holding a newline into two patterns.
ar_runs() { local w; agy_repo_runs_code "$1" > "${S}/why" && w=$(< "${S}/why") && [[ ${w} == *"$2"* ]]; }
ar_passes() { ! agy_repo_runs_code "$1" > "${S}/why" && [ ! -s "${S}/why" ]; }
ar_git() { git -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }

M="${S}/up/main" W="${S}/up/main/.claude/worktrees/wt"
ar_setup mkdir -p "${M}" "${S}/plain"
ar_setup git -C "${M}" init -q
ar_setup ar_git -C "${M}" commit -q --allow-empty -m init
ar_setup git -C "${M}" worktree add -q "${W}" -b wt
U=${USER:-$(id -un)}

ar_t "a repository with no customization passes" ar_passes "${M}"
ar_t "a linked worktree with no customization passes" ar_passes "${W}"

for d in ${AR_DIRS}; do
  ar_setup mkdir -p "${W}/${d}/rules" "${W}/${d}/skills/s" "${W}/${d}/agents" "${W}/${d}/plugins" "${M}/${d}/rules"
  for f in rules/r.md skills/s/SKILL.md agents/a.md skills.json rules.json agents.json plugins/README.md; do ar_setup cp /dev/null "${W}/${d}/${f}"; done
  ar_setup cp /dev/null "${M}/${d}/rules/r.md"
done
ar_setup mkdir -p "${M}/.claude/.gemini"
ar_setup cp /dev/null "${W}/AGENTS.md"
ar_setup cp /dev/null "${M}/GEMINI.md"
echo 'not json' > "${M}/.claude/.gemini/config.json"
ar_t "rules, skills, custom agents, their manifests, a file in plugins/ and a config.json off the roots pass" ar_passes "${W}"
for d in ${AR_DIRS}; do rm -rf "${W:?}/${d}" "${M:?}/${d}"; done
rm -rf "${M:?}/.claude/.gemini"

# label|what to plant (sh -c: $0 the worktree, $1 the temp dir, $2 the folder name)|what the reason names after it
while IFS='|' read -r label plant names; do
  for d in ${AR_DIRS}; do
    ar_setup sh -c "${plant}" "${W}" "${S}" "${d}"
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
a plugin that is a symlink|mkdir -p "$0/$2/plugins" && ln -s "$1" "$0/$2/plugins/p"|/plugins/p
plugins/ is a symlink|mkdir "$0/$2" && ln -s "$1" "$0/$2/plugins"|/plugins
hooks.json is a dangling symlink|mkdir "$0/$2" && ln -s "$1/none" "$0/$2/hooks.json"|/hooks.json
EOF

ar_setup mkdir -p "${M}/.agents"
echo '{}' > "${M}/.agents/hooks.json"
ar_t "refuse: the main worktree's root, from a linked worktree" ar_runs "${W}" "${M}/.agents/hooks.json"
ar_t "refuse: the same with a GIT_DIR inherited from elsewhere" env GIT_DIR="${S}/plain" bash -c '. "$0"; agy_repo_runs_code "$1" | grep -qF "$2"' \
  "${ROOT}/lib/agy-repo.sh" "${W}" "${M}/.agents/hooks.json"
ar_t "refuse: a dir below a top level, up to that top level" ar_runs "${M}/.claude" "${M}/.agents/hooks.json"
ar_setup mkdir -p "${W}/sub/deeper"
ar_t "refuse: a dir below a linked worktree's top, up to its main worktree's root" ar_runs "${W}/sub/deeper" "${M}/.agents/hooks.json"
rm -rf "${M:?}/.agents"
ar_setup mkdir -p "${M}/.claude/_agent"
echo '{}' > "${M}/.claude/_agent/mcp_config.json"
ar_t "refuse: a folder between a linked worktree and its main worktree's root" ar_runs "${W}" "${M}/.claude/_agent/mcp_config.json"
rm -rf "${M:?}/.claude/_agent"
ar_setup mkdir -p "${S}/up/.agents"
echo '{}' > "${S}/up/.agents/hooks.json"
ar_t "a folder above the main worktree's root is outside the walk" ar_passes "${W}"
rm -rf "${S:?}/up/.agents"
ar_setup mkdir -p "${S}/plain/.agents"
echo '{}' > "${S}/plain/.agents/hooks.json"
ar_t "refuse: a plain dir is checked itself" ar_runs "${S}/plain" "${S}/plain/.agents/hooks.json"
ar_setup mkdir -p "${S}/plain/sub"
ar_t "a dir in no repository is checked alone" ar_passes "${S}/plain/sub"
rm -rf "${S:?}/plain/.agents"
ar_setup git init -q --separate-git-dir="${S}/sep.git" "${S}/sep"
ar_setup ar_git -C "${S}/sep" commit -q --allow-empty -m init
ar_setup git -C "${S}/sep" worktree add -q "${S}/sep/.claude/worktrees/wt" -b wt
ar_t "refuse: a linked worktree of a repository whose git dir is kept apart, which records no main checkout" ar_runs "${S}/sep/.claude/worktrees/wt" "records no main checkout"
ar_setup git clone -q --bare "${M}" "${S}/bare.git"
ar_setup git -C "${S}/bare.git" worktree add -q "${S}/bare-wt" -b bare-wt
ar_t "a linked worktree of a bare repository is checked alone" ar_passes "${S}/bare-wt"
# Main worktree paths holding a newline: one ending in one, and one whose next line reads as git's "bare" mark.
for n in $'nl\n' $'m\nbare'; do
  ar_setup git init -q "${S}/${n}"
  ar_setup ar_git -C "${S}/${n}" commit -q --allow-empty -m init
  ar_setup git -C "${S}/${n}" worktree add -q "${S}/${n}/.claude/worktrees/wt" -b wt
  ar_setup mkdir -p "${S}/${n}/.agents"
  echo '{}' > "${S}/${n}/.agents/hooks.json"
  ar_t "refuse: the main worktree's root at a path holding a newline: ${n%%$'\n'*}" ar_runs "${S}/${n}/.claude/worktrees/wt" "${S}/${n}/.agents/hooks.json"
done
echo 'gitdir: /nonexistent' > "${S}/plain/.git"
ar_t "refuse: a .git entry git cannot read" ar_runs "${S}/plain" "git cannot read its repository"
ar_t "refuse: a dir below a .git entry git cannot read" ar_runs "${S}/plain/sub" "${S}/plain has a .git entry, but git cannot read its repository"
rm -f "${S}/plain/.git"

ar_setup mkdir -p "${S}/jjup/jj/.jj" "${S}/jjup/jj/a/b" "${S}/jjup/jj/.agent" "${S}/jjup/.agents"
echo '{}' > "${S}/jjup/.agents/hooks.json"
ar_t "a folder above a Jujutsu root is outside the walk" ar_passes "${S}/jjup/jj/a/b"
echo '{}' > "${S}/jjup/jj/.agent/plugins.json"
ar_t "refuse: a dir below a Jujutsu root, up to that root" ar_runs "${S}/jjup/jj/a/b" "${S}/jjup/jj/.agent/plugins.json"

P="${M}/people/${U}"
ar_setup mkdir -p "${M}/.gemini" "${P}/.agents/rules"
ar_setup cp /dev/null "${P}/.agents/rules/r.md"
printf '{"personal_customization_dir": "people/{user}"}\n' > "${M}/.gemini/config.json"
ar_t "a personal folder that holds only rules passes" ar_passes "${W}"
echo '{}' > "${P}/.agents/hooks.json"
ar_t "refuse: a personal folder with hooks.json" ar_runs "${W}" "${P}/.agents/hooks.json"
rm -rf "${M:?}/people"
ar_setup mkdir -p "${S}/abs/.agents"
echo '{}' > "${S}/abs/.agents/mcp_config.json"
printf '{"personal_customization_dir": "%s"}\n' "${S}/abs" > "${M}/.gemini/config.json"
ar_t "refuse: an absolute personal folder with mcp_config.json" ar_runs "${W}" "${S}/abs/.agents/mcp_config.json"
ar_setup mkdir -p "${M}/nl"$'\n'"/.agents"
echo '{}' > "${M}/nl"$'\n'"/.agents/hooks.json"
printf '{"personal_customization_dir": "nl\\n"}\n' > "${M}/.gemini/config.json"
ar_t "refuse: a personal folder whose name ends in a newline" ar_runs "${W}" "${M}/nl"$'\n'"/.agents/hooks.json"
ar_setup mkdir -p "${M}/amp/a&b/.agents"
echo '{}' > "${M}/amp/a&b/.agents/hooks.json"
printf '{"personal_customization_dir": "amp/{user}"}\n' > "${M}/.gemini/config.json"
ar_t "refuse: a user name holding &" env USER='a&b' bash -c '. "$0"; agy_repo_runs_code "$1" | grep -qF "$2"' "${ROOT}/lib/agy-repo.sh" "${W}" "${M}/amp/a&b/.agents/hooks.json"
for bad in 'not json' '' '{"personal_customization_dir": false}' '{} {}' '[]'; do
  printf '%s' "${bad}" > "${M}/.gemini/config.json"
  ar_t "refuse: a config.json that is not one object naming a string or nothing: '${bad}'" ar_runs "${W}" "${M}/.gemini/config.json"
done
rm -f "${M}/.gemini/config.json" && ln -s "${S}/abs" "${M}/.gemini/config.json"
ar_t "refuse: a config.json that is a symlink" ar_runs "${W}" "${M}/.gemini/config.json"
rm -f "${M}/.gemini/config.json" && echo '{"other": 1}' > "${M}/.gemini/config.json"
ar_t "a config.json that names no personal folder passes" ar_passes "${W}"

ar_t "refuse: a path that cannot be read" ar_runs "${S}/missing" "${S}/missing"

# The login guard, on fake logins.
L="${M}/.gemini-accounts/sub/.gemini/antigravity-cli"
ar_setup mkdir -p "${L}"
for n in antigravity-oauth-token antigravity-oauth-token-unified antigravity-oauth-token.new; do echo "fake ${n}" > "${L}/${n}"; done
echo other > "${S}/other"
# $1: a function replacing find; the rest: agy_login_is' arguments.
ar_login() { bash -c 'set -u; . "$0"; f=$1; shift; [ -z "$f" ] || eval "ar_find() { $f; }; $(declare -f agy_login_is | sed s,/usr/bin/find,ar_find,)"; agy_login_is "$@"' "${ROOT}/lib/agy-repo.sh" "$@"; }
ar_not() { ! "$@"; }
for opt in A=1 SHELLOPTS=noglob 'GLOBIGNORE=*oauth*' BASHOPTS=failglob; do
  for n in antigravity-oauth-token antigravity-oauth-token-unified antigravity-oauth-token.new; do
    ar_t "login guard under ${opt}: refuses ${n}" env "${opt}" bash -c '. "$0"; agy_login_is "$1" "$2"' "${ROOT}/lib/agy-repo.sh" "${L}/${n}" "${M}"
  done
  ar_t "login guard under ${opt}: passes another file" ar_not env "${opt}" bash -c '. "$0"; agy_login_is "$1" "$2"' "${ROOT}/lib/agy-repo.sh" "${S}/other" "${M}"
done
ar_stdin() { ar_login "" /dev/stdin "${M}" < "$1"; }
ar_t "login guard: refuses a login passed on stdin" ar_stdin "${L}/antigravity-oauth-token"
ar_t "login guard: passes another file on stdin" ar_not ar_stdin "${S}/other"
ar_t "login guard: a listing that fails part way refuses" ar_login 'printf "%s\0" "$1/x-oauth-token"; return 1' "${S}/other" "${M}"
ar_t "login guard: a home with no login passes" ar_not ar_login "" "${S}/other" "${S}/abs"
rm -f "${L}"/*
ar_t "login guard: an empty login dir passes" ar_not ar_login "" "${S}/other" "${M}"

exit "${FAIL}"
