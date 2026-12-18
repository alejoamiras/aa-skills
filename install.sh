#!/usr/bin/env bash
# Installs this repo for BOTH harnesses that read the Agent Skills format:
# skills are symlinked into ~/.claude/skills (Claude Code) and ~/.agents/skills
# (Codex), bin/ CLIs go on PATH, and from the private submodule the generic
# AGENTS.md is linked where each harness looks for global instructions
# (~/.claude/AGENTS.md via CLAUDE.md's @import, ~/.codex/AGENTS.md directly),
# plus the status line and the managed settings.json keys for Claude Code.
# Idempotent: existing non-symlink targets are moved to a timestamped backup
# dir first.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_REAL="$(cd "${REPO_DIR}" && pwd -P)"
CLAUDE_DIR="${HOME}/.claude"
AGENTS_DIR="${HOME}/.agents"
CODEX_DIR="${HOME}/.codex"
BACKUP_DIR=""

mkdir -p "${CLAUDE_DIR}/skills" "${AGENTS_DIR}/skills"

# Each run gets its own backup dir, made on first use: two runs in one second
# would share a dir named by the second alone, and mv onto an earlier backup
# moves into whatever it links to, replaces it, or aborts.
backup_dir() {
  [ -n "${BACKUP_DIR}" ] && return
  mkdir -p "${CLAUDE_DIR}/backups"
  BACKUP_DIR="$(mktemp -d "${CLAUDE_DIR}/backups/aa-skills-$(date +%Y%m%d-%H%M%S)-XXXXXX")"
}

# Backups keep the destination's home-relative path: the same basename now
# exists under several roots (~/.claude/AGENTS.md and ~/.codex/AGENTS.md,
# ~/.claude/skills/x and ~/.agents/skills/x), so a flat backup dir would
# overwrite one with the other.
backup() {
  local dst="$1" rel="${1#"${HOME}"/}" dest
  backup_dir
  dest="${BACKUP_DIR}/${rel}"
  mkdir -p "$(dirname "${dest}")"
  mv "${dst}" "${dest}"
  echo "backup  ${dst} -> ${dest}"
}

link() {
  local src="$1" dst="$2"
  if [ -L "${dst}" ]; then
    [ "$(readlink "${dst}")" = "${src}" ] && { echo "ok      ${dst}"; return; }
    backup "${dst}"
  elif [ -e "${dst}" ]; then
    backup "${dst}"
  fi
  ln -s "${src}" "${dst}"
  echo "link    ${dst} -> ${src}"
}

# A skill with a `platforms` file (`uname -s` names, one per line) installs only
# on those. Elsewhere its links from this repo are removed, so a harness never
# lists a skill that cannot run on the machine.
OS="$(uname -s)"
# Ownership compares physical paths: an earlier install may have run through a
# symlinked alias of this clone.
unlink_ours() {
  local dst="$1" name="$2" parent="${3:-skills}" why="${4:-not for ${OS}}" target dir
  [ -L "${dst}" ] || return 0
  target="$(readlink "${dst}")"
  case "${target}" in /*) ;; *) target="$(dirname "${dst}")/${target}" ;; esac
  [ "$(basename "${target}")" = "${name}" ] || return 0
  dir="$(cd -P "$(dirname "${target}")" 2>/dev/null && pwd -P)" || return 0
  [ "${dir}" = "${REPO_REAL}/${parent}" ] || return 0
  rm "${dst}"
  echo "prune   ${dst} (${why})"
}

# Same SKILL.md, two discovery roots: Claude Code reads ~/.claude/skills, Codex
# reads ~/.agents/skills (neither reads the other's). Both follow symlinks.
for skill in "${REPO_DIR}"/skills/*/; do
  name="$(basename "${skill%/}")"
  if [ -f "${skill}platforms" ] && ! grep -qxF "${OS}" "${skill}platforms"; then
    unlink_ours "${CLAUDE_DIR}/skills/${name}" "${name}"
    unlink_ours "${AGENTS_DIR}/skills/${name}" "${name}"
    echo "skip    ${name} ($(paste -sd, "${skill}platforms") only)"
    continue
  fi
  link "${REPO_DIR}/skills/${name}" "${CLAUDE_DIR}/skills/${name}"
  link "${REPO_DIR}/skills/${name}" "${AGENTS_DIR}/skills/${name}"
done

# A skill removed from the repo leaves a dangling link in each discovery root;
# both harnesses would keep listing it. Prune links that point into this repo
# and no longer resolve. Links to anything else are left alone.
for root in "${CLAUDE_DIR}/skills" "${AGENTS_DIR}/skills"; do
  for entry in "${root}"/*; do
    [ -L "${entry}" ] || continue
    target="$(readlink "${entry}")"
    case "${target}" in
      "${REPO_DIR}/skills/"*|"${REPO_REAL}/skills/"*)
        [ -e "${entry}" ] || { rm "${entry}"; echo "prune   ${entry} (skill removed from repo)"; }
        ;;
    esac
  done
done

# ~/.codex/skills was the pre-~/.agents Codex location. A link there that points
# into this repo now duplicates the ~/.agents one (Codex lists both), so retire
# it. Anything not pointing into this repo is left alone.
if [ -d "${CODEX_DIR}/skills" ]; then
  for legacy in "${CODEX_DIR}"/skills/*; do
    [ -L "${legacy}" ] || continue
    case "$(readlink -f "${legacy}" 2>/dev/null || true)" in
      "${REPO_REAL}/skills/"*)
        rm "${legacy}"
        echo "retire  ${legacy} (superseded by ${AGENTS_DIR}/skills/$(basename "${legacy}"))"
        ;;
    esac
  done
fi

# Helper CLIs (bin/*) go on PATH via ~/.local/bin.
if compgen -G "${REPO_DIR}/bin/*" > /dev/null; then
  mkdir -p "${HOME}/.local/bin"
  for tool in "${REPO_DIR}"/bin/*; do
    [ -f "${tool}" ] || continue
    chmod +x "${tool}"
    link "${tool}" "${HOME}/.local/bin/$(basename "${tool}")"
  done
  # bin/cu was renamed clu: /usr/bin/cu (UUCP) shadows it on macOS and Debian.
  stale="${HOME}/.local/bin/cu"
  if [ -L "${stale}" ]; then
    case "$(readlink "${stale}")" in
      "${REPO_DIR}/bin/cu"|"${REPO_REAL}/bin/cu") rm "${stale}"; echo "prune   ${stale} (renamed clu)" ;;
    esac
  fi
  case ":${PATH}:" in
    *":${HOME}/.local/bin:"*) ;;
    *) echo "note    ~/.local/bin is not on PATH — add it to your shell profile" ;;
  esac
fi

# claude/ is a PRIVATE submodule (owner-only). Skip gracefully when absent.
# AGENTS.md holds the harness-neutral instructions; CLAUDE.md is a thin file
# that @imports it and appends Claude Code specifics. Claude Code resolves the
# relative @AGENTS.md against CLAUDE.md's location, so AGENTS.md must sit next
# to the CLAUDE.md link too, not only next to the real file. Codex has no
# import mechanism and reads ~/.codex/AGENTS.md as its global instructions.
if [ -f "${REPO_DIR}/claude/AGENTS.md" ]; then
  link "${REPO_DIR}/claude/AGENTS.md" "${CLAUDE_DIR}/AGENTS.md"
  if command -v codex > /dev/null 2>&1 || [ -d "${CODEX_DIR}" ]; then
    mkdir -p "${CODEX_DIR}"
    link "${REPO_DIR}/claude/AGENTS.md" "${CODEX_DIR}/AGENTS.md"
  else
    echo "skip    ~/.codex/AGENTS.md (codex not installed)"
  fi
else
  echo "skip    AGENTS.md (private submodule not initialized — fine for non-owner clones)"
fi
if [ -f "${REPO_DIR}/claude/CLAUDE.md" ]; then
  link "${REPO_DIR}/claude/CLAUDE.md" "${CLAUDE_DIR}/CLAUDE.md"
else
  echo "skip    CLAUDE.md (private submodule not initialized — fine for non-owner clones)"
fi

# Personal status line (private submodule too): symlink the script; the
# settings.json pointer at it ships in settings.managed.json below.
if [ -f "${REPO_DIR}/claude/statusline.sh" ]; then
  chmod +x "${REPO_DIR}/claude/statusline.sh"
  link "${REPO_DIR}/claude/statusline.sh" "${CLAUDE_DIR}/statusline.sh"
fi
if [ -f "${REPO_DIR}/claude/memo-guard.sh" ]; then
  chmod +x "${REPO_DIR}/claude/memo-guard.sh"
  link "${REPO_DIR}/claude/memo-guard.sh" "${CLAUDE_DIR}/memo-guard.sh"
fi

# MCP servers every account shares (private submodule): a skills-folder plugin, which Claude Code loads in
# place from ~/.claude/skills and claude-usage links into each account. Codex has no such loader.
if [ -f "${REPO_DIR}/claude/shared-mcp/.claude-plugin/plugin.json" ]; then
  link "${REPO_DIR}/claude/shared-mcp" "${CLAUDE_DIR}/skills/shared-mcp"
else
  unlink_ours "${CLAUDE_DIR}/skills/shared-mcp" shared-mcp claude "claude/shared-mcp is gone"
  echo "skip    shared-mcp (no claude/shared-mcp plugin)"
fi

# Managed settings keys (private submodule): overlay claude/settings.managed.json
# onto ~/.claude/settings.json. Managed keys win; everything else (permission
# rules, model, plugins) stays machine-local. Overlay, not sync: a key dropped
# from the managed file keeps its last installed value until removed by hand.
# Claude Code rewrites this file itself (/model, /config, "always allow"), so
# run with sessions closed to avoid racing one of those writes.
# Arrays are unions, not overlays: `*` alone would replace the machine's
# permissions.allow and hook lists with the managed ones. A managed entry that
# later changes leaves its old copy behind, like a dropped key.
# shellcheck disable=SC2016 # a jq program, not shell
MERGE_MANAGED='def arr: if type == "array" then . else [] end;
  . as $o | $m[0] as $n | ($o * $n)
  | if $n.permissions.allow then .permissions.allow = (($o.permissions.allow | arr) as $a | $a + ($n.permissions.allow - $a)) else . end
  | if $n.hooks then .hooks = reduce ($n.hooks | keys[]) as $k (($o.hooks | if type == "object" then . else {} end); .[$k] = ((.[$k] | arr) as $a | $a + ($n.hooks[$k] - $a))) else . end'
command -v jq > /dev/null 2>&1 ||
  echo "warn    jq not found: any script that reads a default model or effort from lib/models.json needs it (README: lib/models.json)"
MANAGED="${REPO_DIR}/claude/settings.managed.json"
SETTINGS="${CLAUDE_DIR}/settings.json"
if [ ! -f "${MANAGED}" ]; then
  echo "skip    settings.managed.json (private submodule not initialized)"
elif ! command -v jq > /dev/null 2>&1; then
  echo "note    jq not found — merge claude/settings.managed.json into ~/.claude/settings.json yourself"
elif [ -L "${SETTINGS}" ] || { [ -e "${SETTINGS}" ] && [ ! -f "${SETTINGS}" ]; }; then
  echo "error   ${SETTINGS} is not a regular file — refusing to replace it" >&2
  exit 1
else
  for f in "${MANAGED}" "${SETTINGS}"; do
    [ -e "${f}" ] || continue
    jq -e -s 'length == 1 and (.[0] | type == "object")' "${f}" > /dev/null \
      || { echo "error   ${f}: expected exactly one JSON object" >&2; exit 1; }
  done
  if [ -f "${SETTINGS}" ]; then
    merged="$(jq --slurpfile m "${MANAGED}" "${MERGE_MANAGED}" "${SETTINGS}")"
    current="$(jq -S . "${SETTINGS}")"
  else
    merged="$(jq -n --slurpfile m "${MANAGED}" '$m[0]')"
    current='{}'
  fi
  if [ "${current}" = "$(printf '%s\n' "${merged}" | jq -S .)" ]; then
    echo "ok      settings.json managed keys"
  else
    if [ -f "${SETTINGS}" ]; then
      backup_dir
      mkdir -p "${BACKUP_DIR}/.claude"
      cp "${SETTINGS}" "${BACKUP_DIR}/.claude/settings.json"
    fi
    tmp="$(mktemp "${CLAUDE_DIR}/settings.json.XXXXXX")"
    trap 'rm -f "${tmp}"' EXIT
    printf '%s\n' "${merged}" > "${tmp}"
    mv "${tmp}" "${SETTINGS}"
    trap - EXIT
    echo "merge   settings.json <- claude/settings.managed.json"
  fi
fi

# Wire the versioned pre-commit hook (gitleaks secret scan).
git -C "${REPO_DIR}" config core.hooksPath hooks
echo "hooks   core.hooksPath = hooks"
# aa-claude ships no hooks: the same scan guards its commits, by absolute path from its own checkout.
if [ -e "${REPO_DIR}/claude/.git" ]; then
  git -C "${REPO_DIR}/claude" config core.hooksPath "${REPO_REAL}/hooks"
  echo "hooks   claude: core.hooksPath = ${REPO_REAL}/hooks"
fi

# Shared memory (private submodule) runs last, so its failure can't stop the rest.
# `git pull --recurse-submodules` never initializes a submodule added upstream.
MEMO_FAILED=""
# Batch-mode SSH so an unknown host or a locked key fails instead of waiting for a person, unless the
# machine already routes git's SSH (GIT_SSH_COMMAND, GIT_SSH, core.sshCommand), which must win.
if [ ! -f "${REPO_DIR}/memo/install.sh" ]; then
  if [ -z "${GIT_SSH_COMMAND:-}${GIT_SSH:-}" ] && ! git -C "${REPO_DIR}" config core.sshCommand >/dev/null; then
    export GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=15"
  fi
  if ! init_err="$(GIT_TERMINAL_PROMPT=0 git -C "${REPO_DIR}" submodule update --init memo 2>&1)"; then
    echo "warn    memo submodule init failed: ${init_err##*$'\n'}" >&2
  fi
fi
# Shells that skip the login profile (`ssh host cmd`) often lack bun's default install dir.
if ! command -v bun >/dev/null && [ -x "${HOME}/.bun/bin/bun" ]; then
  PATH="${HOME}/.bun/bin:${PATH}"
fi
if [ ! -f "${REPO_DIR}/memo/install.sh" ]; then
  if [ -f "${REPO_DIR}/claude/AGENTS.md" ]; then
    echo "error   memo submodule unavailable, yet claude/AGENTS.md tells every session to use memo" >&2
    MEMO_FAILED=1
  else
    echo "skip    memo (private submodule not initialized)"
  fi
elif bash "${REPO_DIR}/memo/install.sh"; then
  echo "ok      memo"
else
  MEMO_FAILED=1
fi

if [ -n "${MEMO_FAILED}" ]; then
  echo "FAILED  memo: fix it and rerun; start no agent session here until \`memo status\` says ready" >&2
  exit 1
fi
echo "done."
