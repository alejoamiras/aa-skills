#!/usr/bin/env bash
# Smoke test for bin/agents-usage: a copy in a staged bin beside three stub tools that record their arguments, run
# through a link from a dir of decoy tools, as install.sh links it. No real tool runs.
set -uo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
BASE="${XDG_CACHE_HOME:-$HOME/.cache}"
{ mkdir -p "$BASE" && S="$(mktemp -d "$BASE/smoke-agents-usage.XXXXXX")"; } || { echo "FAIL  fixture setup: a dir"; exit 1; }
trap 'if [ -n "${KEEP:-}" ]; then echo "kept $S"; else rm -rf "$S"; fi' EXIT
FAIL=0
au_t() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }

{ mkdir -p "$S/bin" "$S/link" && cp "$ROOT/bin/agents-usage" "$S/bin/" && ln -s "$S/bin/agents-usage" "$S/link/agents-usage"; } ||
  { echo "FAIL  fixture setup: the staged bin"; exit 1; }
for t in claude codex gemini; do
  # A stub appends "<tool> <argc> [<args>]" to calls and prints one line; AU_FAIL=<tool> makes that one fail.
  printf '#!/bin/sh\necho "%s $# [$*]" >> "%s/calls"\n[ "${AU_FAIL:-}" = %s ] && { echo "%s-usage: broken" >&2; exit 1; }\necho "%s table [$*]"\n' \
    "$t" "$S" "$t" "$t" "$t" > "$S/bin/$t-usage" &&
    printf '#!/bin/sh\necho "decoy %s" >> "%s/calls"\n' "$t" "$S" > "$S/link/$t-usage" &&
    chmod +x "$S/bin/$t-usage" "$S/link/$t-usage" || { echo "FAIL  fixture setup: the $t stubs"; exit 1; }
done
AU="$S/link/agents-usage"
# Runs a call as <name>, from no recorded calls and with the decoys first on PATH: $S/<name>.out, .err, .rc and .calls
# (empty when no tool ran).
au_run() { local n="$1"; shift; rm -f "$S/calls"; PATH="$S/link:$PATH" "$@" < /dev/null > "$S/$n.out" 2> "$S/$n.err"; echo "$?" > "$S/$n.rc"; touch "$S/calls"; mv "$S/calls" "$S/$n.calls"; }

au_run a1 "$AU"
au_t "through the link: the three in order under their names, run from the real dir, exit 0, no colour off a terminal" sh -c '
  [ "$(cat "$1.rc")" = 0 ] && [ "$(cat "$1.out")" = "$(printf "claude\nclaude table []\n\ncodex\ncodex table []\n\ngemini\ngemini table []")" ] &&
  [ "$(cat "$1.calls")" = "$(printf "claude 0 []\ncodex 0 []\ngemini 0 []")" ]' _ "$S/a1"
au_run a2 "$AU" --exact
au_t "--exact reaches each tool" sh -c '[ "$(cat "$1.rc")" = 0 ] && [ "$(cat "$1.calls")" = "$(printf "claude 1 [--exact]\ncodex 1 [--exact]\ngemini 1 [--exact]")" ]' _ "$S/a2"
au_run a3 env AU_FAIL=codex "$AU"
au_t "a tool that fails: its error shows, the next still runs, exit 1" sh -c '[ "$(cat "$1.rc")" = 1 ] && grep -qx "codex-usage: broken" "$1.err" &&
  grep -qx codex "$1.out" && grep -qx "gemini table \[\]" "$1.out"' _ "$S/a3"
au_run a4 "$AU" --exact now
au_run a5 "$AU" table
au_t "a usage error exits 2 and runs no tool" sh -c '[ "$(cat "$1.rc")$(cat "$2.rc")" = 22 ] && grep -qx "usage: agents-usage \[--exact\]" "$1.err" &&
  [ ! -s "$1.calls" ] && [ ! -s "$2.calls" ] && [ ! -s "$1.out" ]' _ "$S/a4" "$S/a5"
{ mkdir -p "$S/norl" && printf '#!/bin/sh\nexit 1\n' > "$S/norl/readlink" && chmod +x "$S/norl/readlink"; } || echo "FAIL  fixture setup: a failing readlink"
au_run a6 env PATH="$S/norl:$S/link:$PATH" "$AU"
au_t "a link that cannot be read exits 1 before any output or tool" sh -c '[ "$(cat "$1.rc")" = 1 ] && [ ! -s "$1.out" ] && [ ! -s "$1.calls" ]' _ "$S/a6"
au_run h1 "$AU" -h
au_t "-h: the leading comment block, through the link" sh -c '[ "$(cat "$1.rc")" = 0 ] && head -n 1 "$1.out" | grep -q "^agents-usage — " &&
  grep -q "agents-usage --exact" "$1.out" && ! grep -q "^#" "$1.out" && [ ! -s "$1.calls" ]' _ "$S/h1"

exit "$FAIL"
