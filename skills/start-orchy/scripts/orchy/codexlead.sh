# shellcheck shell=bash disable=SC2154 # d, p, cands, cmd, sid, dirs and a are orchy_launch's, set before each call
# A lane led by Codex (`launch|resume --harness codex`): its checks before the spawn lock and its command line. The lock,
# the count, the pick and the .started record stay leads.sh's.
oc_lib() { # oc_lib <file>: the repository's lib/<file>, checked before it is sourced
  local f; f=$(realpath -sm "$SCRIPTS/../../../lib/$1")
  [ -f "$f" ] && [ ! -L "$f" ] && [ -O "$f" ] || { echo "refused: $f is missing, a symlink or not yours" >&2; return 1; }
  # shellcheck source=/dev/null
  . "$f"
}
# oc_need: run once PATH is oc_path's. The codex found there, followed through its links, must lie outside the same
# roots; the lead runs that file by its path, the one whose version passes the floor. consult.sh holds the CLI floors,
# the memo line, the host note and the features turned off.
oc_need() {
  local r x; need codex; need codex-usage; oc_lib consult.sh || return 1
  OC_CODEX=$(realpath -e "$(command -v codex)") || { echo "refused: codex cannot be resolved" >&2; return 1; }
  for r in "$ROOT" "$WT_ROOT" "$CAP" "$H"; do x=$(realpath -m "$r"); case $OC_CODEX in "$x"/*) echo "refused: codex resolves into $x" >&2; return 1;; esac; done
  # alive() and lib/director.sh know a lead by that file's name: under another one it would run unseen by both
  case ${OC_CODEX##*/} in codex | codex.js) ;; *) echo "refused: codex resolves to ${OC_CODEX##*/}; orchy sees a Codex lead only as codex or codex.js" >&2; return 1;; esac
}
# oc_prepare <cands>: before the lock, everything a Codex spawn needs that can fail: the model and its CLI floor, the
# permission flags, the refusals, each candidate's CODEX_HOME and the prompt the lead reads on stdin.
oc_prepare() {
  local c h sb=""
  OC_MODEL=$(cfg_or leads.codex.model codex.lead.model) && OC_EFFORT=$(cfg_or leads.codex.effort codex.lead.effort) || exit 1
  (consult_codex_floor "$OC_MODEL" "$OC_CODEX") || exit 1
  OC_PM=$(cfg '.leads.codex.permission_mode // "auto"')
  case $OC_PM in
    auto) OC_PERM=(--approve-for-me);;
    bypass) OC_PERM=(--dangerously-bypass-approvals-and-sandbox);;
    *) echo "orchy: leads.codex.permission_mode must be auto or bypass" >&2; exit 1;;
  esac
  # A repository's .codex/ configures the CLI (hooks, MCP servers, trust) past --ignore-user-config.
  (consult_codex_tree "$d") || exit 1
  if [ -e "$HOME/.agents/codex-sandbox" ]; then sb=$(tr -d '[:space:]' < "$HOME/.agents/codex-sandbox") && [ "$sb" = approve-for-me ] \
    || { echo "refused: $HOME/.agents/codex-sandbox must contain exactly: approve-for-me" >&2; exit 1; }; fi
  [ -f "$H/briefs/_codex.md" ] || { echo "refused: no briefs/_codex.md: render templates/codex-lead.md there before a Codex lead" >&2; exit 1; }
  declare -gA OC_HOME=()
  for c in $cands; do
    h=$(codex-usage home "$c" 2>/dev/null) && [ -d "$h" ] && [ ! -L "$h" ] || { echo "refused: codex-usage has no home for $c" >&2; exit 1; }
    OC_HOME[$c]=$h
  done
  OC_NOTE=0; [ -z "$sb" ] || [ "$OC_PM" != auto ] || OC_NOTE=1
}
# shellcheck disable=SC2034 # leads.sh's: a session id is a thread's UUID, never a flag
OC_UUID='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
oc_rows() { # the Codex snapshot's rows, each with its roster key beside the label it is keyed by, as .started names the key
  local ro; ro=$(roster_rows codex 2>/dev/null) || ro=
  codex-usage --json --cached 2>/dev/null | jq -c --arg ro "$ro" '($ro | split("\n") | map(select(. != "") | split(" ") | {(.[1]): .[0]})
    | add // {}) as $k | map(objects | . + {key: ($k[.account] // .account)})' 2>/dev/null
}
# oc_held: "<account key> <lead key>" per Codex account whose last run by a lead of any program stopped at a usage limit
# whose reset is unknown or ahead: past its included quota an account answers on credits. Fails when the logs cannot be read.
oc_held() {
  local f out logs=()
  # every harness's logs: a key a Codex run left at a limit may have run Claude since
  for f in "$CAP"/*/leads/*.log; do [ -f "$f" ] && logs+=("$f"); done
  [ ${#logs[@]} -gt 0 ] || return 0
  out=$(python3 -I "$SCRIPTS/orchy/limit.py" --codex-rows <(oc_rows) --held "${logs[@]}") || return 1
  awk -v now="$(date +%s)" '$2 == "-" || $2 + 0 > now + 0 {print $1, $3}' <<<"$out"
}
# oc_admit: under the spawn lock, the candidates a lead's limit does not hold and a reading taken now still admits
oc_admit() {
  local held c ks ok='' why=''
  held=$(oc_held) || { echo "refused: cannot read the Codex leads' usage limits" >&2; exit 1; }
  # shellcheck disable=SC2034 # leads.sh's, read by lead_counts after this
  v=$(acct_view codex) || exit 1
  for c in $cands; do ks=$(awk -v c="$c" '$1 == c {print $2}' <<<"$held" | sort -u | paste -sd' ' -)
    if [ -n "$ks" ]; then why+="; a lead's usage limit holds $c ($ks): its reset is unknown or ahead, so codex-usage refresh, then retry"
    elif jq -e --arg c "$c" --arg w "$weight" --argjson f "$force" 'any(.accounts[]; .key == $c and (.verdict == "heavy"
      or (.verdict == "light" and ($w == "light" or ($f == 1 and .floor)))))' <<<"$v" >/dev/null; then ok+=" $c"
    else why+="; a reading taken since refuses $c"; fi; done
  cands=${ok# }; [ -n "$cands" ] || { echo "refused: ${why#; }" >&2; exit 1; }
}
oc_recent() { # a Codex lead of any program is alive, or was launched in the last day
  local f pid st t hn
  for f in "$CAP"/*/leads/*.started; do [ -f "$f" ] || continue; read -r pid st _ t _ _ _ _ hn _ < "$f"; [ "$hn" = codex ] || continue
    alive "$pid" "$st" && return 0
    t=$(date -ud "$t" +%s 2>/dev/null) && [ $(( $(date +%s) - t )) -lt 86400 ] && return 0; done; return 1
}
oc_path() { # PATH's absolute entries outside the checkout, the worktrees, the capacity root and the home, compared
  # physically: a relative or planted entry would choose the codex the lead runs
  local e r x out='' ps rs=()
  for r in "$ROOT" "$WT_ROOT" "$CAP" "$H"; do rs+=("$(realpath -m "$r")"); done
  IFS=: read -ra ps <<<"$PATH"
  for e in "${ps[@]}"; do case $e in /*) ;; *) continue;; esac
    x=$(realpath -m "$e")/; for r in "${rs[@]}"; do case $x in "$r"/*) continue 2;; esac; done
    out=${out:+$out:}$e; done
  printf '%s' "$out"
}
# oc_spawn: inside the lock, after the pick ($a). The lead's environment is an allowlist: no Claude session identity,
# messaging socket or token, no SSH agent, and not ORCHY_ASKS_DIR. $! is the lead's pid when this returns.
# oc_prompt: inside the lock, past every refusal and before the log's invocation line, renamed in whole: a refused launch
# never touches a live lead's stdin, and a failed one leaves the log as it was. The roster homes link the owner's
# AGENTS.md, so the lead reads it: the memo line comes first, as in every consult.
oc_prompt() {
  local t; OC_PROMPT="$H/leads/$k.codex.md"
  t=$(mktemp "$H/leads/.$k.codex.md.XXXXXX") && { echo "$CONSULT_MEMO" && echo && { [ "$OC_NOTE" = 0 ] || { echo "$CONSULT_CODEX_NOTE" && echo; }; } \
    && cat "$H/briefs/_codex.md" && echo && cat "$p"; } > "$t" && mv -f "$t" "$OC_PROMPT" || { rm -f "${t:-}"; echo "orchy: cannot write $OC_PROMPT" >&2; exit 1; }
}
oc_spawn() {
  local x f; local -a env=("HOME=$HOME" "PATH=$PATH") common argv
  for x in USER LOGNAME SHELL TERM LANG TMPDIR CLAUDE_ACCOUNTS_ROOT CODEX_ACCOUNTS_ROOT; do [ -z "${!x:-}" ] || env+=("$x=${!x}"); done
  env+=("ORCHY_CAPACITY_ROOT=$CAP" "ORCHY_HOME=$H" "ORCHY_REPO=$REPO" "ORCHY_ROOT=$ROOT" "CODEX_HOME=${OC_HOME[$a]}" "ORCHY_LEAD=$k")
  common=(--json --ignore-user-config --ignore-rules)
  for f in "${CONSULT_CODEX_OFF[@]}"; do common+=(--disable "$f"); done
  common+=(--skip-git-repo-check -m "$OC_MODEL" -c "model_reasoning_effort=$OC_EFFORT" -c project_doc_max_bytes=131072)
  # A resume keeps the thread's cwd but not its sandbox: the permission flags and every root go again, before resume.
  if [ "$cmd" = resume ]; then argv=("$OC_CODEX" exec "${OC_PERM[@]}" "${dirs[@]}" resume "$sid" "${common[@]}" -)
  else argv=("$OC_CODEX" exec "${common[@]}" -C "$d" "${OC_PERM[@]}" "${dirs[@]}" -); fi
  ( cd "$d" && exec 9>&- env -i "${env[@]}" setsid nohup "${argv[@]}" < "$OC_PROMPT" >> "$L" 2>> "$H/leads/$k.err" ) &
}
# inbox <key>: the lead's unread `say` notes as ORCHY-STEER: paragraphs, through the hook's reader and cursor, so status's
# undelivered counts stay true. The nearest harness above the caller must be that key's own lead, or the native codex
# its npm launcher started where node cannot exec in place: a sibling's lead, a session the lead runs below it (a
# reviewer, a writer) and anyone outside a lead are refused.
orchy_inbox() {
  local k=${1:-} pid='' st='' hn='' ok=0
  name_ok "$k" || { echo "usage: inbox <key>" >&2; exit 1; }
  [ -f "$H/leads/$k.started" ] && read -r pid st _ _ _ _ _ _ hn _ < "$H/leads/$k.started"
  oc_lib director.sh || exit 1
  if [ "$hn" = codex ] && [[ $pid =~ ^[0-9]+$ ]] && [ "$(pid_start "$pid")" = "$st" ] && director_find; then
    if [ "$DIRECTOR_PID" = "$pid" ] && [ "$DIRECTOR_START" = "$st" ]; then ok=1
    elif [ "$DIRECTOR_KIND" = codex ] && director_stat "$DIRECTOR_PID" && [ "$DS_PPID" = "$pid" ] \
      && [[ $(ps -o comm= -p "$pid" 2>/dev/null) =~ ^(node|bun)$ ]]; then ok=1; fi
  fi
  [ $ok = 1 ] || { echo "refused: inbox $k runs only under $k's own live lead" >&2; exit 1; }
  [ ! -f "$H/inbox/$k.jsonl" ] || bash "$SCRIPTS/inbox-hook.sh" --plain "$H/inbox/$k.jsonl"
}
