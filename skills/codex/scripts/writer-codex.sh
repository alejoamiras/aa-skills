#!/usr/bin/env bash
# writer-codex — a Codex session that edits one linked worktree for the session that starts it (its director), one
# `codex exec` turn at a time; the director reviews the diff and commits. Linux only. The core is lib/writer.sh.
#
#   writer-codex.sh start <worktree> <prompt-file> [--name <slug>] [--model <m>] [--effort <e>] [--timeout <min>]
#       The worktree: the top of a linked worktree under .claude/worktrees/ (agent-worktree new <slug> --no-start
#       --no-carry), not the director's own. Model and effort default to codex.writer.* in lib/models.json; a turn
#       ends at --timeout minutes (default 60, at most 240). Exit 0 turn 1 running, printing WRITER, WRITER_FAMILY,
#       WRITER_RUNG, WRITER_LOG and WRITER_SEEN=0 · 2 refused, nothing created · 3 another start, send or stop holds
#       the lock · 4 the first turn recorded no session within 30 s (moved aside, its last lines shown)
#   writer-codex.sh send <slug> <prompt-file>
#       the next turn, resuming the same session; start's checks run again. Exit 0 started, printing WRITER_TURN ·
#       3 a turn is running (wait first) · 1 gone · 2 usage, refused or another director's writer
#   writer-codex.sh wait <slug> <seen> [--timeout <s>]
#       every turn after <seen> (default 540 s, at most 570). Exit 0 new turns · 3 busy at the timeout (wait again,
#       never resend) or idle · 1 gone · 2 usage or another director's writer
#   writer-codex.sh stop <slug> [--force]
#       ends the turn in flight and everything it started. Exit 0 stopped or already gone · 1 something outlived KILL
#       · 2 usage or another director's writer (--force only on the owner's request)
#
# Rung: on a host whose ~/.agents/codex-sandbox says approve-for-me (Codex's sandbox cannot start), the writer runs
# with --approve-for-me, rung 2: Codex's reviewer decides each escalation, and nothing confines an approved command.
# A director proving rung 2 (auto mode, --approve-for-me) or higher starts it. The live check on such a host saw the
# reviewer deny no command (issue #240), so the writer may do what an auto-mode director would be asked about; the
# owner accepts that. Rung 1, Codex's own sandbox, is switched off until a live check passes on a host where that
# sandbox starts.
#
# Env: CODEX_ACCOUNT  a codex-usage roster account, or best (the default when codex-usage is on PATH); recorded, so
#                     every turn stays on it. Without codex-usage: CODEX_HOME, else ~/.codex.
#
# Each turn line reads: turn <n>: from=director status=ok|error|limit|timeout|interrupted tokens=<n>|? denied=<n>|?
# changed=<n>|unknown head=moved|same|unknown gitconfig=changed|same|unknown, then "| "-led changed paths and the
# answer's last 8000 bytes. On gitconfig=changed or unknown run no git in that tree; on head=moved commit nothing. On
# changed=unknown with gitconfig=same the list of paths is incomplete (the scan of changed or ignored paths failed), so
# run nothing from the tree until you have inspected it yourself; report it.

set -uo pipefail
# install.sh links the skill dir, so the repository's lib/ is reached through this file's physical dir; only a regular
# file of this user's is sourced.
WR_SELF="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" 2> /dev/null && pwd -P)/${BASH_SOURCE[0]##*/}"
LIB="$(cd -P -- "${WR_SELF%/*}/../../../lib" 2> /dev/null && pwd -P)" || LIB=""
if [[ ! -O $LIB || ! -f $LIB/writer.sh || -L $LIB/writer.sh || ! -r $LIB/writer.sh || ! -O $LIB/writer.sh ]]; then
  echo "ERROR: lib/writer.sh is missing, unreadable, a symlink or not yours: this script runs from a clone of the repository" >&2
  exit 2
fi
WR_FAMILY=codex
# shellcheck source=SCRIPTDIR/../../../lib/writer.sh
. "$LIB/writer.sh"

# Stable features that reach outside a turn's shell (`codex features list`); each turn turns them off.
WR_FEATURES_OFF=(apps plugins remote_plugin browser_use browser_use_external computer_use image_generation
  in_app_browser in_app_local_automation hooks skill_mcp_dependency_install)

wr_codex_rung() {
  local f="${HOME}/.agents/codex-sandbox" v=""
  [[ -r $f ]] && v=$(tr -d '[:space:]' < "$f")
  [[ -z $v || $v == approve-for-me ]] || wr_die 2 "$f must contain exactly: approve-for-me"
  [[ $v == approve-for-me ]] ||
    wr_die 2 "the rung-1 Codex writer (Codex's own sandbox) is switched off until a live check passes on a host where that sandbox starts (issue #238)"
  WR_RUNG=2 WR_NEED=2 WR_NOTE=$WR_HOST_NOTE
}

wr_codex_defaults() {
  WR_MODEL=${WR_MODEL:-$(consult_model codex.writer.model)} || exit 2
  WR_EFFORT=${WR_EFFORT:-$(consult_model codex.writer.effort)} || exit 2
}

# The CLI floor for the model, then the account, recorded as its CODEX_HOME.
wr_codex_prepare() {
  (PATH=$WR_CLIPATH consult_codex_floor "$WR_MODEL") || exit 2
  if [[ -n ${CODEX_ACCOUNT:-} ]] || command -v codex-usage > /dev/null; then
    consult_codex_home "${CODEX_ACCOUNT:-best}"
  fi
  WR_ACCOUNT=$(cd -P -- "${CODEX_HOME:-$HOME/.codex}" 2> /dev/null && pwd -P) || wr_die 2 "the Codex home is not a directory"
}

# Turn 1 starts the session in the worktree; later turns resume it from there and re-arm its reviewer, which a resume
# does not keep. Neither reads the account's config.toml or any rules file.
wr_codex_argv() {
  local f
  local -a a=(--json --ignore-user-config --ignore-rules)
  for f in "${WR_FEATURES_OFF[@]}"; do a+=(--disable "$f"); done
  a+=(--skip-git-repo-check -m "$WR_MODEL" -c "model_reasoning_effort=$WR_EFFORT" -c project_doc_max_bytes=131072
    -o "$WR_STATE/turn-$1.out")
  if (($1 == 1)); then
    WR_ARGV=(codex exec "${a[@]}" --approve-for-me -C "$WR_WT" -)
  else
    WR_ARGV=(codex exec resume "$WR_SID" "${a[@]}" -c 'approvals_reviewer="auto_review"' -)
  fi
  WR_ENVX=("CODEX_HOME=$(wr_meta account)")
}

# The session id: the first thread.started event's thread_id.
wr_codex_session() {
  head -n 1 "$WR_STATE/turn-$1.jsonl" 2> /dev/null | grep -oE '"thread_id":"[0-9a-f-]{36}"' | grep -oE '[0-9a-f-]{36}'
}

# Status, tokens (input plus output over the turn's turn.completed events) and denied (declined commands) from turn
# $1's events and exit code $2; the answer is the last message, or the last error's text.
# A turn that completed is ok though it logged errors (a dropped stream it retried); a failed one never is.
wr_codex_parse() {
  local j="$WR_STATE/turn-$1.jsonl" r
  r=$(jq -nrR '[inputs | fromjson? // empty | objects] as $e
    | ([$e[] | select(.type == "turn.completed") | .usage | ((.input_tokens // 0) + (.output_tokens // 0))]) as $t
    | ([$e[] | select(.type == "error" or .type == "turn.failed") | (.message // .error.message // "") | tostring]) as $err
    | ([$e[] | select(.type == "turn.failed")] | length) as $failed
    | (($err | join(" ") | test("usage limit|rate limit|quota|hit your"; "i")) as $lim
       | if $failed > 0 then (if $lim then "limit" else "error" end)
         elif ([$e[] | select(.type == "turn.completed")] | length) > 0 then "ok"
         elif $lim then "limit" else "error" end) as $s
    | "\($s) \(if ($t | length) > 0 then ($t | add) else "?" end) \([$e[] | select(.type == "item.completed" and .item.status == "declined")] | length)",
      ($err | last // "")' < "$j" 2> /dev/null) || r=""
  read -r WR_P_STATUS WR_P_TOKENS WR_P_DENIED <<< "${r%%$'\n'*}"
  [[ -n ${WR_P_STATUS} ]] || WR_P_STATUS=error WR_P_TOKENS='?' WR_P_DENIED='?'
  (($2 == 0)) || [[ ${WR_P_STATUS} == limit ]] || WR_P_STATUS=error
  if [[ -s $WR_STATE/turn-$1.out ]]; then
    cat -- "$WR_STATE/turn-$1.out" > "$WR_STATE/turn-$1.answer.part"
  elif [[ $r == *$'\n'?* ]]; then
    printf '%s\n' "${r#*$'\n'}" > "$WR_STATE/turn-$1.answer.part"
  fi
}

wr_main "$@"
