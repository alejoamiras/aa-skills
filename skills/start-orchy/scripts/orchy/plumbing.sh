# shellcheck shell=bash
# Process identity, the event log, the name checks every part shares, and the runner for the TypeScript checks.
utc_now() { date -u +%FT%TZ; }
ev() { # ev <kind> [k=v | k:=<json>]...: one orchy.event/1 line in $H/events.jsonl; ids only, never text, account names or paths
  local kind=$1 a args=(); shift
  for a in "$@"; do case "$a" in *:=*) args+=(--argjson "${a%%:=*}" "${a#*:=}");; *) args+=(--arg "${a%%=*}" "${a#*=}");; esac; done
  # one write under 1 KiB, so atomic under O_APPEND; a failed write never changes the caller's output or exit code
  local f="$H/events.jsonl"; if [ -L "$f" ] || { [ -e "$f" ] && [ ! -f "$f" ]; }; then return 0; fi
  { jq -nc --arg kind "$kind" --arg at "$(utc_now)" "${args[@]}" '{schema: "orchy.event/1"} + $ARGS.named' >> "$f"; } 2>/dev/null || true
}
pid_start() { awk '{print $22}' "/proc/$1/stat" 2>/dev/null || echo ""; }   # a pid is reused; its start time is not
alive() { # alive <pid> [<start>]: the process exists, is a claude, claude-usage or codex run, and has the recorded start time
  # (a Codex lead's pid is its native binary, or the npm launcher codex.js where that one spawns it)
  local p=$1 s=${2:-}; [ -n "$p" ] || return 1
  ps -o args= -p "$p" 2>/dev/null | grep -qE '(^|/)(claude|claude-usage|codex|codex\.js)( |$)' || return 1
  [ -z "$s" ] || [ "$(pid_start "$p")" = "$s" ]
}
watcher_alive() { local f=$1; [ -f "$f" ] || return 1; read -r p s < "$f"; [ -n "$p" ] && [ -d "/proc/$p" ] && { [ -z "${s:-}" ] || [ "$(pid_start "$p")" = "$s" ]; }; }
lead_rows() { for f in "$H"/leads/*.started; do [ -f "$f" ] || continue; read -r pid st acct _ weight _ < "$f"; alive "$pid" "$st" && echo "$(basename "$f" .started) $acct ${weight:-heavy} $pid"; done; }
newest_proc() { # newest_proc <pid> <ps -eo pid=,ppid=,etimes=,args= rows>: "<age_s><TAB><cmd ≤80>" of the youngest process below pid, or nothing
  awk -v r="$1" '
    { pid=$1; par[pid]=$2; et[pid]=$3; sub(/^[ \t]*[0-9]+[ \t]+[0-9]+[ \t]+[0-9]+[ \t]+/, ""); cmd[pid]=$0 }
    END { s[r]=1; c=1; while (c) { c=0; for (x in par) if (!(x in s) && (par[x] in s)) { s[x]=1; c=1 } }
          best=""; for (x in s) if (x != r && (best == "" || et[x] < et[best])) best=x
          if (best != "") printf "%d\t%s", et[best], substr(cmd[best], 1, 80) }' <<<"$2"
}
sha_ok() { [[ "$1" =~ ^[0-9a-f]{40}$ ]]; }
name_ok() { [[ "$1" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]; }   # a slug or a file name: no path, nothing dot- or dash-led
# A report's markers: the reader's ERE, plus LEAD_DONE <lane> <arc> spelling the report's own key <lane>-<arc>, the arc its last
# "-" segment, which reports.py builds alike; name_ok leaves "." the one ERE metacharacter in it
marker_rx() { local k=${1%.md} d; d="LEAD_DONE ${k%-*} ${k##*-}"   # marker_rx <report file name> <ERE>
  if [[ "$1" == "$k.md" && "$k" =~ .-[^-]+$ ]] && name_ok "$k"; then printf '%s|%s' "$2" "${d//./\\.}"; else printf '%s' "$2"; fi; }
ref_ok() { [[ "$1" =~ ^[A-Za-z0-9._/-]{1,100}$ && "$1" != *..* && "$1" != [-/]* ]]; }   # branch, ref and tag names, safe in an API path as written
# named_claude <pid>: it calls itself claude, by comm or by argv[0]'s first word. A background session runs Claude Code's
# version file by its path, so its comm is the version (2.1.339), and retitles itself: argv[0] "claude bg-spare".
named_claude() {
  local a=""
  [ "$(ps -o comm= -p "$1" 2>/dev/null)" = claude ] && return 0
  IFS= read -r -d '' a 2>/dev/null < "/proc/$1/cmdline"; a=${a%% *}
  [ "${a##*/}" = claude ]
}
# session_pid: the orchestrator session: $CLAUDE_PID while it is a live process named claude, else the nearest named_claude
# ancestor, else (a test, a plain shell) the caller's parent. argv[0] counts only in an ancestor: any caller can set CLAUDE_PID.
session_pid() {
  local p=${CLAUDE_PID:-}
  if [[ "$p" =~ ^[0-9]+$ ]] && [ "$(ps -o comm= -p "$p" 2>/dev/null)" = claude ]; then echo "$p"; return; fi
  p=$PPID; while [ "$p" -gt 1 ] 2>/dev/null; do named_claude "$p" && { echo "$p"; return; }; p=$(awk '{print $4}' "/proc/$p/stat" 2>/dev/null || echo 1); done; echo "$PPID"
}
# tool <set> <name> <fallback>: a tool as the viewer's unit finds it, whose PATH lacks ~/.bun/bin and ~/.local/bin and
# which sets no tool variable: the variable, else the name on PATH, else the install's own path
tool() { if [ -n "$1" ]; then echo "$1"; elif command -v "$2" >/dev/null 2>&1; then command -v "$2"; elif [ -x "$3" ]; then echo "$3"; else echo "$2"; fi; }
bun_path() { tool "${ORCHY_BUN:-}" bun "${HOME:-}/.bun/bin/bun"; }
gitleaks_path() { tool "${ORCHY_GITLEAKS:-}" gitleaks "${HOME:-}/.local/bin/gitleaks"; }
# ts_run <module> <arg>...: orchy/<module>.ts under bun, from its own directory, so no bunfig.toml or .env of the caller's
# repo reaches it; the arguments go NUL-separated on stdin (args.ts). Never on the path of state, ask list or receipt:
# those viewers run where bun may not be installed at all.
ts_run() { local b; b=$(bun_path); printf '%s\0' "${@:2}" | (cd "$SCRIPTS/orchy" && exec "$b" "./$1.ts"); }
# ts_body <module> <arg>...: ts_run with this shell's stdin after the arguments, so a body never passes through a variable
ts_body() { local b; b=$(bun_path); { printf '%s\0' "${@:2}"; cat; } | (cd "$SCRIPTS/orchy" && exec "$b" "./$1.ts"); }
# abs_path <var>: the path in var made to name its file from ts_run's directory: an existing file's real path, since a
# path through /proc/self/cwd resolves against the reader's directory, unless that lies under /proc/<pid>, which for
# /proc/self is realpath's own; else anchored at pwd -P, so a missing file fails as it did. The . keeps $(...) from
# dropping a trailing newline.
abs_path() {
  local -n _p=$1; local r
  [ -n "$_p" ] || return 0
  if r=$(realpath -e -- "$_p" 2>/dev/null && echo .) && [[ $r != /proc/[0-9]* ]]; then _p=${r%$'\n.'}
  elif [[ $_p != /* ]] && r=$(pwd -P && echo .); then _p="${r%$'\n.'}/$_p"; fi
}
