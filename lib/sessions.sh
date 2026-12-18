# shellcheck shell=bash
# `last` and `resume-last`: a folder's newest agent session per account, found in the files each CLI
# already writes, and reopened on the account that ran it. Sourced by claude-usage or codex-usage inside
# its dispatch arm, so it runs in that tool's shell and calls its helpers. Must run on bash 3.2.

SES_ID_RE='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
SES_TAIL=262144
# safe: a recorded string with a control character can never be <dir>, and would break line framing.
# epoch: both CLIs write UTC ISO-8601 with a fractional part, which fromdateiso8601 refuses.
SES_JQ_DEF='def safe: if type == "string" and (explode | all(. >= 32 and . != 127)) then . else "-" end;
  def epoch: sub("\\.[0-9]+Z$"; "Z") | try fromdateiso8601 catch null;'

ses_clean() { printf '%s' "$1" | LC_ALL=C tr -d '\000-\037\177'; }
ses_fail() { printf 'ERROR: %s %s: %s\n' "${TOOL}" "${SES_CMD}" "$(ses_clean "$*")" >&2; exit 2; }
# Messages carry labels and folders read from disk: no control character reaches the terminal.
ses_say() { printf '%s: %s\n' "${TOOL}" "$(ses_clean "$*")" >&2; }
ses_mtime() { stat -c %Y -- "$1" 2> /dev/null || stat -f %m -- "$1" 2> /dev/null; }
ses_ago() { local a; a=$(elapsed "$1"); case ${a} in now | '<1m') printf 'just now' ;; *) printf '%s ago' "${a}" ;; esac; }

ses_help() {
  local cli=claude o='--permission-mode <mode>, --model <model>, --dangerously-skip-permissions'
  [[ ${SES_TOOL} == codex ]] && cli=codex o='-m|--model <model>, -s|--sandbox <mode>, --dangerously-bypass-approvals-and-sandbox'
  cat << EOF
${TOOL} last [<dir>] [--all] [--json]
    Each account's newest ${cli} session in <dir> (default: here), newest first: your own sessions, and
    unclassified ones marked unknown?; --all adds crew and headless runs. A folder that starts with -
    is written ./-x. Exit 0 found, 1 none, 2 usage error or missing jq.
${TOOL} resume-last [<dir>] [-- <option>...]
    Reopen the newest of your own sessions there, on the account that ran it. When that account has no
    headroom it stops and says when it frees up.
    Options after --: ${o}.
EOF
  if [[ ${SES_TOOL} == claude ]]; then
    printf '    It also prints the command that opens the session on another account, and refuses a running one.\n'
  else
    printf '    A Codex thread stays on its account; a running copy is not detected.\n'
  fi
  return 0
}

# Options after `--`, by arity; a value is passed on attached so no later scan reads it as an option.
ses_opts() {
  local o n v
  while (($#)); do
    o=$1 v=""; shift
    case ${SES_TOOL}:${o} in
      claude:--dangerously-skip-permissions | codex:--dangerously-bypass-approvals-and-sandbox) SES_OPTS+=("${o}"); continue ;;
      claude:--permission-mode | claude:--model | codex:--model | codex:--sandbox) n=${o} ;;
      codex:-m) n=--model ;;
      codex:-s) n=--sandbox ;;
      claude:--permission-mode=* | claude:--model=* | codex:--model=* | codex:--sandbox=*) n=${o%%=*} v=${o#*=} ;;
      *) ses_fail "not allowed after --: $(ses_clean "${o}")" ;;
    esac
    if [[ ${o} != *=* ]]; then
      (($#)) || ses_fail "${n} needs a value"
      v=$1; shift
    fi
    [[ -n ${v} && ${v} != -* && ${v} != *[[:cntrl:]]* ]] || ses_fail "${n} needs a plain value that does not start with -"
    SES_OPTS+=("${n}=${v}")
  done
}

ses_main() {
  SES_TOOL=$1 SES_CMD=$2 SES_ALL=0 SES_JSON=0 SES_OPTS=()
  shift 2
  SES_ARGV=("$@")
  local dir=""
  while (($#)); do
    case $1 in
      -h | --help) ses_help; return 0 ;;
      --all) [[ ${SES_CMD} == last ]] || ses_fail "--all is for last"; SES_ALL=1 ;;
      --json) [[ ${SES_CMD} == last ]] || ses_fail "--json is for last"; SES_JSON=1 ;;
      --) [[ ${SES_CMD} == resume-last ]] || ses_fail "options after -- are for resume-last"; shift; ses_opts "$@"; break ;;
      -*) ses_fail "unknown option: $(ses_clean "$1")" ;;
      *) [[ -z ${dir} ]] || ses_fail "one folder at most"; dir=$1 ;;
    esac
    shift
  done
  [[ ${SES_CMD} == resume-last ]] && ses_safe_path
  command -v jq > /dev/null || ses_fail "jq is required"
  dir=${dir:-.}
  [[ -d ${dir} ]] || ses_fail "not a folder: ${dir}"
  # The x keeps $( ) from stripping a newline that ends the folder's own name.
  SES_DIR=$(cd -P -- "${dir}" 2> /dev/null && pwd -P && printf x) || ses_fail "cannot enter: ${dir}"
  SES_DIR=${SES_DIR%x}
  SES_DIR=${SES_DIR%$'\n'}
  [[ ${SES_DIR} != *[[:cntrl:]]* ]] || ses_fail "the folder's path holds a control character"
  if [[ ${SES_CMD} == last ]]; then ses_last; else "ses_${SES_TOOL}_open"; fi
}

# resume-last runs the CLI, and this tool again, from inside <dir>. Relative PATH entries (an empty one
# means the working dir) go first, with builtins only; then a relative $0 is re-executed by its absolute
# path, so neither `claude`/`codex` nor `"$0" refresh` can resolve to a file in <dir>.
ses_safe_path() {
  local parts p out="" self
  IFS=: read -r -a parts <<< "${PATH}"
  for p in ${parts[@]+"${parts[@]}"}; do [[ ${p} == /* ]] && out=${out:+${out}:}${p}; done
  [[ -n ${out} ]] || ses_fail "PATH holds no absolute directory"
  export PATH=${out}
  if [[ $0 != /* ]]; then
    self=$(cd -P -- "${USAGE_LIB%/*}/../bin" 2> /dev/null && pwd -P)/${TOOL}
    [[ ${self} == /* && -x ${self} ]] || ses_fail "cannot find ${TOOL} by an absolute path"
    exec "${self}" "${SES_CMD}" ${SES_ARGV[@]+"${SES_ARGV[@]}"}
  fi
  command -v "${SES_TOOL}" > /dev/null || ses_fail "${SES_TOOL} CLI not on PATH"
}

# The recorded folder is <dir>: the same string, or the same directory (device and inode) by another
# absolute path. A relative one is never tested: it would resolve against this process's folder.
ses_here() { [[ $1 == "${SES_DIR}" ]] || [[ $1 == /* && -d $1 && $1 -ef ${SES_DIR} ]]; }

# Rows, tab-separated: epoch iso label key id kind running folder lastfolder home tagged path size.
# No field is ever empty ("-" instead): read joins adjacent tabs.
ses_row() { local IFS=$'\t'; printf '%s\n' "$*"; }

ses_last() {
  local rows listed
  rows=$("ses_${SES_TOOL}_scan")
  listed=$(ses_listed <<< "${rows}")
  if ((SES_JSON)); then
    printf '%s' "${listed}" | jq -R -s -c 'split("\n") | map(select(length > 0) | split("\t")
      | {account: .[2], key: .[3], session_id: .[4], kind: .[5], last_active_at: (.[0] | tonumber),
         running: (if .[6] == "true" then true elif .[6] == "false" then false else null end), folder: .[7]})'
  else
    ses_table "${rows}" "${listed}"
  fi
  [[ -n ${listed} ]]
}

# Newest first; then per account its newest interactive and newest unknown session (every kind with --all).
ses_listed() {
  sort -t $'\t' -k1,1nr -k2,2r | awk -F'\t' -v all="${SES_ALL}" \
    'NF && (all || $6 == "interactive" || $6 == "unknown") && !seen[$10 SUBSEP $6]++'
}

# Crew and headless sessions newer than their account's newest interactive one (all, when it has none).
ses_hidden() {
  ((SES_ALL)) && { printf 0; return; }
  awk -F'\t' '{ k[NR] = $6; h[NR] = $10; e[NR] = $1 } $6 == "interactive" && $1 > top[$10] { top[$10] = $1 }
    END { for (i = 1; i <= NR; i++) if ((k[i] == "crew" || k[i] == "headless") && (!(h[i] in top) || e[i] > top[h[i]])) n++
          printf "%d", n }'
}

ses_table() {
  local listed=$2 hidden e iso label key id kind run folder rest
  hidden=$(ses_hidden <<< "$1")
  if [[ -z ${listed} ]]; then
    ses_say "no session of yours in $(ses_clean "${SES_DIR}")$( ((hidden)) && printf '; %s crew or headless hidden — see: %s last --all' "${hidden}" "${TOOL}")"
    return 0
  fi
  printf 'Sessions in %s\n%-22s %-28s %-9s %-12s %s\n' "$(ses_clean "${SES_DIR}")" ACCOUNT 'LAST ACTIVE' SESSION KIND STATE
  while IFS=$'\t' read -r e iso label key id kind run folder rest; do
    [[ ${key} == main ]] && label="${label} (slot)"
    [[ ${kind} == unknown ]] && kind='unknown?'
    case ${run} in true) run=running ;; false) run=- ;; *) run='?' ;; esac
    printf '%-22s %-28s %-9s %-12s %s%s\n' "$(ses_clean "${label}")" "$(clock_when "${e}") ($(ses_ago "${e}"))" "${id:0:8}" \
      "${kind}" "${run}" "$([[ ${folder} != "${SES_DIR}" ]] && printf '  (opens in %s)' "$(ses_clean "${folder}")")"
  done <<< "${listed}"
  ((hidden)) && printf '%s newer crew or headless sessions hidden (--all)\n' "${hidden}"
  if [[ ${SES_TOOL} == claude ]]; then
    printf 'reopen the newest of yours: clu resume-last   (any row: cd <folder> && clu =<key> --resume <id>)\n'
  else
    printf 'reopen the newest of yours: codex-usage resume-last\n'
  fi
}

# The newest session that is not the caller's own, when resume-last finds none of those.
ses_none() {
  local e iso label key id kind run folder last home rest
  IFS=$'\t' read -r e iso label key id kind run folder last home rest < <(sort -t $'\t' -k1,1nr -k2,2r <<< "$1" | grep . | head -1)
  if [[ -z ${id:-} ]]; then
    ses_say "no session started in $(ses_clean "${SES_DIR}")"
  else
    ses_say "no session of yours in $(ses_clean "${SES_DIR}"); the newest is ${kind} ${id:0:8} on $(ses_clean "${label}") (${TOOL} last --all)"
    ses_say "open it by hand: $(ses_manual "${key}" "${home}" "${folder}" "${id}")"
  fi
  exit 1
}

ses_manual() {   # <key> <home> <folder> <id>
  if [[ ${SES_TOOL} == claude ]]; then
    printf 'cd %q && clu =%s --resume %s' "$3" "$1" "$4"
  elif [[ $2 == "${MAIN_DIR}" ]]; then
    printf 'cd %q && env -u CODEX_HOME codex resume %s' "$3" "$4"
  else
    printf 'cd %q && CODEX_HOME=%q codex resume %s' "$3" "$2" "$4"
  fi
}

ses_pick() { awk -F'\t' '$6 == "interactive"' | sort -t $'\t' -k1,1nr -k2,2r | head -1; }

# A refresh as ensure_snapshot runs one: a child, then a bounded wait for whoever holds the lock.
ses_refresh() {
  local waited=0
  ses_say "quota readings are stale; refreshing…"
  "$0" refresh > /dev/null 2>&1
  while [[ -d ${LOCK_DIR} ]] && ((waited < ${TIMEOUT:-45} + 15)); do sleep 1; waited=$((waited + 1)); done
}

# ---- Claude: <home>/projects/<slug of the launch folder>/<id>.jsonl --------------------------------------

ses_slug() { local s=${1//[^A-Za-z0-9]/-}; ((${#s} <= 200)) && printf '%s' "${s}"; }

# Launch folders whose project dirs can hold <dir>'s sessions: <dir>; its repository root when <dir> is a
# native worktree (a session that entered one keeps its transcript there); that root's worktrees (Claude
# Code can move a transcript into one).
ses_claude_folders() {
  local root=${SES_DIR} w
  [[ ${SES_DIR} == */.claude/worktrees/* ]] && root=${SES_DIR%%/.claude/worktrees/*}
  printf '%s\n' "${SES_DIR}"
  [[ ${root} != "${SES_DIR}" ]] && printf '%s\n' "${root}"
  for w in "${root}"/.claude/worktrees/*/; do
    w=${w%/}
    [[ -d ${w} && ! -L ${w} && ${w} != "${SES_DIR}" && ${w} != *[[:cntrl:]]* ]] && printf '%s\n' "${w}"
  done
  return 0
}

# Ids of sessions running now in any home (Claude Code registers each in sessions/<pid>.json). Links are
# followed: a registry read through one can only make resume-last refuse.
ses_claude_live() {
  local h f sid pid start
  while IFS= read -r h; do
    for f in "${h}"/sessions/*.json; do
      [[ -f ${f} ]] || continue
      { IFS= read -r sid; IFS= read -r pid; IFS= read -r start; } < <(jq -r \
        '(.sessionId // "-" | tostring), (.pid // "-" | tostring), (.procStart // "-" | tostring)' "${f}" 2> /dev/null)
      alive_as "${pid:-}" "${start:-}" && printf '%s\n' "${sid}"
    done
  done < <(session_homes)
  return 0
}

# Four lines from a transcript's tail: last cwd, last entrypoint, last timestamp, that timestamp as epoch.
ses_claude_tail() {
  tail -c "${SES_TAIL}" "$1" | jq -R -r -n "${SES_JQ_DEF}"'[inputs | fromjson? | objects] as $o
    | ($o | map(.cwd | strings) | last | safe), ($o | map(.entrypoint | strings) | last | safe),
      ($o | map(.timestamp | strings) | last // "-" | safe | ., (if . == "-" then "-" else (epoch // "-") end))' 2> /dev/null
}

ses_claude_first_cwd() {
  LC_ALL=C grep -a -F '"cwd":' "$1" |
    jq -R -r -n "${SES_JQ_DEF}"'first(inputs | fromjson? | objects | .cwd | strings) // "-" | safe' 2> /dev/null
}

# Each file's bytes after a line "<mark><path>". The mark is random per batch, so no transcript byte can
# forge a frame. One jq reads a whole batch: its start-up, not parsing, is the cost.
ses_claude_frames() {   # <mark> <head|tail> <path>...
  local mark=$1 how=$2 f
  shift 2
  for f in "$@"; do printf '%s%s\n' "${mark}" "${f}"; "${how}" -c 32768 "${f}"; printf '\n'; done
}

# "H\t<path>\t<first cwd>" per file, from its head; the input ends with a bare mark.
SES_JQ_HEADS='($m | length) as $n | foreach (inputs, $m) as $l ({f: null, c: null, out: null};
  if ($l | startswith($m)) then {out: (if .f then ["H", .f, (.c // "-")] else null end), f: $l[$n:], c: null}
  elif .c != null then .out = null
  else (try ($l | fromjson) catch null) as $r | .out = null
    | .c = (if ($r | type) == "object" and ($r.cwd | type) == "string" then ($r.cwd | safe) else null end) end;
  .out // empty) | join("\t")'

# "T\t<path>\t<last cwd>\t<last entrypoint>\t<last timestamp>\t<its epoch>" per file, from its tail.
SES_JQ_TAILS='def str(k): if (k | type) == "string" then (k | safe) else null end;
  ($m | length) as $n | foreach (inputs, $m) as $l ({f: null, c: null, e: null, t: null, out: null};
  if ($l | startswith($m)) then
    {out: (if .f then ["T", .f, (.c // "-"), (.e // "-"), (.t // "-"), ((.t // "-") | epoch // "-" | tostring)] else null end),
     f: $l[$n:], c: null, e: null, t: null}
  else (try ($l | fromjson) catch null) as $r | .out = null
    | if ($r | type) == "object" then .c = (str($r.cwd) // .c) | .e = (str($r.entrypoint) // .e) | .t = (str($r.timestamp) // .t) else . end
  end;
  .out // empty) | join("\t")'

# grep -H, with the file name ended by \001: JSON text never holds that byte, and ses_claude_scan skips a
# home whose path holds any control character.
ses_grep_named() { LC_ALL=C grep -a -H --null "$@" 2> /dev/null | LC_ALL=C tr '\000' '\001'; }

# "K\t<path>\t<assistant>\t<last entrypoint>" per file, from raw matches over its whole bytes: jq over
# whole transcripts would be the scan's whole cost, and neither key nests in Claude Code's records.
ses_claude_marks() {
  ses_grep_named -o -E '"type":"assistant"|"entrypoint":"[^"]*"' "$@" | awk '
    { i = index($0, "\001"); if (!i) next; p = substr($0, 1, i - 1); t = substr($0, i + 1); seen[p] = 1
      if (t == "\"type\":\"assistant\"") a[p] = 1
      else { sub(/^"entrypoint":"/, "", t); sub(/"$/, "", t); e[p] = t } }
    END { for (p in seen) printf "K\t%s\t%d\t%s\n", p, a[p], (p in e && e[p] != "" ? e[p] : "-") }'
}

# "G\t<path>\t<1 when human>" per top-level turnOrigin. Only prompt records carry one, so grep hands jq
# about 1% of the bytes, and jq keeps a nested copy from deciding the kind.
ses_claude_origins() {
  ses_grep_named -F '"turnOrigin":"' "$@" | jq -R -r 'split("\u0001") | .[0] as $p
    | .[1:] | join("\u0001") | fromjson? | objects | .turnOrigin | strings
    | "G\t\($p)\t\(if . == "human" then 1 else 0 end)"' 2> /dev/null
}

# One line per file, in the order given: path first last entry iso epoch assistant human origin.
ses_claude_meta() {
  local m="frame-${RANDOM}${RANDOM}${RANDOM}:"
  { printf 'O\t%s\n' "$@"
    ses_claude_frames "${m}" head "$@" | jq -R -r -n --arg m "${m}" "${SES_JQ_DEF}${SES_JQ_HEADS}" 2> /dev/null
    ses_claude_frames "${m}" tail "$@" | jq -R -r -n --arg m "${m}" "${SES_JQ_DEF}${SES_JQ_TAILS}" 2> /dev/null
    ses_claude_marks "$@"
    ses_claude_origins "$@"; } | awk -F'\t' '
    $1 == "O" { ord[++n] = $2; next } $1 == "H" { hc[$2] = $3; next }
    $1 == "T" { tc[$2] = $3; te[$2] = $4; ti[$2] = $5; tt[$2] = $6; next }
    $1 == "K" { ka[$2] = $3; ke[$2] = $4; next }
    $1 == "G" { ko[$2] = 1; if ($3) kh[$2] = 1 }
    END { for (i = 1; i <= n; i++) { p = ord[i]; e = (p in te && te[p] != "-") ? te[p] : (p in ke ? ke[p] : "-")
      printf "%s\t%s\t%s\t%s\t%s\t%s\t%d\t%d\t%d\n", p, (p in hc ? hc[p] : "-"), (p in tc ? tc[p] : "-"), e,
        (p in ti ? ti[p] : "-"), (p in tt ? tt[p] : "-"), ka[p], kh[p], ko[p] } }'
}

# Whether this copy of a session wins over copies of the same id in other homes: the later last
# timestamp, then the larger file, then the home listed first. File times never decide: a copy or a
# restore rewrites them.
ses_claude_wins() {   # <home> <id> <iso> <size>
  local h2 g iso2 e2 size2 before=1
  while IFS= read -r h2; do
    [[ ${h2} == "$1" ]] && { before=0; continue; }
    [[ -d ${h2}/projects && ! -L ${h2}/projects ]] || continue
    for g in "${h2}"/projects/*/"$2".jsonl; do
      [[ -f ${g} && ! -L ${g} && ! -L ${g%/*} ]] || continue
      { IFS= read -r _; IFS= read -r _; IFS= read -r iso2; IFS= read -r e2; } < <(ses_claude_tail "${g}")
      [[ ${e2:-} =~ ^[0-9]+$ ]] || iso2=-
      size2=$(($(wc -c < "${g}")))
      # shellcheck disable=SC2071 # ISO-8601 UTC times order as text
      [[ ${iso2} > "$3" ]] && return 1
      [[ ${iso2} == "$3" ]] || continue
      ((size2 > $4 || (size2 == $4 && before))) && return 1
    done
  done < <(session_homes)
  return 0
}

# Rows for one batch of a home's transcripts (bm/bz/bp: mtime, size, path, newest first). Runs in
# ses_claude_home's scope: it reads that function's pdirs, pfolders, h, label and key and adds to found.
ses_claude_batch() {
  local j=0 f first last entry iso e asst human origin kind id i run lf t1 t2 t3 t4
  while IFS=$'\t' read -r f first last entry iso e asst human origin; do
    j=$((j + 1))
    ((asst)) || continue
    [[ ${first} != - ]] || first=$(ses_claude_first_cwd "${f}")
    if [[ ${last} == - || ${iso} == - ]]; then
      { IFS= read -r t1; IFS= read -r t2; IFS= read -r t3; IFS= read -r t4; } < <(ses_claude_tail "${f}")
      [[ ${t1:--} == - ]] || last=${t1}
      [[ ${t2:--} == - ]] || entry=${t2}
      [[ ${t3:--} == - ]] || iso=${t3} e=${t4}
    fi
    ses_here "${first:--}" || ses_here "${last:--}" || continue
    case ${entry:--} in
      sdk-*) kind=headless ;;
      cli) if ((human)); then kind=interactive; elif ((origin)); then kind=crew; else kind=unknown; fi ;;
      *) kind=unknown ;;
    esac
    [[ ${e:-} =~ ^[0-9]+$ ]] || e=${bm[j - 1]} iso=-
    id=${f##*/} id=${id%.jsonl}
    ses_claude_wins "${h}" "${id}" "${iso}" "${bz[j - 1]}" || continue
    # Folders whose names differ only in punctuation share a project dir: the one it started in wins.
    lf=-
    for ((i = 0; i < ${#pdirs[@]}; i++)); do
      [[ ${f%/*} == "${pdirs[i]}" ]] || continue
      [[ ${lf} == - || ${pfolders[i]} == "${first}" || (${first} == /* && -d ${first} && ${first} -ef ${pfolders[i]}) ]] && lf=${pfolders[i]}
    done
    run=false
    [[ $'\n'${SES_LIVE}$'\n' == *$'\n'"${id}"$'\n'* ]] && run=true
    ses_row "${e}" "${iso}" "${label}" "${key}" "${id}" "${kind}" "${run}" "${lf}" "${last:--}" "${h}" - "${f}" "${bz[j - 1]}"
    [[ ${found} == *" ${kind}="* ]] || found+="${kind}=${e} "
  done < <(ses_claude_meta "${bp[@]}")
}

# The oldest last-active time among the kinds still needed, or nothing while one is missing. A
# transcript's content is never newer than its last write, so a file older than that cannot change rows.
ses_claude_floor() {
  local kind s floor=""
  for kind in ${need}; do
    [[ ${found} == *" ${kind}="* ]] || return 0
    s=${found#*" ${kind}="} s=${s%% *}
    [[ -z ${floor} || ${s} -lt ${floor} ]] && floor=${s}
  done
  printf '%s' "${floor}"
}

ses_claude_home() {   # <home> <launch folder>...
  local h=$1 label key s m z f floor need found=" " pdirs=() pfolders=() udirs=() bm=() bz=() bp=()
  shift
  [[ -d ${h}/projects && ! -L ${h}/projects ]] || return 0
  label=$(home_label "${h}") key=main
  [[ ${h} == "${MAIN_DIR}" ]] || key=${h##*/}
  for f in "$@"; do
    s=$(ses_slug "${f}") || continue
    [[ -d ${h}/projects/${s} && ! -L ${h}/projects/${s} ]] || continue
    [[ " ${udirs[*]-} " == *" ${h}/projects/${s} "* ]] || udirs+=("${h}/projects/${s}")
    pdirs+=("${h}/projects/${s}") pfolders+=("${f}")
  done
  ((${#pdirs[@]})) || return 0
  need="interactive unknown"
  [[ ${SES_CMD} == resume-last ]] && need=interactive
  ((SES_ALL)) && need="interactive unknown crew headless"
  while IFS=$'\t' read -r m z f; do
    s=${f##*/}; [[ ${s%.jsonl} =~ ${SES_ID_RE} ]] || continue
    if ((${#bp[@]} == 0)); then
      floor=$(ses_claude_floor)
      [[ -n ${floor} && ${m} -lt ${floor} ]] && return 0
    fi
    bm+=("${m}") bz+=("${z}") bp+=("${f}")
    ((${#bp[@]} < 48)) && continue
    ses_claude_batch
    bm=() bz=() bp=()
  done < <(find "${udirs[@]}" -maxdepth 1 -type f -name '*.jsonl' -exec stat "${SES_STATF[@]}" {} + 2> /dev/null | sort -rn)
  ((${#bp[@]} == 0)) || ses_claude_batch
}

ses_claude_scan() {
  local h folders=() f
  if stat -c %Y / > /dev/null 2>&1; then SES_STATF=(-c '%Y	%s	%n'); else SES_STATF=(-f '%m	%z	%N'); fi
  SES_LIVE=$(ses_claude_live)
  while IFS= read -r f; do folders+=("${f}"); done < <(ses_claude_folders)
  while IFS= read -r h; do
    [[ -d ${h} && ${h} != *[[:cntrl:]]* ]] && ses_claude_home "${h}" "${folders[@]}"
  done < <(session_homes)
  return 0
}

# The latest reset among the spent buckets of a quota row that bind TARGET_MODEL (as rank_rows reads
# them: the premium bucket only for the model it names), as "in 2h13m (9:30pm)".
ses_claude_free() {
  local sl wl pl pv sa wa pa m p t=0
  IFS=$'\t' read -r _ _ _ _ sl _ wl _ pl pv _ _ _ sa wa pa _ <<< "$1"
  m=$(lower "${TARGET_MODEL}") p=$(lower "${PREMIUM_LABEL}") pl=$(lower "${pl}")
  [[ ${m} == *"${p}"* ]] || p=${pl}
  [[ ${sl} == 0 && ${sa} =~ ^[0-9]+$ ]] && ((sa > t)) && t=${sa}
  [[ ${wl} == 0 && ${wa} =~ ^[0-9]+$ ]] && ((wa > t)) && t=${wa}
  [[ ${pv} == 0 && ${pl} != - && ${pl} == "${p}" && ${m} == *"${p}"* && ${pa} =~ ^[0-9]+$ ]] && ((pa > t)) && t=${pa}
  if ((t)); then printf '%s (%s)' "$(in_reset "${t}")" "$(clock_when "${t}")"; else printf 'at a time no reading gave'; fi
}

ses_claude_offer() {   # <label> <id> <folder>
  local key rc=0
  key=$(best_key "$1" 2> /dev/null) || rc=$?
  if ((rc == 0)) && [[ -n ${key} ]]; then
    ses_say "to continue on $(label_for "${key}") now: $(ses_manual "${key}" - "$3" "$2")"
  else
    ses_say "no other account has headroom either"
  fi
}

# A dead credential, a slot logged out (checked live) or a spent bucket stops with the command that opens the session
# elsewhere by hand; anything not read fresh (no row, an old row, a failed probe) reopens on the same account.
ses_claude_route() {   # <label> <home> <id> <folder>
  local o row rname note obs tier
  for o in ${SES_OPTS[@]+"${SES_OPTS[@]}"}; do [[ ${o} == --model=* ]] && TARGET_MODEL=${o#--model=}; done
  ensure_snapshot live
  (($(snapshot_age) > TTL)) && ses_refresh
  if [[ $2 == "${MAIN_DIR}" ]] && slot_out; then   # no exclusion: any account may take it, an alias of the slot included
    ses_say "main: ~/.claude is not logged in"; ses_claude_offer "" "$3" "$4"; exit 1
  fi
  row=$(snapshot_rows 2> /dev/null | awk -F'\t' -v n="$1" -v slot="$([[ $2 == "${MAIN_DIR}" ]] && printf 1)" '
    slot && $11 == 1 { a = $0 } $2 == n { r = $0 } END { print (a != "" ? a : r) }')
  IFS=$'\t' read -r _ rname _ _ _ _ _ _ _ _ _ _ obs _ _ _ note <<< "${row}"
  case ${note:-} in
    'logged out'* | 'token expired'* | 'token rejected'* | 'token file unreadable'*)
      ses_say "$1: ${note} (if that is wrong, run: claude-usage refresh)"
      ses_claude_offer "${rname:-$1}" "$3" "$4"; exit 1 ;;
  esac
  if [[ -z ${row} || -n ${note:-} || ! ${obs:-} =~ ^[0-9]+$ ]] || (($(date +%s) - obs > TTL)); then
    ses_say "headroom on $1 is unknown (${note:-no fresh reading}); reopening there anyway"
    return 0
  fi
  tier=$(rank_rows <<< "${row}" | cut -f1)
  [[ ${tier} == 2 ]] || return 0
  ses_say "$1 has no headroom for ${TARGET_MODEL}; it frees up $(ses_claude_free "${row}")"
  ses_claude_offer "${rname:-$1}" "$3" "$4"
  exit 1
}

ses_claude_open() {
  local rows pick e iso label key id kind run folder last home rest
  rows=$(ses_claude_scan)
  pick=$(ses_pick <<< "${rows}")
  [[ -n ${pick} ]] || ses_none "${rows}"
  IFS=$'\t' read -r e iso label key id kind run folder last home rest <<< "${pick}"
  SES_PICK_ID=${id}
  [[ ${run} == true ]] && { ses_say "session ${id:0:8} on ${label} is running: /exit it first"; exit 1; }
  ses_claude_route "${label}" "${home}" "${id}" "${folder}"
  [[ -d ${folder} ]] || { ses_say "the session's launch folder is gone: $(ses_clean "${folder}")"; exit 1; }
  ses_say "reopening session ${id:0:8} (last active $(ses_ago "${e}")) on ${label} in $(ses_clean "${folder}")"
  [[ ${key} == main ]] && ses_say "main is a slot: the session reopens on whichever login ~/.claude holds now"
  [[ ${last} != - && ${last} != "${folder}" ]] && ses_say "it last worked in $(ses_clean "${last}")"
  cd -P -- "${folder}" || exit 1
  cmd_run "=${key}" --resume "${id}" ${SES_OPTS[@]+"${SES_OPTS[@]}"}
}

# Called by cmd_run in place of its session copy, after its waits: resume-last never moves a session,
# and a copy that started meanwhile must not be opened twice.
ses_before_exec() {
  if [[ $'\n'$(ses_claude_live)$'\n' == *$'\n'"${SES_PICK_ID}"$'\n'* ]]; then
    ses_say "session ${SES_PICK_ID:0:8} started running meanwhile: /exit it first"
    exit 1
  fi
  # shellcheck disable=SC2034 # cmd_run execs claude with it
  RUN_ARGS=("$@")
}

# ---- Codex: <home>/sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl ----------------------------------------

# Reads only each rollout's first line (session_meta, about 29 KB) and prints "<raw cwd>\t<path>"; jq
# then checks the matches. `exit` in BEGIN keeps awk from reading any file body as input.
SES_CODEX_AWK='BEGIN {
  for (i = 1; i < ARGC; i++) {
    f = ARGV[i]
    if (f ~ /[\t\n]/) continue
    if ((getline line < f) > 0 && index(line, "\"type\":\"session_meta\"")) {
      c = "?"
      if (match(line, /"cwd":"([^"\\]|\\.)*"/)) c = substr(line, RSTART + 7, RLENGTH - 8)
      if (c ~ /\t/) c = "?"
      print c "\t" f
    }
    close(f)
  }
  exit 0
}'

ses_codex_raw_here() {
  local p=$1
  [[ ${p} == '?' ]] && return 0
  if [[ ${p} == *\\* ]]; then p=$(printf '"%s"' "${p}" | jq -r . 2> /dev/null) || return 1; fi
  ses_here "${p}"
}

# Interactive sources are the rollout crate's INTERACTIVE_SESSION_SOURCES; subagents are never listed.
ses_codex_file() {   # <path> <label> <key> <home>
  local f=$1 cwd id src tag iso e kind
  { IFS= read -r cwd; IFS= read -r id; IFS= read -r src; IFS= read -r tag; } < <(head -n 1 "${f}" | jq -r "${SES_JQ_DEF}"'
    select(type == "object" and .type == "session_meta" and (.payload | type) == "object") | .payload
    | (.cwd | safe), (.id | safe),
      (.source | if type == "object" and length > 0 then (keys[0] + ":" + (.[keys[0]] | if type == "string" then . else "" end)) else . end | safe),
      (if (.creator_account_id | type) == "string" and .creator_account_id != "" then 1 else 0 end)' 2> /dev/null)
  [[ ${id:-} =~ ${SES_ID_RE} ]] && ses_here "${cwd:--}" || return 0
  case ${src} in
    cli | vscode | custom:atlas | custom:chatgpt) kind=interactive ;;
    subagent:*) return 0 ;;
    exec | mcp | internal:*) kind=headless ;;
    *) kind=unknown ;;
  esac
  { IFS= read -r iso; IFS= read -r e; } < <(tail -c 65536 "${f}" | jq -R -r -n "${SES_JQ_DEF}"'
    [inputs | fromjson? | objects | .timestamp | strings] | last // "-" | safe | ., (if . == "-" then "-" else (epoch // "-") end)' 2> /dev/null)
  [[ ${e:-} =~ ^[0-9]+$ ]] || { e=$(ses_mtime "${f}"); iso=-; }
  ses_row "${e:-0}" "${iso:--}" "$2" "$3" "${id}" "${kind}" null "${SES_DIR}" "${SES_DIR}" "$4" "${tag:-0}" "${f}" "$(($(wc -c < "${f}")))"
}

# Every rollout of every home whose session_meta names <dir>. Bound: one first line per rollout, plus one
# builtin -ef test per distinct recorded folder.
ses_codex_scan_all() {
  local label h key pairs raw match="" f
  while IFS=$'\t' read -r label h; do
    [[ -d ${h} && ! -L ${h} && -d ${h}/sessions && ! -L ${h}/sessions ]] || continue
    key=main
    [[ ${h} == "${MAIN_DIR}" ]] || { key=${h##*/}; valid_name "${key}" || continue; }
    pairs=$(find "${h}/sessions/" -type f -name 'rollout-*.jsonl' -exec awk "${SES_CODEX_AWK}" {} + 2> /dev/null)
    [[ -n ${pairs} ]] || continue
    match=""
    while IFS= read -r raw; do
      ses_codex_raw_here "${raw}" && match+="${raw}"$'\n'
    done < <(cut -f1 <<< "${pairs}" | sort -u)
    [[ -n ${match} ]] || continue
    while IFS= read -r f; do
      ses_codex_file "${f}" "${label}" "${key}" "${h}"
    done < <(awk -F'\t' 'NR == FNR { if ($0 != "") m[$0]; next } ($1 in m) { print $2 }' <(printf '%s' "${match}") - <<< "${pairs}")
  done < <(account_rows)
}

# One row per thread: the later last timestamp, then the larger file, then the home listed first.
ses_codex_dedupe() {
  awk -F'\t' 'NF { i = $5
    if (!(i in best) || $2 > iso[i] || ($2 == iso[i] && $13 + 0 > size[i])) { best[i] = $0; iso[i] = $2; size[i] = $13 + 0 } }
    END { for (i in best) print best[i] }'
}

ses_codex_scan() { ses_codex_scan_all | ses_codex_dedupe; }

ses_codex_offer() {
  local name how
  IFS=$'\t' read -r name _ _ _ _ how < <(best_row live 2> /dev/null < "${SNAPSHOT}")
  if [[ ${how:-} == ok && ${name} != "$1" ]]; then
    ses_say "Codex sessions do not move between accounts; ${name} has headroom for a new one: CODEX_HOME=\$(codex-usage home ${name}) codex"
  fi
}

# Same-account only; a non-transient note was refused before this.
ses_codex_route() {   # <label> <row>
  local wl wr rl rr cr un seen note t=0
  IFS=$'\t' read -r _ _ _ _ wl wr rl rr cr un seen _ note <<< "$2"
  if [[ -z $2 || -n ${note} || ! ${seen} =~ ^[0-9]+$ ]] || (($(date +%s) - seen > TTL)); then
    ses_say "headroom on $1 is unknown (${note:-no fresh reading}); reopening there anyway"
    return 0
  fi
  case $(eligibility "${wl}" "${rl}" "${cr}" "${un}") in
    0) return 0 ;;
    1) ses_say "$1 answers on credits only now: this session spends credits"; return 0 ;;
  esac
  spent "${wl}" && [[ ${wr} =~ ^[0-9]+$ ]] && ((wr > t)) && t=${wr}
  spent "${rl}" && [[ ${rr} =~ ^[0-9]+$ ]] && ((rr > t)) && t=${rr}
  if ((t)); then ses_say "$1 has no headroom; it frees up $(in_reset "${t}") ($(clock_when "${t}"))"; else ses_say "$1 has no headroom"; fi
  ses_codex_offer "$1"
  exit 1
}

# The thread must be checkable by Codex's own resume account check (it skips untagged threads and
# non-ChatGPT logins; the login is as the last reading saw it, which failed refreshes can keep for about
# 7 TTL) and must name one rollout, plain or compressed, in its home (Codex picks among several by its own
# rule).
ses_codex_guard() {   # <label> <home> <id> <tagged> <row> <all rows>
  local manual n email
  manual=$(ses_manual - "$2" "${SES_DIR}" "$3")
  IFS=$'\t' read -r _ _ email _ <<< "$5"
  if [[ $4 != 1 ]]; then
    ses_say "thread ${3:0:8} records no creator account, so Codex cannot check it against the login on $1"
  elif [[ ${email:--} == - ]]; then
    ses_say "no ChatGPT login is confirmed on $1, so Codex cannot check the thread belongs to it"
  else
    n=$({ awk -F'\t' -v h="$2" -v i="$3" '$10 == h && $5 == i { print $12 }' <<< "$6"
      find "$2/sessions/" -type f \( -name "rollout-*$3*.jsonl" -o -name "rollout-*$3*.jsonl.zst" \) 2> /dev/null; } |
      sed 's/\.zst$//' | sort -u | grep -c .)
    ((n == 1)) && return 0
    ses_say "thread ${3:0:8} has ${n} rollouts on $1, and Codex picks which one opens"
  fi
  ses_say "open it by hand if it is yours: ${manual}"
  exit 1
}

ses_codex_open() {
  local all rows pick e iso label key id kind run folder last home tag rest row note envcmd
  # A key or endpoint in the environment would stand in for the home's ChatGPT login, which the check needs.
  unset OPENAI_API_KEY CODEX_API_KEY OPENAI_BASE_URL CODEX_REFRESH_TOKEN_URL_OVERRIDE
  all=$(ses_codex_scan_all)
  rows=$(ses_codex_dedupe <<< "${all}")
  pick=$(ses_pick <<< "${rows}")
  [[ -n ${pick} ]] || ses_none "${rows}"
  IFS=$'\t' read -r e iso label key id kind run folder last home tag rest <<< "${pick}"
  (($(snapshot_age) > TTL)) && ses_refresh
  if [[ ${key} == main ]] && slot_out; then ses_say "main: ~/.codex is not logged in"; ses_codex_offer ""; exit 1; fi
  row=$(awk -F'\t' -v n="${label}" -v slot="$([[ ${key} == main ]] && printf 1)" '
    slot && $12 == 1 { a = $0 } $2 == n { r = $0 } END { print (a != "" ? a : r) }' "${SNAPSHOT}" 2> /dev/null)
  IFS=$'\t' read -r _ _ _ _ _ _ _ _ _ _ _ _ note <<< "${row}"
  if [[ -n ${note:-} ]] && ! transient "${note}"; then
    ses_say "${label}: ${note} (if that is wrong, run: codex-usage refresh)"
    ses_codex_offer "${label}"
    exit 1
  fi
  ses_codex_guard "${label}" "${home}" "${id}" "${tag}" "${row}" "${all}"
  ses_codex_route "${label}" "${row}"
  ses_say "reopening thread ${id:0:8} (last active $(ses_ago "${e}")) on ${label}; Codex sessions are not checked for a running copy"
  [[ ${key} == main ]] && ses_say "main is a slot: Codex refuses the thread if ~/.codex now holds another login"
  IFS=$'\t' read -r -a envcmd <<< "$(env_for "${home}")"
  cd -P -- "${SES_DIR}" || exit 1
  # --enable configures only an app-server this command embeds; a running daemon would skip the check.
  exec "${envcmd[@]}" codex resume --no-daemon --enable cli_resume_account_check ${SES_OPTS[@]+"${SES_OPTS[@]}"} "${id}"
}
