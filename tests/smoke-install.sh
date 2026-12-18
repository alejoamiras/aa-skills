#!/usr/bin/env bash
# Smoke test for install.sh's per-platform skills: a copy of install.sh in a throwaway repo with two fake skills, one
# limited by a `platforms` file, installed into a throwaway HOME under a faked `uname -s`. The real HOME is never touched.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$S"' EXIT
R="$S/repo"
FAIL=0

assert_install() { local label="$1"; shift; if "$@" >/dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }

mkdir -p "$R/skills/anywhere" "$R/skills/linuxy" "$S/fake" "$S/home/.claude/skills" "$S/home/.agents/skills" "$S/elsewhere"
cp "$ROOT/install.sh" "$R/"
echo '# anywhere' > "$R/skills/anywhere/SKILL.md"
echo '# linuxy' > "$R/skills/linuxy/SKILL.md"
printf 'Linux\n' > "$R/skills/linuxy/platforms"
git -C "$R" init -q -b main
printf '#!/bin/sh\n[ "$1" = -s ] && echo "$FAKE_OS" || exec /usr/bin/uname "$@"\n' > "$S/fake/uname"
# Every install reads the same second, as back-to-back runs often do.
printf '#!/bin/sh\necho 20000101-000000\n' > "$S/fake/date"
chmod +x "$S/fake/uname" "$S/fake/date"

install_as() { env HOME="$S/home" PATH="$S/fake:$PATH" FAKE_OS="$1" bash "${3:-$R}/install.sh" > "$S/out.${2:-$1}" 2>&1; }
linked() { [ "$(readlink "$S/home/$1/skills/$2")" = "$R/skills/$2" ]; }

# An earlier install, run through a symlinked alias of the clone, linked linuxy into ~/.claude; ~/.agents holds
# someone else's skill of the same name.
ln -s "$R" "$S/alias"
ln -s "$S/alias/skills/linuxy" "$S/home/.claude/skills/linuxy"
ln -s "$S/elsewhere" "$S/home/.agents/skills/linuxy"

install_as Darwin; rc=$?
assert_install "darwin: install succeeds" test "$rc" = 0
assert_install "darwin: a skill without platforms links into both roots" eval 'linked .claude anywhere && linked .agents anywhere'
assert_install "darwin: a Linux-only skill's earlier link into this clone, through an alias, is removed" test ! -L "$S/home/.claude/skills/linuxy"
assert_install "darwin: a same-named link to somewhere else is left alone" test "$(readlink "$S/home/.agents/skills/linuxy")" = "$S/elsewhere"
assert_install "darwin: the skip names the platforms" grep -qx 'skip    linuxy (Linux only)' "$S/out.Darwin"
assert_install "darwin: no private plugin, so a skip and no link" eval 'grep -qx "skip    shared-mcp (no claude/shared-mcp plugin)" "$S/out.Darwin" && test ! -L "$S/home/.claude/skills/shared-mcp"'

install_as Linux; rc=$?
assert_install "linux: install succeeds" test "$rc" = 0
assert_install "linux: the Linux-only skill links into both roots" eval 'linked .claude linuxy && linked .agents linuxy'

# The private submodule, initialized, holding the shared MCP plugin; installed through the alias.
mkdir -p "$R/claude/shared-mcp/.claude-plugin"
git -C "$R/claude" init -q -b main
echo '{"name":"shared-mcp"}' > "$R/claude/shared-mcp/.claude-plugin/plugin.json"
install_as Linux plugin "$S/alias"; rc=$?
assert_install "plugin: install succeeds" test "$rc" = 0
assert_install "plugin: linked for Claude Code only" eval 'test "$(readlink "$S/home/.claude/skills/shared-mcp")" = "$S/alias/claude/shared-mcp" && test ! -e "$S/home/.agents/skills/shared-mcp"'
assert_install "plugin: the submodule's commits get this repo's hooks, by physical path" test "$(git -C "$R/claude" config core.hooksPath)" = "$R/hooks"
mkdir -p "$R/hooks"; printf '#!/bin/sh\ntouch "%s/hook-ran"\n' "$S" > "$R/hooks/pre-commit"; chmod +x "$R/hooks/pre-commit"
git -C "$R/claude" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m t > /dev/null 2>&1
assert_install "plugin: a commit in the submodule runs that hook" test -e "$S/hook-ran"
rm "$R/claude/shared-mcp/.claude-plugin/plugin.json"
install_as Linux unplugged; rc=$?
assert_install "unplugged: its link, made through the alias, is removed" eval 'test "$rc" = 0 && test ! -L "$S/home/.claude/skills/shared-mcp"'
ln -s "$S/elsewhere/shared-mcp" "$S/home/.claude/skills/shared-mcp"
install_as Linux foreign
assert_install "unplugged: someone else's link of that name is left alone" test "$(readlink "$S/home/.claude/skills/shared-mcp")" = "$S/elsewhere/shared-mcp"
assert_install "same second: each run's backups stay out of the clone and of someone else's skill" eval 'links="$(find "$R/skills" "$S/elsewhere" -type l)" && test -z "$links"'

echo ""
if [ "$FAIL" = 0 ]; then echo "ALL SMOKE TESTS PASSED"; else sed 's/^/  | /' "$S"/out.*; echo "SMOKE FAILURES PRESENT"; exit 1; fi
