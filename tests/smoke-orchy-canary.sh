#!/usr/bin/env bash
# No project names, home paths or roster names anywhere in the orchy skills, their release tests and mocks. Roster names
# are private: they are read from the machine's account roots (a runner has none) and never written here.
set -euo pipefail
set -E; trap 'E=$?; [ "$BASHPID" != "$$" ] || echo "FAIL: line $LINENO exited $E: $BASH_COMMAND" >&2' ERR   # set -e alone exits silently
HERE=$(cd "$(dirname "$0")/.." && pwd); K="$HERE/skills/start-orchy"
T=$(mktemp -d -t orchy-canary-XXXX); trap 'rm -rf "$T"' EXIT
NAME='^[A-Za-z0-9_-][A-Za-z0-9._-]*$'
roster_name() { [[ $1 =~ $NAME && $1 != main ]] && printf '|%s' "${1//./\\.}"; return 0; }
# canary <claude accounts root> <codex accounts root> <skipped dir> <path>...: the lines carrying such text outside that
# dir; 0 some, 1 none, 2 could not look
canary() {
  local r d k l labels line names='' hits out='' rc=0 skip=${3%/}/ re='nulo|Nulo|program-2|program2|/mnt/user-data|/Users/|GzKw77'
  for r in "$1" "$2"; do [ -e "$r" ] || continue; [ -d "$r" ] && [ -r "$r" ] && [ -x "$r" ] || return 2
    for d in "$r"/*/; do [ ! -d "$d" ] || { k=${d%/}; names+=$(roster_name "${k##*/}"); }; done
    [ -f "$r/labels.conf" ] || continue; labels=$(cat "$r/labels.conf") || return 2
    # a label can outlive its account directory
    while IFS='=' read -r k l; do [[ $k =~ $NAME && $k != main && -d $r/$k ]] || continue; names+=$(roster_name "$l"); done <<<"$labels"
  done; shift 3
  # roster_re's boundary: a dot or a hyphen ends a name, so one before a full stop or inside a key derived from it still matches
  [ -z "$names" ] || re="$re|(^|[^A-Za-z0-9_])(${names#|})(\$|[^A-Za-z0-9_])"
  # -a keeps grep from suppressing matches in binary files
  hits=$(grep -rnaE --include='*.md' --include='*.sh' --include='*.py' --include='*.js' --include='*.ts' --include='*.json' --include='*.cjs' \
    --include='*.yml' --include='*.jq' --include=gh -e "$re" -- "$@") || rc=$?; [ "$rc" -le 1 ] || return 2
  while IFS= read -r line; do [[ -z $line || $line == "$skip"* ]] || out+=$line$'\n'; done <<<"$hits"
  [ -n "$out" ] || return 1; printf '%s' "$out"
}

PL="$T/planted"; mkdir -p "$T/ros/acct-zz" "$PL/page/fixtures" "$PL/page/fixtures-kept"; echo acct-zz | tee "$PL/page/fixtures/f.md" > "$PL/page/fixtures-kept/g.md"
printf 'acct-zz\n\0\n' > "$PL/n.md"
printf '%s\n' 'acct-zz=zz.label' 'main=slot.label' 'acct-gone=gone.label' '=nokey.label' '../planted=up.label' 'acct-zz' 'lone.label' > "$T/ros/labels.conf"
printf '%s\n' 'CLAUDE_ACCOUNT=acct-zz' 'it ran on zz.label.' 'acct-zzz, zzxlabel, slot.label, gone.label, nokey.label, up.label and lone.label name no account' \
  'a/page/fixtures/b holds acct-zz' > "$PL/a.md"
want=$(printf '%s\n' "$PL/a.md:1:CLAUDE_ACCOUNT=acct-zz" "$PL/a.md:2:it ran on zz.label." "$PL/a.md:4:a/page/fixtures/b holds acct-zz" "$PL/n.md:1:acct-zz" \
  "$PL/page/fixtures-kept/g.md:1:acct-zz" | sort)
o=$(canary "$T/ros" "$T/no-roster" "$PL/page/fixtures" "$PL" | sort) && [ "$o" = "$want" ] ||
  { echo "FAIL: the canary did not match exactly a roster key and a label outside the skipped directory: $o" >&2; exit 1; }
rc=0; canary "$T/ros" "$T/no-roster" "$PL/page/fixtures" "$PL" "$T/absent.md" > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || { echo "FAIL: a scan that could not read a path passed for a verdict ($rc)" >&2; exit 1; }

rc=0; canary "${CLAUDE_ACCOUNTS_ROOT:-$HOME/.claude-accounts}" "${CODEX_ACCOUNTS_ROOT:-$HOME/.codex-accounts}" "$K/page/fixtures" "$K" "$HERE/skills/pause-orchy" \
  "$HERE/skills/my-stack" "$HERE/tests/orchy-release-profile.test.ts" "$HERE/tests/live-orchy-release.sh" "$HERE/tests/mocks/orchy/release" || rc=$?
case $rc in 1) ;; 0) echo "FAIL: project-specific text or a roster name in the skill" >&2; exit 1;; *) echo "FAIL: the canary could not read a roster or a scanned file" >&2; exit 1;; esac
echo "smoke-orchy-canary: ok"
