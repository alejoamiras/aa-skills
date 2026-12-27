#!/usr/bin/env bash
# No project name, home path or roster account name in my-stack and orchestrate; gitleaks sees none of these. Roster
# names are private: they are read from the machine's account roots, so CI, which has none, checks the rest only, and
# none is ever written here.
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d -t names-XXXX); trap 'rm -rf "$T"' EXIT
NAME='^[A-Za-z0-9_-][A-Za-z0-9._-]*$'
roster_name() { [[ $1 =~ $NAME && $1 != main ]] && printf '|%s' "${1//./\\.}"; return 0; }
# canary <claude accounts root> <codex accounts root> <path>...: the lines carrying such text; 0 some, 1 none, 2 could not look
canary() {
  local r d k l labels names='' rc=0 re='nulo|Nulo|/mnt/user-data|/Users/|/home/'
  for r in "$1" "$2"; do [ -e "$r" ] || continue; [ -d "$r" ] && [ -r "$r" ] && [ -x "$r" ] || return 2
    for d in "$r"/*/; do [ ! -d "$d" ] || { k=${d%/}; names+=$(roster_name "${k##*/}"); }; done
    [ -f "$r/labels.conf" ] || continue; labels=$(cat "$r/labels.conf") || return 2
    # a label can outlive its account directory
    while IFS='=' read -r k l; do [[ $k =~ $NAME && $k != main && -d $r/$k ]] || continue; names+=$(roster_name "$l"); done <<<"$labels"
  done; shift 2
  # a dot or a hyphen ends a name, so one before a full stop or inside a longer key still matches
  [ -z "$names" ] || re="$re|(^|[^A-Za-z0-9_])(${names#|})(\$|[^A-Za-z0-9_])"
  # -a: in a file with a NUL byte, grep would print no line
  grep -rnaE -e "$re" -- "$@" || rc=$?; [ "$rc" -le 1 ] || return 2; return "$rc"
}

PL="$T/planted"; mkdir -p "$T/ros/acct-zz" "$T/cdx/acct-yy" "$PL/sub"; echo acct-zz > "$PL/sub/g.md"
printf 'acct-zz\n\0\n' > "$PL/n.md"
printf '%s\n' 'acct-zz=zz.label' 'main=slot.label' 'acct-gone=gone.label' '=nokey.label' '../planted=up.label' 'acct-zz' 'lone.label' > "$T/ros/labels.conf"
printf '%s\n' 'CLAUDE_ACCOUNT=acct-zz' 'it ran on zz.label.' 'CODEX_ACCOUNT=acct-yy' 'cd /home/x' 'acct-zzz, zzxlabel, slot.label, gone.label, nokey.label, up.label and lone.label name no account' > "$PL/a.md"
want=$(printf '%s\n' "$PL/a.md:1:CLAUDE_ACCOUNT=acct-zz" "$PL/a.md:2:it ran on zz.label." "$PL/a.md:3:CODEX_ACCOUNT=acct-yy" "$PL/a.md:4:cd /home/x" "$PL/n.md:1:acct-zz" "$PL/sub/g.md:1:acct-zz" | sort)
o=$(canary "$T/ros" "$T/cdx" "$PL" | sort) && [ "$o" = "$want" ] ||
  { echo "FAIL: the canary did not match exactly a roster key and a label: $o" >&2; exit 1; }
rc=0; canary "$T/ros" "$T/no-roster" "$PL" "$T/absent.md" > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || { echo "FAIL: a scan that could not read a path passed for a verdict ($rc)" >&2; exit 1; }

rc=0; canary "${CLAUDE_ACCOUNTS_ROOT:-$HOME/.claude-accounts}" "${CODEX_ACCOUNTS_ROOT:-$HOME/.codex-accounts}" \
  "$HERE/skills/my-stack" "$HERE/skills/orchestrate" || rc=$?
case $rc in 1) ;; 0) echo "FAIL: a project name, a home path or a roster name in a skill" >&2; exit 1;; *) echo "FAIL: the canary could not read a roster or a scanned file" >&2; exit 1;; esac
echo "smoke-names: ok"
