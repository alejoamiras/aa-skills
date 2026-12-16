# shellcheck shell=bash disable=SC2016  # jq programs are single-quoted on purpose: their $vars are jq's
# Lanes and their leads: worktrees, launch and resume under the account policy, steering, stop and teardown.
WT_ROOT="$ROOT/$(cfg '.worktrees.root // ".claude/worktrees"')"
orchy_wt_new() {
  hold_guard; need agent-worktree; install=$(cfg '.install // empty'); rc=0; base=$TRUNK; ss=()
  while [ $# -gt 0 ]; do case "$1" in --base) [ $# -ge 2 ] || { echo "usage: wt-new <slug>... [--base <branch>]" >&2; exit 1; }; base=$2; shift 2;; *) ss+=("$1"); shift;; esac; done
  # a hotfix starts from the release branch; any other base would be proved at teardown against a branch nothing merges into
  { [ "$base" = "$TRUNK" ] || jq -e --arg b "$base" '(.merge.branches // {}) | has($b)' "$CFG" >/dev/null; } && ref_ok "$base" \
    || { echo "refused: --base $base is neither the trunk nor a merge.branches base" >&2; exit 1; }
  git -C "$ROOT" fetch -q origin "$base" || { echo "fetch failed"; exit 1; }
  for s in "${ss[@]}"; do
    out="$H/wt/$s.out"; w="$WT_ROOT/$s"
    [ -d "$w" ] && { echo "$s: worktree exists at $w; refusing"; rc=1; continue; }
    lane_reported "$s" && { echo "$s: lane $s has reports from an earlier run; a closed lane's slug is never reused"; rc=1; continue; }
    bf="$H/wt/$s.base"   # replaced by rename below, never written through a planted link
    if [ -L "$bf" ] || { [ -e "$bf" ] && [ ! -f "$bf" ]; }; then echo "$s: $bf must be a regular file, not a link; refusing"; rc=1; continue; fi
    { echo "== $(utc_now) new $s"; } >> "$out"
    # never pipe `agent-worktree new` into head: SIGPIPE kills it after the branch exists and before the directory does
    if ! (cd "$ROOT" && agent-worktree new "$s" --no-start) >> "$out" 2>&1; then echo "$s: agent-worktree new failed (see $out)"; rc=1; continue; fi
    [ -d "$w" ] || { echo "$s: no directory at $w (see $out)"; rc=1; continue; }
    { bt=$(mktemp "$H/wt/.$s.base.XXXXXX") && printf '%s\n' "$base" > "$bt" && mv -f "$bt" "$bf"; } \
      || { rm -f "${bt:-}"; echo "$s: cannot record its base in $bf; refusing"; rc=1; continue; }
    if (cd "$w" && git fetch -q origin "$base" && git reset -q --hard "origin/$base" && { [ -z "$install" ] || eval "$install"; }) >> "$out" 2>&1; then
      echo "install exit 0 $(git -C "$w" rev-parse --short HEAD) $(git -C "$w" rev-parse --abbrev-ref HEAD)" >> "$out"
    else echo "install exit 1" >> "$out"; rc=1; fi
    echo "$s: $(tail -n 1 "$out")"
  done; exit $rc
}
orchy_launch() { # orchy_launch launch|resume <arg>...
  local cmd=$1; shift
  need flock; weight=heavy; force=0; harness=
  while :; do case "${1:-}" in --light) weight=light; shift;; --force-cap) force=1; shift;;
    --harness) case ${2:-} in claude|codex) ;; *) echo "usage: $cmd --harness claude|codex ..." >&2; exit 1;; esac; harness=$2; shift 2;; *) break;; esac; done
  k=${1:-}; w=${2:-}; a=${3:-}; sid=; [ "$cmd" != resume ] || sid=${4:-}   # a launch has no session to keep
  # a dot-led key's .started file would be invisible to every *.started glob, so to the cap and to liveness
  [[ "$k" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ && "$w" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || { echo "refused: key and slug are [A-Za-z0-9._-], not starting with a dot or a dash" >&2; exit 1; }
  [ -n "$a" ] || { echo "usage: $cmd [--light] [--harness claude|codex] <key> <slug> <account|auto> ..." >&2; exit 1; }
  # a resume keeps the harness that made its session (a record without one is Claude's), read before either's tools
  [ "$cmd" = resume ] && [ -z "$sid" ] && { echo "usage: resume <key> <slug> <account> <session-id>" >&2; exit 1; }
  # the session's record is the lead whose session it is (an arc resumes its planner's under a key of its own); else the
  # logs say which harness printed it; only a session no run here printed follows the key's own last run
  if [ "$cmd" = resume ]; then rh=; ra=; rw=; src=$(session_key "$sid")
    if [ -n "$src" ]; then read -r _ _ ra _ _ _ _ rw rh _ < "$H/leads/$src.started"; rh=${rh:-claude}
    elif codex_known "$sid"; then rh=codex; elif claude_known "$sid"; then rh=claude
    else rh=$(run_harness "$k"); rh=${rh:-${harness:-claude}}; fi
    [ -z "$harness" ] || [ "$harness" = "$rh" ] || { echo "refused: $k's session is $rh's; a resume never changes harness" >&2; exit 1; }; harness=$rh
    if [ "$harness" = codex ]; then [[ $sid =~ $OC_UUID ]] || { echo "refused: a Codex session id is a thread's UUID (session-id $k)" >&2; exit 1; }
      [ -n "$src" ] && [ "$(session_of "$src" "$ra" "$rw" "$rh")" = "$sid" ] || { echo "refused: no Codex lead of this home has session $sid; launch a fresh lead" >&2; exit 1; }
      # the thread keeps the cwd it was made in: the lane's worktree
      [ "$rw" = "$w" ] || { echo "refused: session $sid is lane ${rw:-?}'s; resume it there" >&2; exit 1; }; fi; fi
  harness=${harness:-claude}
  case $harness in claude) need claude-usage;; codex) PATH=$(oc_path); export PATH; oc_need || exit 1;; *) echo "refused: --harness is claude or codex" >&2; exit 1;; esac
  cap_root_ok || exit 1; hold_guard; seat_held || exit 1
  [ "$cmd" = resume ] && [ "$a" = auto ] && { echo "refused: a resume runs on its session's own account; name it" >&2; exit 1; }
  v=$(acct_view "$harness") || exit 1
  [ "$harness" = codex ] || jq -e .known <<<"$v" >/dev/null || { echo "refused: this session runs on $(jq -r .orchestrator <<<"$v"), which is not on the claude-usage roster, so no lead can be kept off it" >&2; exit 1; }
  if [ "$a" = auto ]; then
    cands=$(jq -r --arg w "$weight" --argjson f "$force" '.accounts[] | select(.verdict == "heavy" or (.verdict == "light" and ($w == "light" or ($f == 1 and .floor)))) | .key' <<<"$v")
    [ -n "$cands" ] || { echo "refused: no account may take a $weight lead now: $(jq -r '[.accounts[] | "\(.label) \(.verdict) (\(.why))"] | join("; ")' <<<"$v")" >&2; exit 1; }
  else
    acc=$(jq -c --arg a "$a" 'first(.accounts[] | select(.key == $a or .label == $a)) // empty' <<<"$v")
    [ -n "$acc" ] || { echo "refused: $a is not on the $harness-usage roster" >&2; exit 1; }
    case "$(jq -r .verdict <<<"$acc")" in
      no) echo "refused: $a: $(jq -r .why <<<"$acc")" >&2; exit 1;;
      light) fl=$(jq -r .floor <<<"$acc"); [ "$weight" = light ] || { [ "$force" = 1 ] && [ "$fl" = true ]; } || {
        echo "refused: $a takes light leads only: $(jq -r .why <<<"$acc"); --light$([ "$fl" = true ] && echo ", or --force-cap on the owner's word")" >&2; exit 1; };;
    esac
    cands=$(jq -r .key <<<"$acc")
    # a Codex session lives under the CODEX_HOME that made it
    [ "$harness" = codex ] && [ "$cmd" = resume ] && [ -n "$ra" ] && [ "$cands" != "$ra" ] && { echo "refused: $k's Codex session lives under $ra's home; resume it there" >&2; exit 1; }
  fi
  capn=$(jq -r ".policy.${weight}_per_account" <<<"$v")
  # Close-outs run one at a time: each merges the trunk's plan index and lessons, and two in flight would each miss the other's.
  if [[ "$k" == *-closeout ]]; then
    open=$(gh pr list --repo "$REPO" --state open --limit 1000 --json headRefName --jq '.[].headRefName' 2>/dev/null) || { echo "refused: cannot list open PRs to serialize close-outs" >&2; exit 1; }
    other=$(grep -E -- '-closeout$' <<<"$open" | grep -vxF -- "$w-closeout" | head -1)
    [ -z "$other" ] || { echo "refused: close-out PR $other is still open; close-outs run one at a time" >&2; exit 1; }
  fi
  p="$H/prompts/$k.md"; [ -f "$p" ] || { echo "orchy: no prompt $p" >&2; exit 1; }
  # What the earlier run left, read before this one can rewrite it: a retry's event keeps a first failure countable.
  rp="$H/reports/$k.md"; prior=null; pfl=null; pfs=null
  if [ -f "$rp" ]; then
    m=$(grep -xE "$(marker_rx "$k.md" 'LEAD_DONE|LEAD_BLOCKED:.*|ARC_FAILED:.*|SHOTS_READY.*|SHOTS_BLOCKED:.*')" "$rp" | tail -1 | grep -oE '^(LEAD_DONE|LEAD_BLOCKED|ARC_FAILED|SHOTS_READY|SHOTS_BLOCKED)')
    [ -n "$m" ] && prior="\"$m\""
    pfl=$(grep -c '^ARC_FAILED:' "$rp"); [[ "$pfl" =~ ^[0-9]+$ ]] || pfl=null
    [ "$pfl" != null ] && [ "$pfl" -gt 0 ] && pfs="\"$(grep '^ARC_FAILED:' "$rp" | tail -1 | tr -d '\n' | sha256sum | cut -d' ' -f1)\""
  fi
  # Everything the lead reads passes the ban and the copy check; the owner's words reach it only as stored askN lines.
  bs=(_common _planner _implementer "$w"); [ "$harness" = codex ] && bs+=(_codex)
  reads=("$p"); for b in "${bs[@]}"; do [ -f "$H/briefs/$b.md" ] && reads+=("$H/briefs/$b.md"); done
  "$0" check-text "${reads[@]}" || exit 1
  "$0" check-private "${reads[@]}" || exit 1
  lb=(); [ -f "$H/briefs/$w.md" ] && lb=("$H/briefs/$w.md")
  ask_lines "$w" "$p" "${lb[@]}" || exit 1
  launch_spawn
}
launch_spawn() {
  d="$WT_ROOT/$w"; [ -d "$d" ] || { echo "orchy: no worktree $d" >&2; exit 3; }
  l1=$(cut -d' ' -f1 /proc/loadavg 2>/dev/null || echo "?")
  mkdir -p "$H/scratch/$w"; L="$H/leads/$k.log"
  dirs=(--add-dir "$H/reports" --add-dir "$H/scratch/$w")
  [ -f "$H/page/shots-plan/$k.json" ] && { mkdir -p "$H/page/shots"; dirs+=(--add-dir "$H/page/shots"); }
  if [ "$harness" = codex ]; then oc_prepare; pm=$OC_PM; else
    model=$(cfg_or leads.model orchy.lead.model) || exit 1; pm=$(cfg '.leads.permission_mode // "auto"')
    case "$pm" in
      auto) perm=(--permission-mode auto --permission-prompts none);;
      bypass) perm=(--dangerously-skip-permissions);;
      *) echo "orchy: leads.permission_mode must be auto or bypass" >&2; exit 1;;
    esac
    extra=(); [ "$cmd" = resume ] && extra=(--resume "$sid")
    S="$H/leads/$k.settings.json"
    hook=$(printf '%q ' bash "$(realpath "$(dirname "$0")")/inbox-hook.sh" "$H/inbox/$k.jsonl"); hook=${hook% }
    jq -n --arg c "$hook" '{hooks: {PostToolUse: [{matcher: "*", hooks: [{type: "command", command: $c}]}]}}' > "$S"
  fi
  # Seat and key checks, count, spawn and the .started write are one step: two programs cannot both take an account's last slot,
  # and a session that lost the seat while this launch waited spawns nothing.
  # Nothing in here touches the network; the lead starts with fd 9 closed, so no descendant ever holds the lock.
  exec 9>"$CAP/.spawn.lock"; flock -w 30 9 || { echo "refused: spawn lock busy for 30 s" >&2; exit 1; }
  seat_held || exit 1
  la=; if [ -f "$H/leads/$k.started" ]; then read -r pid st la _ < "$H/leads/$k.started"; alive "$pid" "$st" && { echo "refused: lead $k is alive (pid $pid)" >&2; exit 1; }; fi
  # an arc waits for its lane's planner: any -plan key run in this slug, or named for the slug or the key's own lane, in any case
  if [[ "${k,,}" =~ -(a|arc)[0-9]+$ ]]; then kl=${k,,}; kl=${kl%-*}; for f in "$H"/leads/*.started; do pl=${f##*/}; pl=${pl%.started}; [[ "${pl,,}" == *-plan ]] || continue
    read -r pid st _ _ _ _ _ pw _ < "$f"; [[ "${pw:-}" == "$w" || "${pl,,}" == "${w,,}-plan" || "${pl,,}" == "$kl-plan" ]] || continue
    alive "$pid" "$st" && { echo "refused: planner $pl is alive (pid $pid); the lane's arcs start after it ends" >&2; exit 1; }; done; fi
  # a usage limit binds the account it hit; on another one the session resumes at once, since claude-usage run carries it over
  if [ "$harness" = claude ] && [ "$cmd" = resume ] && [ -n "$la" ] && jq -e --arg x "$la" '.key == $x or .label == $x' <<<"$acc" >/dev/null; then
    lim=$(python3 -I "$SCRIPTS/orchy/limit.py" "$L"); read -r _ rs rt <<<"$lim"; [[ "${rs:-}" =~ ^[0-9]+$ ]] && [ "$rs" -gt "$(date +%s)" ] \
      && { echo "refused: $k stopped at $a's usage limit, which resets $rt; resume it then, or now on another allowed account" >&2; exit 1; }
  fi
  # one session, one live lead: a resume under another key would run the same thread twice
  # (a resume not yet past its thread.started is known by the session its invocation line asked for)
  if [ "$cmd" = resume ]; then for f in "$H"/leads/*.started; do [ -f "$f" ] || continue; x=${f##*/}; x=${x%.started}; pid=; st=; read -r pid st _ < "$f" 2>/dev/null
    alive "$pid" "$st" && { [ "$(orchy_session_id "$x")" = "$sid" ] || [ "$(last_asked "$x")" = "$sid" ]; } \
      && { echo "refused: lead $x is alive on session $sid" >&2; exit 1; }; done; fi
  # a Codex account a lead left at its limit takes no lead until a reading taken since shows the reset passed or headroom
  [ "$harness" = codex ] && oc_admit
  if [[ "$k" == *-closeout ]]; then other=$(lead_rows | awk -v k="$k" '$1 ~ /-closeout$/ && $1 != k {print $1; exit}')
    [ -z "$other" ] || { echo "refused: close-out lead $other is alive; close-outs run one at a time" >&2; exit 1; }; fi
  cnt=$(lead_counts "$v" "$harness"); pick=
  for c in $cands; do n=$(jq -r --arg c "$c" --arg w "$weight" '.[$c][$w] // 0' <<<"$cnt")
    if [ "$force" = 1 ] || [ "$n" -lt "$capn" ]; then pick=$c; break; fi; done
  if [ -z "$pick" ]; then
    if [ "$a" = auto ]; then echo "refused: every account that may take a $weight lead already runs $capn (the cap); --force-cap only on the owner's word" >&2
    else echo "refused: $a already runs $n $weight lead(s) across programs (cap $capn); --force-cap only on the owner's word" >&2; fi; exit 1
  fi
  a=$pick
  # a killed run may end mid-line: the newline keeps the marker a line of its own. report_bytes, the report's size as
  # this run starts, tells what it appends from what an earlier run left; read from metadata, as opening a planted FIFO
  # would hold the spawn lock
  rsz=0; if [ -f "$rp" ] && [ ! -L "$rp" ]; then rsz=$(stat -c %s -- "$rp") || exit 1
  elif [ -e "$rp" ] || [ -L "$rp" ]; then echo "refused: reports/$k.md is not a regular file" >&2; exit 1; fi
  [ "$harness" = codex ] && oc_prompt
  # no spawn without its line: the record, written after the spawn, is then never newer than the log's last invocation
  il=$(jq -nc --arg k "$k" --arg l "$w" --arg c "$cmd" --arg t "$(utc_now)" --argjson b "$rsz" --arg ac "$a" --arg hn "$harness" --arg s "$sid" \
    '{type: "orchy_invocation", key: $k, lane: $l, cmd: $c, at: $t, report_bytes: $b, account: $ac, harness: $hn} + (if $s == "" then {} else {session: $s} end)') \
    && printf '\n%s\n' "$il" >> "$L" || { echo "refused: cannot append to leads/$k.log; nothing started" >&2; exit 1; }
  # PRINT_BG_WAIT_CEILING=0: a headless turn that yields to a background task ends the session; the brief tells leads to poll inside one tool call instead.
  # ORCHY_LEAD: crew.sh spawn refuses under it, wherever it sits among a command's ancestors: a lead's messaging socket is its orchestrator's.
  # setsid: the lead leads its own process group (a background subshell is not a group leader, so setsid does not fork and $! stays the lead).
  if [ "$harness" = codex ]; then oc_spawn
  # the prompt on stdin, as argv is world-readable; the orchestrator's session identity and messaging channel are not the lead's
  else ( cd "$d" && unset CLAUDE_PID "${!CLAUDE_CODE_MESSAGING_@}" && exec 9>&- env CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0 ORCHY_LEAD="$k" setsid nohup \
      claude-usage run "=$a" "${extra[@]}" -p --model "$model" "${perm[@]}" --settings "$S" "${dirs[@]}" --verbose --output-format stream-json < "$p" >> "$L" 2>> "$H/leads/$k.err" ) & fi
  pid=$!
  # a lead already gone has no start time: "-" keeps every later field in place for the whitespace-split readers
  record() { local s; s=$(pid_start "$pid"); printf '%s %s %s %s %s %s %s %s %s\n' "$pid" "${s:--}" "$a" "$(utc_now)" "$weight" "prompts/$k.md" "$1" "$w" "$harness" > "$H/leads/$k.started.tmp" && mv "$H/leads/$k.started.tmp" "$H/leads/$k.started"; }
  # recorded at once (exec keeps the pid and its start time), so a launcher killed during the wait still leaves the lead counted and stoppable
  record "?"
  # until setsid has run: before it, an argument of env's can match alive()'s pattern while the group is still ours
  for _ in 1 2 3 4 5 6 7 8 9 10; do alive "$pid" && [ "$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ')" = "$pid" ] && break; sleep 0.2; done
  pg=$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' '); record "${pg:-?}"
  exec 9>&-
  echo "$k ${cmd%e}ed on $a pid $pid pgid ${pg:-?} ($weight, $([ "$harness" = codex ] && echo "codex ")$pm, load1 $l1)"
  ev "lead.$cmd" key="$k" lane="$w" weight="$weight" prior:="$prior" prior_failed_lines:="$pfl" prior_failed_sha:="$pfs"
}
orchy_stop() {
  k=$1; f="$H/leads/$k.started"; [ -f "$f" ] || { echo "$k: no lead record"; exit 1; }
  read -r pid st _ _ _ _ pg _ < "$f"; alive "$pid" "$st" || { echo "$k: not alive"; exit 0; }
  # Claude Code starts each Bash-tool shell as its own session leader, so a group kill alone misses a hung tool process:
  # collect the whole tree first, while every child still points at its parent.
  mapfile -t tree < <(ps -eo pid=,ppid= | awk -v r="$pid" '{p[$1]=$2} END {s[r]=1; c=1; while (c) {c=0; for (x in p) if (!(x in s) && (p[x] in s)) {s[x]=1; c=1}}; for (x in s) print x}')
  ids=(); for q in "${tree[@]}"; do if [ "$q" = "$pid" ]; then ids+=("$q:$st"); else ids+=("$q:$(pid_start "$q")"); fi; done
  # A lead that exited before the walk may have handed its pid, group id and so the walked tree to a stranger: then signal
  # nothing. A lead that is simply gone leaves its orphans in the tree, and those are still ended.
  cur=$(pid_start "$pid"); [ -n "$cur" ] && [ "$cur" != "$st" ] && { echo "$k: pid $pid now belongs to another process; nothing signalled"; exit 0; }
  [ "${pg:-?}" = "$pid" ] && [ "$cur" = "$st" ] && kill -TERM -- "-$pg" 2>/dev/null
  for e in "${ids[@]}"; do [ -n "${e#*:}" ] && [ "$(pid_start "${e%%:*}")" = "${e#*:}" ] && kill -TERM "${e%%:*}" 2>/dev/null; done
  for _ in 1 2 3 4 5 6 7 8 9 10; do left=0; for e in "${ids[@]}"; do [ -n "${e#*:}" ] && [ "$(pid_start "${e%%:*}")" = "${e#*:}" ] && left=1; done; [ "$left" = 0 ] && break; sleep 0.5; done
  for e in "${ids[@]}"; do [ -n "${e#*:}" ] && [ "$(pid_start "${e%%:*}")" = "${e#*:}" ] && kill -KILL "${e%%:*}" 2>/dev/null; done
  echo "$k: stopped pid $pid and ${#ids[@]} process(es) in its tree"; ev lead.stop key="$k"
}
orchy_say() {
  need flock; k=$1; shift; t="$*"
  [[ "$k" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] && [ -n "$t" ] || { echo "usage: say <key> <text>" >&2; exit 1; }
  [ -f "$H/leads/$k.started" ] && read -r pid st _ _ _ _ _ lane _ < "$H/leads/$k.started" && alive "$pid" "$st" || { echo "refused: no live lead $k; fold the note into its next prompt" >&2; exit 1; }
  # leads quote their instructions into committed plans, so a note passes the same ban as a prompt
  # the sensitive pattern stays off: notes routinely name review findings
  tf="$H/scratch/say.$$"; printf '%s\n' "$t" > "$tf"
  { "$0" check-text "$tf" && "$0" check-public --no-sensitive "$tf" && ask_lines "${lane:-?}" --no-sensitive "$tf"; }; rc=$?; rm -f "$tf"; [ "$rc" = 0 ] || exit 1
  line=$(jq -nc --arg t "$(utc_now)" --arg x "$t" '{at: $t, text: $x}')
  [ "$(printf '%s' "$line" | wc -c)" -le 3072 ] || { echo "refused: a note is at most 3 KiB once serialized; put the detail in a file under the lane's scratch dir and name it" >&2; exit 1; }
  ( flock -w 5 8 || exit 1; printf '%s\n' "$line" >&8 ) 8>>"$H/inbox/$k.jsonl" || { echo "refused: inbox lock busy" >&2; exit 1; }
  echo "queued for $k"
}
session_key() { # the key of this home's lead whose session is $1, or nothing
  local f x; [ -n "$1" ] || return 0
  for f in "$H"/leads/*.started; do [ -f "$f" ] || continue; x=${f##*/}; x=${x%.started}
    [ "$(session_of "$x")" = "$1" ] && { echo "$x"; return 0; }; done; return 0
}
codex_known() { # a Codex run of this home printed thread $1, or a Codex resume asked for it: from the logs, whatever the records say
  [ -n "$1" ] || return 1
  grep -hF -- "$1" "$H"/leads/*.log 2>/dev/null | jq -enR --arg s "$1" 'any(inputs | fromjson? // empty | objects;
    (.type == "thread.started" and .thread_id == $s) or (.type == "orchy_invocation" and .harness == "codex" and .cmd == "resume" and .session == $s))' >/dev/null 2>&1
}
claude_known() { # a Claude run of this home printed session $1: a top-level field of its own event, never one nested in another's
  [ -n "$1" ] || return 1
  grep -hF -- "$1" "$H"/leads/*.log 2>/dev/null | jq -enR --arg s "$1" 'any(inputs | fromjson? // empty | objects; .session_id == $s)' >/dev/null 2>&1
}
last_inv() { # key $1's last whole invocation line: a write cut short (a full disk) leaves one that parses as nothing
  grep '^{"type":"orchy_invocation"' "$H/leads/$1.log" 2>/dev/null | jq -cR 'fromjson? // empty | objects | select(.type == "orchy_invocation")' 2>/dev/null | tail -n 1
}
run_harness() { # the harness of key $1's last run: its log's last invocation, else its record; nothing for a key never run
  local h=; h=$(last_inv "$1" | jq -r '.harness // "claude"' 2>/dev/null)
  [ -n "$h" ] || [ ! -f "$H/leads/$1.started" ] || { read -r _ _ _ _ _ _ _ _ h _ < "$H/leads/$1.started" || :; h=${h:-claude}; }
  printf '%s\n' "$h"
}
# A Codex key's session (its printed thread, or the one its last resume asked for) counts only when its last invocation
# matches its record; the fields, when given, are the caller's one read of that record.
session_of() {
  local s inv ra='' rw='' rh=''
  if [ $# -ge 4 ]; then ra=$2 rw=$3 rh=$4; elif [ -f "$H/leads/$1.started" ]; then read -r _ _ ra _ _ _ _ rw rh _ < "$H/leads/$1.started" || :; fi
  [ "$rh" = codex ] || { session_in "$1" "$rh"; return 0; }
  inv=$(last_inv "$1" | jq -c --arg a "$ra" --arg l "$rw" 'select(.harness == "codex" and .account == $a and .lane == $l)' 2>/dev/null)
  [ -n "$inv" ] || return 0
  s=$(session_in "$1" codex); [ -n "$s" ] && { printf '%s\n' "$s"; return 0; }
  jq -r 'select(.cmd == "resume") | .session // empty' <<<"$inv"
}
last_asked() { last_inv "$1" | jq -r 'select(.cmd == "resume") | .session // empty' 2>/dev/null; }
orchy_session_id() { session_in "$1" "$(run_harness "$1")"; }
session_in() { # session_in <key> <harness>: what the run after the log's last whole invocation printed (a Codex lead's
  # first thread.started), so a run that died before its own prints nothing rather than the previous run's; a log
  # written before invocation lines is one run
  [ "$2" = codex ] || { grep -oE '^\{"type":"orchy_invocation".*\}$|"session_id":"[0-9a-f-]{36}"' "$H/leads/$1.log" 2>/dev/null |
    awk '/^\{/ {s = ""; next} {s = $0} END {if (s != "") print s}' | cut -d'"' -f4; return; }
  local t; t=$(jq -rR --arg u "$OC_UUID" 'fromjson? // empty | objects | ((.thread_id | strings) // "") as $t
    | select(.type == "orchy_invocation" or (.type == "thread.started" and ($t | test($u)))) | .type + " " + $t' "$H/leads/$1.log" 2>/dev/null |
    awk '$1 == "orchy_invocation" {t = ""; n = 1} $1 == "thread.started" && n && t == "" {t = $2} END {if (t != "") print t}')
  [[ $t =~ $OC_UUID ]] && echo "$t"; return 0
}
orchy_teardown() {
  need gh; need agent-worktree; s=$1; W="$WT_ROOT/$s"; q="$(basename "$ROOT")/$s"
  end_hold() { # a release freeze is the lane's own hold: it ends with the lane, and a teardown that cannot end it fails
    local h; h=$(holds_read) || { echo "$s: torn down, but holds.json is unreadable, so lane:$s may still hold"; exit 1; }
    jq -e --arg r "lane:$s" 'any(.holds[]; .ref == $r)' <<<"$h" >/dev/null || return 0
    "$0" hold "done" "lane:$s" || { echo "$s: torn down, but its hold remains (ORCHY hold done lane:$s)"; exit 1; }; }
  [ -d "$W" ] || { echo "$s: no worktree dir"; (cd "$ROOT" && agent-worktree "done" "$q" --forget 2>&1 | tail -1); end_hold; exit 0; }
  # a lead belongs to the lane whose worktree it runs in (launch starts it there), whatever its key
  wr=$(realpath -m "$W")
  lead_rows | while read -r k _ _ p; do c=$(readlink "/proc/$p/cwd" 2>/dev/null) || continue; { [ "$c" = "$wr" ] || [ "${c#"$wr"/}" != "$c" ]; } && echo "$k"; done | grep -q . && { echo "$s: a lead of this lane is alive; refusing"; exit 4; }
  b=$(git -C "$W" rev-parse --abbrev-ref HEAD); head=$(git -C "$W" rev-parse HEAD); dirty=$(git -C "$W" status --short | wc -l)
  [ "$dirty" = "0" ] || { echo "$s: $dirty uncommitted files; refusing"; exit 3; }
  base=$TRUNK; bf="$H/wt/$s.base"   # absent for a lane made before bases: the trunk
  if [ -e "$bf" ] || [ -L "$bf" ]; then base=$( [ -f "$bf" ] && [ ! -L "$bf" ] && head -n 1 "$bf")
    { [ "$base" = "$TRUNK" ] || jq -e --arg b "$base" '(.merge.branches // {}) | has($b)' "$CFG" >/dev/null; } && ref_ok "$base" \
      || { echo "$s: wt/$s.base names neither the trunk nor a merge.branches base; refusing"; exit 2; }; fi
  if out=$(cd "$ROOT" && agent-worktree "done" "$q" --merged --trunk "$base" 2>&1); then echo "$out" | tail -2; end_hold; exit 0; fi
  echo "$out" | grep -qi 'refus' || { echo "$s: agent-worktree failed: $(echo "$out" | tail -1)"; exit 5; }
  # the squash proof can fail after a later PR rewrote a file the squash carried; a HEAD that IS a merged PR's head is proof enough, when the config allows a hand removal
  [ "$(cfg '.teardown.hand_remove // false')" = true ] || { echo "$out" | tail -2; echo "$s: hand removal is off (teardown.hand_remove); relay the refusal"; exit 2; }
  pr=$(gh pr list --repo "$REPO" --head "$b" --state merged --json number,headRefOid,baseRefName --jq ".[] | select(.headRefOid==\"$head\" and .baseRefName==\"$base\") | .number" | head -1)
  [ -n "$pr" ] || { echo "$s: HEAD $head is not the head of a PR merged into $base from $b; refusing"; exit 2; }
  (cd "$ROOT" && git worktree remove --force "$W" && git branch -D "$b" >/dev/null) || { echo "$s: hand removal failed; the lane's hold stays"; exit 5; }
  (cd "$ROOT" && agent-worktree "done" "$q" --forget >/dev/null 2>&1; git worktree prune); echo "$s: hand-removed (branch $b at $head = merged PR #$pr)"; end_hold
}
