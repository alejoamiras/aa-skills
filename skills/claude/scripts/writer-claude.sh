#!/usr/bin/env bash
# writer-claude — a Claude Code session that edits one linked worktree for the session that starts it (its director),
# one `claude -p` turn at a time; the director reviews the diff, runs the commands and commits. Linux only. The core is
# lib/writer.sh; the consult scripts beside this one stay read-only.
#
#   writer-claude.sh start <worktree> <prompt-file> [--name <slug>] [--model <m>] [--effort <e>] [--timeout <min>]
#       The worktree: the top of a linked worktree under .claude/worktrees/ (agent-worktree new <slug> --no-start
#       --no-carry), not the director's own. Model and effort default to claude.writer.* in lib/models.json; a turn
#       ends at --timeout minutes (default 60, at most 240). Exit 0 turn 1 running, printing WRITER, WRITER_FAMILY,
#       WRITER_RUNG, WRITER_LOG and WRITER_SEEN=0 · 2 refused, nothing created · 3 another start, send or stop holds
#       the lock · 4 the first turn recorded no session within 30 s (moved aside, its last lines shown)
#   writer-claude.sh send <slug> <prompt-file>
#       the next turn, resuming the same session; start's checks run again. Exit 0 started, printing WRITER_TURN ·
#       3 a turn is running (wait first) · 1 gone · 2 usage, refused or another director's writer
#   writer-claude.sh wait <slug> <seen> [--timeout <s>]
#       every turn after <seen> (default 540 s, at most 570). Exit 0 new turns · 3 busy at the timeout (wait again,
#       never resend) or idle · 1 gone · 2 usage or another director's writer
#   writer-claude.sh stop <slug> [--force]
#       ends the turn in flight. Exit 0 stopped or already gone · 1 something outlived KILL · 2 usage or another
#       director's writer (--force only on the owner's request)
#
# Rung 1: Read, Grep, Glob, Edit and Write, with edits accepted and nothing else allowed (-p, --permission-prompts
# none); --restricted confines those tools to the worktree, --safe-mode and --strict-mcp-config drop the owner's
# instructions, hooks, skills and MCP servers. No Bash: Claude's own Bash sandbox has not been shown to start here, so
# the director runs the tests. A director whose launch flags prove rung 1 or higher (acceptEdits, auto, or no
# permission checks) may start it; denied= counts the tool calls refused.
#
# Env: CLAUDE_ACCOUNT  a claude-usage roster account, best (the default), other, or main; resolved once and recorded
#                     as its key, so every turn stays on it. Without claude-usage: the ~/.claude login.

set -uo pipefail
# install.sh links the skill dir, so the repository's lib/ is reached through this file's physical dir; only a regular
# file of this user's is sourced.
WR_SELF="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" 2> /dev/null && pwd -P)/${BASH_SOURCE[0]##*/}"
LIB="$(cd -P -- "${WR_SELF%/*}/../../../lib" 2> /dev/null && pwd -P)" || LIB=""
if [[ ! -O $LIB || ! -f $LIB/writer.sh || -L $LIB/writer.sh || ! -r $LIB/writer.sh || ! -O $LIB/writer.sh ]]; then
  echo "ERROR: lib/writer.sh is missing, unreadable, a symlink or not yours: this script runs from a clone of the repository" >&2
  exit 2
fi
WR_FAMILY=claude
# shellcheck source=SCRIPTDIR/../../../lib/writer.sh
. "$LIB/writer.sh"

wr_claude_rung() { WR_RUNG=1 WR_NEED=1 WR_NOTE=""; }

wr_claude_defaults() {
  WR_MODEL=${WR_MODEL:-$(consult_model claude.writer.model)} || exit 2
  WR_EFFORT=${WR_EFFORT:-$(consult_model claude.writer.effort)} || exit 2
}

# The account's key (consult_claude_account), the session's id, chosen here and passed to turn 1, and the roster root
# claude-usage reads, made absolute.
wr_claude_prepare() {
  local root=${CLAUDE_ACCOUNTS_ROOT:-} sid
  consult_claude_account "${CLAUDE_ACCOUNT:-best}" "$WR_MODEL" "${CLAUDE_ACCOUNT:-}"
  WR_ACCOUNT=$ACCOUNT_KEY
  [[ -z $root || $root == /* ]] || root="$PWD/$root"
  sid=$(cat /proc/sys/kernel/random/uuid 2> /dev/null)
  [[ $sid =~ ^[0-9a-f-]{36}$ ]] || wr_die 2 "cannot make a session id"
  WR_META_X=("session0=$sid" "accounts_root=$root")
}

wr_claude_argv() {
  local acct root s0
  local tools="Read,Grep,Glob,Edit,Write"
  local -a a=(-p --safe-mode --restricted --strict-mcp-config --tools "$tools" --permission-mode acceptEdits
    --permission-prompts none --output-format stream-json --verbose --model "$WR_MODEL" --effort "$WR_EFFORT")
  s0=$(wr_meta session0)
  [[ $s0 =~ $WR_UUID ]] || wr_die 2 "the recorded session0 is not a session id"
  if (($1 == 1)); then a+=(--session-id "$s0"); else a+=(--resume "$WR_SID"); fi
  acct=$(wr_meta account) root=$(wr_meta accounts_root)
  WR_ARGV=(claude "${a[@]}")
  [[ -n $acct ]] && WR_ARGV=(claude-usage run "=$acct" "${a[@]}")
  WR_ENVX=()
  [[ -n $root ]] && WR_ENVX=("CLAUDE_ACCOUNTS_ROOT=$root")
}

# The session id: the init event's, which must be the one turn 1 was given.
wr_claude_session() {
  local s
  s=$(head -n 50 "$WR_STATE/turn-$1.jsonl" 2> /dev/null | jq -rR 'fromjson? // empty | objects | select(.type == "system" and .subtype == "init") | .session_id // empty' 2> /dev/null | head -n 1)
  [[ -n $s && $s == "$(wr_meta session0)" ]] && printf '%s\n' "$s"
}

# Status, tokens (every input and output token of the result's usage) and denied (its permission_denials) from turn
# $1's result event and exit code $2; the answer is the result's text.
wr_claude_parse() {
  local j="$WR_STATE/turn-$1.jsonl" r
  r=$(jq -nrR '[inputs | fromjson? // empty | objects | select(.type == "result")] | last // {} | . as $r
    | (.usage // {}) as $u
    | (if ($r | length) == 0 then "error"
       elif .is_error == true or .subtype != "success" then
         (if ((.result // "") | tostring | test("usage limit|rate limit|limit reached|hit your limit"; "i")) then "limit" else "error" end)
       else "ok" end) as $s
    | "\($s) \(if ($u | length) > 0 then [$u.input_tokens, $u.output_tokens, $u.cache_read_input_tokens, $u.cache_creation_input_tokens] | map(. // 0) | add else "?" end) \(if .permission_denials then (.permission_denials | length) else "?" end)",
      (.result // "no result event: see turn-'"$1"'.err in the state dir" | tostring)' < "$j" 2> /dev/null) || r=""
  read -r WR_P_STATUS WR_P_TOKENS WR_P_DENIED <<< "${r%%$'\n'*}"
  [[ -n ${WR_P_STATUS} ]] || WR_P_STATUS=error WR_P_TOKENS='?' WR_P_DENIED='?'
  (($2 == 0)) || [[ ${WR_P_STATUS} == limit ]] || WR_P_STATUS=error
  [[ $r == *$'\n'* ]] && printf '%s\n' "${r#*$'\n'}" > "$WR_STATE/turn-$1.answer.part"
}

wr_main "$@"
