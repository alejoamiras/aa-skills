# shellcheck shell=bash
# shellcheck disable=SC2016 # jq programs, not shell
# claude-usage mcp: compares every account's user-scope MCP servers with the shared skills-folder plugin, and
# deletes the user copies that the plugin makes redundant (a user entry at a plugin server's endpoint hides it).
# Entries can hold credentials, so no entry value reaches argv or a message: jq reads every file by path and
# prints names only, and xtrace stays off while config_update holds a config in shell variables. Bash 3.2.

MCP_ID="shared-mcp@skills-dir"
MCP_LABELS=() MCP_KEYS=() MCP_DIRS=()
MCP_W=7

mcp_fail() { printf 'claude-usage mcp: %s\n' "$*" >&2; exit 2; }
mcp_line() { printf '%-*s  %s\n' "${MCP_W}" "$1" "$2"; }

mcp_usage() {
  printf '%s\n' \
    'claude-usage mcp [check [<dir>]]' \
    '    Compare every account'"'"'s user-scope MCP servers with the shared plugin at ~/.claude/skills/shared-mcp,' \
    '    or lint and compare an unlinked candidate <dir>. Names only, never values.' \
    '    Exit 0 in sync, 1 differences (each listed), 2 unreadable input.' \
    'claude-usage mcp prune [<account>]' \
    '    List the user-scope copies identical to a shared server; they hide the plugin'"'"'s copy.' \
    'claude-usage mcp prune --delete <account>' \
    '    Delete them from one account, named by its exact key or label, with no session running.' \
    '    Refuses (exit 1) while the account or a usage refresh is busy.'
}

# Names come from files the owner writes; control characters would reach the terminal. index([$x]) wraps its
# needle so an array-typed value never matches as a subarray. prunable: an identical copy is deletable only
# when no user entry that survives shares its endpoint, since that entry would go on hiding the plugin's.
# dupes: the groups of shared servers Claude Code loads as one; between plugin servers a stdio endpoint also
# counts env, which a user entry's does not.
MCP_JQ_DEFS='def clean: tostring | gsub("[[:cntrl:]]"; "?");
def endpoint: if type != "object" then null
  elif (.url | type) == "string" then
    (.url | capture("^(?<s>[^:/?#]+)://(?<i>[^/?#@]*@)?(?<h>\\[[^]]*\\]|[^:/?#]*)(?::(?<p>[0-9]+))?(?<r>[^?#]*)(?<q>\\?[^#]*)?") // null) as $m
    | if $m == null then {u: .url} else ($m.s | ascii_downcase) as $s
      | {u: "\($s)://\($m.i // "")\($m.h | ascii_downcase)\(if $m.p == null or ({https: "443", wss: "443", http: "80", ws: "80"}[$s] == $m.p) then "" else ":" + $m.p end)\($m.r | sub("/+$"; ""))\($m.q // "" | if . == "?" then "" else . end)"} end
  elif (.command | type) == "string" then {c: ([.command] + (.args | if type == "array" then . else [] end))}
  else null end;
def prunable($s): . as $u
  | [to_entries[] | select(.key as $k | ($s | has($k)) and $s[$k] == .value) | .key] as $red
  | [to_entries[] | select(.key as $k | $red | index([$k]) | not) | .value | endpoint | select(. != null)] as $kept
  | [$red[] | select(($u[.] | endpoint) as $ep | $ep == null or ($kept | index([$ep])) == null)];
def dupes: [to_entries[] | .value as $e | {n: .key, k: ($e | endpoint | if type == "object" and has("c") then . + {e: ($e.env // {})} else . end)}]
  | group_by(.k) | map(select(length > 1) | map(.n));'

# A missing file reads as {}; anything present must be one JSON object, and a broken link fails closed.
mcp_obj() {
  [[ -L $1 && ! -e $1 ]] && mcp_fail "$1 is a broken symlink"
  [[ -e $1 ]] || return 1
  jq -e -s 'length == 1 and (.[0] | type) == "object" and ((.[0].mcpServers | type) as $t | $t == "object" or $t == "null")' \
    "$1" > /dev/null 2>&1 || mcp_fail "$1: expected one JSON object with an object mcpServers (content not shown)"
}

# The slurp target for a config: the file, or /dev/null for a missing one.
mcp_src() { if mcp_obj "$1"; then printf '%s' "$1"; else printf /dev/null; fi; }

mcp_homes() {
  local label dir
  while IFS=$'\t' read -r label dir; do
    MCP_LABELS+=("${label}")
    MCP_DIRS+=("${dir}")
    if [[ ${dir} == "${MAIN_DIR}" ]]; then MCP_KEYS+=(main); else MCP_KEYS+=("${dir##*/}"); fi
    ((${#label} > MCP_W)) && MCP_W=${#label}
  done < <(account_rows)
}

# The shared plugin: a minimal manifest and, per transport, only the keys and types Claude Code's plugin schema
# accepts. Prints the reason per server and key, never a value.
mcp_load_shared() {
  local p="$1" bad
  [[ -L ${p} && ! -e ${p} ]] && mcp_fail "${p} is a broken symlink"
  [[ -d ${p} ]] || mcp_fail "no shared plugin at ${p}"
  mcp_obj "${p}/.claude-plugin/plugin.json" || mcp_fail "${p}/.claude-plugin/plugin.json is missing"
  mcp_obj "${p}/.mcp.json" || mcp_fail "${p}/.mcp.json is missing"
  jq -e '.name == "shared-mcp" and (to_entries | all(.key as $k | (["name", "description", "version"] | index([$k])) != null and (.value | type) == "string"))' \
    "${p}/.claude-plugin/plugin.json" > /dev/null 2>&1 ||
    mcp_fail "${p}/.claude-plugin/plugin.json: only string name (shared-mcp), description and version are supported"
  bad=$(jq -r "${MCP_JQ_DEFS}"'
    def strs: type == "object" and all(.[]; type == "string");
    def only($n; $ok): keys[] | . as $k | select($ok | index([$k]) | not) | "\($n): \($k | clean)";
    if keys != ["mcpServers"] or (.mcpServers | type) != "object" then "the file: only an object mcpServers"
    else .mcpServers | to_entries[] | (.key | clean) as $n | .value as $e
      | if ($e | type) != "object" then "\($n): not an object"
        elif ($e | has("command")) == ($e | has("url")) then "\($n): needs exactly one of command and url"
        elif $e | has("command") then
          ($e | only($n; ["type", "command", "args", "env"])),
          (if ($e | has("type")) and $e.type != "stdio" then "\($n): type" else empty end),
          (if ($e.command | type) != "string" then "\($n): command" else empty end),
          (if ($e | has("args")) and (($e.args | type) != "array" or ($e.args | any(type != "string"))) then "\($n): args" else empty end),
          (if ($e | has("env")) and ($e.env | strs | not) then "\($n): env" else empty end)
        else
          ($e | only($n; ["type", "url", "headers", "headersHelper"])),
          (if (["http", "sse", "ws"] | index([$e.type])) == null then "\($n): type (http, sse or ws)" else empty end),
          (if ($e.url | type) != "string" then "\($n): url" else empty end),
          (if ($e | has("headers")) and ($e.headers | strs | not) then "\($n): headers" else empty end),
          (if ($e | has("headersHelper")) and ($e.headersHelper | type) != "string" then "\($n): headersHelper" else empty end)
        end end' "${p}/.mcp.json" 2> /dev/null) || mcp_fail "${p}/.mcp.json: cannot be read"
  [[ -z ${bad} ]] || mcp_fail "${p}/.mcp.json: unsupported entry fields:"$'\n'"${bad}"
  # Claude Code loads only the first of each group, so prune would delete the user copies of the others.
  bad=$(jq -r "${MCP_JQ_DEFS}"'.mcpServers | dupes[] | map(clean) | join(", ")' "${p}/.mcp.json" 2> /dev/null) ||
    mcp_fail "${p}/.mcp.json: cannot be read"
  [[ -z ${bad} ]] || mcp_fail "${p}/.mcp.json: servers on one endpoint, of which Claude Code loads one:"$'\n'"${bad}"
}

# A shared entry must hold no literal secret: env and header values are ${NAME} references (a header may
# put an auth scheme first), and a url carries no userinfo or query and is https/wss unless on loopback.
mcp_lint() {
  jq -r "${MCP_JQ_DEFS}"'
    .mcpServers | to_entries[] | (.key | clean) as $n | .value as $e
    | ($e.env // {} | to_entries[] | select(.value | test("^\\$\\{[A-Za-z_][A-Za-z0-9_]*\\}$") | not) | "\($n): env \(.key | clean)"),
      ($e.headers // {} | to_entries[] | select(.value | test("^((Bearer|Basic|Token) )?\\$\\{[A-Za-z_][A-Za-z0-9_]*\\}$") | not) | "\($n): header \(.key | clean)"),
      ($e.url // empty
        | (if test("^[^:/?#]+://[^/?#]*@") then "\($n): url userinfo" else empty end),
          (if test("[?]") then "\($n): url query" else empty end),
          ((capture("^(?<s>[^:/?#]+)://(?:[^/?#@]*@)?(?<h>\\[[^]]*\\]|[^:/?#]*)") // {s: "", h: ""}) as $m
            | ($m.h | ascii_downcase) as $h
            | if (["https", "wss"] | index([$m.s | ascii_downcase])) != null or $h == "localhost" or $h == "[::1]" or ($h | test("^127(\\.[0-9]{1,3}){3}$")) then empty
              else "\($n): url scheme (https or wss)" end))' "$1/.mcp.json" 2> /dev/null || mcp_fail "$1/.mcp.json: cannot be read"
}

# on, off, or bad: the plugin's state in the slot's settings.json, which every linked account shares.
mcp_enabled() {
  local f="${MAIN_DIR}/settings.json"
  mcp_obj "${f}" || { printf on; return; }
  jq -r --arg id "${MCP_ID}" '.enabledPlugins as $e | ($e | type) as $t
    | if $t == "null" then "on" elif $t != "object" then "bad"
      elif ($e | has($id)) then (if $e[$id] == true then "on" else "off" end) else "on" end' "${f}" 2> /dev/null || printf bad
}

# ok, or why prune must leave home i alone: it does not load this plugin through the slot's settings. Linking
# moves a home's own settings.json aside, so that is named whether or not the home is linked.
mcp_state() {
  local i="$1" h="${MCP_DIRS[$1]}" s="${MAIN_DIR}/settings.json" why=""
  if [[ ${MCP_KEYS[i]} != main ]]; then
    if ! [[ ${h}/settings.json -ef ${s} ]] && [[ -e ${h}/settings.json || -L ${h}/settings.json || -e ${s} || -L ${s} ]]; then
      why='own settings.json'
    fi
    [[ ${h}/skills/shared-mcp -ef ${MAIN_DIR}/skills/shared-mcp ]] || why="${why:+${why}, }not linked"
  fi
  [[ -n ${why} ]] && { printf '%s' "${why}"; return; }
  [[ ${MCP_ON} == on ]] || { printf 'plugin disabled'; return; }
  printf ok
}

# Home i against the shared set, one line per kind.
mcp_compare() {
  jq -n -r --slurpfile c "$(mcp_src "$(account_cfg "${MCP_KEYS[$1]}")")" --slurpfile sh "$2/.mcp.json" "${MCP_JQ_DEFS}"'
    ($c[0] // {}) as $cfg | ($cfg.mcpServers // {}) as $u | $sh[0].mcpServers as $s
    | [$u | keys[] | select(. as $k | $s | has($k))] as $same
    | ($u | prunable($s)) as $red
    | (if ($red | length) > 0 then "redundant: \($red | map(clean) | join(", "))" else empty end),
      (($same - [$same[] | select(. as $k | $u[$k] == $s[$k])]) | if length > 0 then "conflict: \(map(clean) | join(", "))" else empty end),
      ($u | to_entries[] | select(.key as $k | $s | has($k) | not) | .key as $k | (.value | endpoint) as $ep
        | select($ep != null) | $s | to_entries[] | select((.value | endpoint) == $ep)
        | "shadows: \($k | clean) (same endpoint as shared \(.key | clean))"),
      ([$cfg.projects // {} | if type == "object" then .[] else empty end | .disabledMcpServers? // []
        | if type == "array" then .[] else empty end | strings | select(. as $n | $s | has($n))]
        | group_by(.)[] | "opt-outs: \(.[0] | clean) in \(length) project(s)")' 2> /dev/null ||
    mcp_fail "cannot compare ${MCP_LABELS[$1]}"
}

# Every input validated up front, so a bad file stops the run before any line prints. MCP_ON: on, off.
mcp_settle() {
  local i
  MCP_ON=$(mcp_enabled) || exit 2
  [[ ${MCP_ON} == bad ]] && mcp_fail "${MAIN_DIR}/settings.json: enabledPlugins is not an object"
  for ((i = 0; i < ${#MCP_KEYS[@]}; i++)); do mcp_src "$(account_cfg "${MCP_KEYS[i]}")" > /dev/null; done
}

# Servers outside the shared set that only some accounts hold, or that accounts define differently.
mcp_cross() {
  local i files=() labels="" n=${#MCP_KEYS[@]}
  for ((i = 0; i < n; i++)); do
    mcp_obj "$(account_cfg "${MCP_KEYS[i]}")" || continue
    files+=("$(account_cfg "${MCP_KEYS[i]}")")
    labels+="${MCP_LABELS[i]}"$'\n'
  done
  ((${#files[@]})) || return 0
  jq -n -r --arg labels "${labels%$'\n'}" --argjson total "${n}" --slurpfile sh "$1/.mcp.json" "${MCP_JQ_DEFS}"'
    ($labels | split("\n")) as $l | $sh[0].mcpServers as $s
    | [[inputs] | to_entries[] | $l[.key] as $lab | .value.mcpServers // {} | to_entries[]
        | select(.key as $k | $s | has($k) | not) | {n: .key, l: $lab, d: .value}]
    | group_by(.n)[] | (.[0].n | clean) as $n | (map(.l) | join(", ")) as $ls
    | (if length < $total then "only\t\($n): \($ls)" else empty end),
      (if (map(.d) | unique | length) > 1 then "differs\t\($n): \($ls)" else empty end)' "${files[@]}" 2> /dev/null ||
    mcp_fail "cannot compare servers across accounts"
}

mcp_check() {
  local dir="${1:-}" p i line state rc=0 lint out
  (($# <= 1)) || mcp_fail "usage: claude-usage mcp check [<dir>]"
  p="${dir:-${MAIN_DIR}/skills/shared-mcp}"
  mcp_load_shared "${p}"
  mcp_homes
  mcp_settle
  out=$(jq -r "${MCP_JQ_DEFS}"'.mcpServers | keys | map(clean) | join(", ")' "${p}/.mcp.json" 2> /dev/null) ||
    mcp_fail "${p}/.mcp.json: cannot be read"
  mcp_line shared "shared-mcp: ${out}"
  lint=$(mcp_lint "${p}") || exit 2
  while IFS= read -r line; do [[ -n ${line} ]] && { mcp_line secret "${line}"; rc=1; }; done <<< "${lint}"
  for ((i = 0; i < ${#MCP_KEYS[@]}; i++)); do
    out=$(mcp_compare "${i}" "${p}") || exit 2
    if [[ -z ${dir} ]]; then
      state=$(mcp_state "${i}")
      [[ ${state} == ok ]] || { mcp_line "${MCP_LABELS[i]}" "${state}"; rc=1; }
    fi
    while IFS= read -r line; do
      [[ -n ${line} ]] || continue
      mcp_line "${MCP_LABELS[i]}" "${line}"
      [[ ${line} == opt-outs:* ]] || rc=1
    done <<< "${out}"
  done
  out=$(mcp_cross "${p}") || exit 2
  while IFS=$'\t' read -r state line; do
    [[ -n ${state} ]] && mcp_line "${state}" "${line}"
  done <<< "${out}"
  return "${rc}"
}

# Home index for an exact key or label; a query naming two homes, or none, refuses. Not resolve_key: its
# substring match would let `other` select an account labelled `another`.
mcp_pick() {
  local q="$1" i hit=""
  for ((i = 0; i < ${#MCP_KEYS[@]}; i++)); do
    [[ ${MCP_KEYS[i]} == "${q}" || ${MCP_LABELS[i]} == "${q}" ]] || continue
    [[ -z ${hit} ]] || mcp_fail "${q} names more than one account; use its key"
    hit=${i}
  done
  [[ -n ${hit} ]] || mcp_fail "no account with key or label ${q} (try: claude-usage list)"
  printf '%s' "${hit}"
}

# Stricter than account_busy, which config_update runs: any session file naming a live pid counts, procStart
# or not (a recycled pid only fails safe), and so does a session dir or file that cannot be read.
mcp_quiet() {
  local h="$1" f pid
  [[ ! -e ${h}/sessions || (-r ${h}/sessions && -x ${h}/sessions) ]] || return 1
  for f in "${h}"/sessions/*.json; do
    [[ -e ${f} ]] || continue
    pid=$(jq -r '.pid // empty' "${f}" 2> /dev/null) || return 1
    [[ ${pid} =~ ^[0-9]+$ ]] || return 1
    kill -0 "${pid}" 2> /dev/null && return 1
  done
  for f in "${h}"/.launching/*; do
    reservation_live "${f}" && return 1
  done
  return 0
}

mcp_redundant() {
  jq -n -r --slurpfile c "$(mcp_src "$(account_cfg "${MCP_KEYS[$1]}")")" --slurpfile sh "$2/.mcp.json" "${MCP_JQ_DEFS}"'
    ($c[0].mcpServers // {}) as $u | $sh[0].mcpServers as $s
    | $u | prunable($s)[] | clean' 2> /dev/null ||
    mcp_fail "cannot compare ${MCP_LABELS[$1]}"
}

# Claude Code's own validator, in a throwaway config dir: it writes a .claude.json wherever it runs.
mcp_validate() {
  local v rc
  command -v claude > /dev/null || mcp_fail "prune --delete needs the claude CLI to validate $1"
  v=$(mktemp -d "${TMPDIR:-/tmp}/claude-usage-mcp.XXXXXX") || mcp_fail "cannot create a scratch dir"
  CLAUDE_CONFIG_DIR="${v}" claude plugin validate "$1" > /dev/null 2>&1 < /dev/null
  rc=$?
  rm -rf "${v}"
  ((rc == 0)) || mcp_fail "claude plugin validate rejects $1 (run it yourself to see why)"
}

# The test and mcp_quiet run inside config_update, under its lock, so an entry edited since the listing stays
# and a duplicate added to the shared set since mcp_load_shared blocks the write.
# Prune holds the usage refresh lock, which a refresh that runs Claude on every account also takes, across
# the write; a holder past its stale age can still lose it.
mcp_delete() {
  local i="$1" p="$2" key="${MCP_KEYS[$1]}" cfg before after rc
  cfg=$(account_cfg "${key}")
  [[ -L ${cfg} || (-e ${cfg} && ! -f ${cfg}) ]] && mcp_fail "${cfg} is a symlink or not a regular file — not touching it"
  mcp_validate "${p}"
  take_refresh_lock || { mcp_line "${MCP_LABELS[i]}" "busy (usage refresh), retry later"; return 1; }
  before=$(mcp_redundant "${i}" "${p}") || { release_lock; exit 2; }
  config_update "${key}" "${MCP_JQ_DEFS}"'
    if ($sh | length) == 1 and ($sh[0] | type) == "object" and ($sh[0].mcpServers | type) == "object"
      and ($sh[0].mcpServers | all(.[]; type == "object")) and type == "object" and (.mcpServers | type) == "object"
      and ($sh[0].mcpServers | dupes | length) == 0
    then (.mcpServers | prunable($sh[0].mcpServers)) as $del | .mcpServers |= with_entries(select(.key as $k | $del | index([$k]) | not))
    else . end' --slurpfile sh "${p}/.mcp.json"
  rc=$?
  release_lock
  ((rc == 2)) && { mcp_line "${MCP_LABELS[i]}" "busy, retry later"; return 1; }
  ((rc == 0)) || mcp_fail "could not rewrite ${cfg}"
  after=$(mcp_redundant "${i}" "${p}") || exit 2
  before=$(comm -23 <(printf '%s\n' "${before}" | sort) <(printf '%s\n' "${after}" | sort) | paste -sd, - | sed 's/,/, /g')
  [[ -n ${before} ]] && mcp_line "${MCP_LABELS[i]}" "removed: ${before}"
  [[ -z ${after} ]]
}

mcp_prune() {
  local del="" q="" p="${MAIN_DIR}/skills/shared-mcp" i first=0 last state names rc=0
  while (($#)); do
    case "$1" in
      --delete) del=1 ;;
      -*) mcp_fail "unknown option: $1" ;;
      *) [[ -z ${q} ]] || mcp_fail "usage: claude-usage mcp prune [--delete] <account>"; q="$1" ;;
    esac
    shift
  done
  [[ -n ${del} && -z ${q} ]] && mcp_fail "prune --delete needs one account (its exact key or label)"
  mcp_load_shared "${p}"
  mcp_homes
  mcp_settle
  last=$((${#MCP_KEYS[@]} - 1))
  [[ -n ${q} ]] && { first=$(mcp_pick "${q}") || exit 2; last=${first}; }
  for ((i = first; i <= last; i++)); do
    names=$(mcp_redundant "${i}" "${p}") || exit 2
    [[ -n ${names} ]] || continue
    state=$(mcp_state "${i}")
    if [[ ${state} != ok ]]; then
      mcp_line "${MCP_LABELS[i]}" "skipped: ${state}"; rc=1
    elif [[ -z ${del} ]]; then
      mcp_line "${MCP_LABELS[i]}" "would remove: $(printf '%s\n' "${names}" | paste -sd, - | sed 's/,/, /g')"; rc=1
    else
      mcp_delete "${i}" "${p}" || rc=1
    fi
  done
  return "${rc}"
}

mcp_main() {
  local cmd="${1:-check}" rc
  (($#)) && shift
  xtrace_off
  command -v jq > /dev/null || mcp_fail "jq is required"
  case "${cmd}" in
    check) mcp_check "$@" ;;
    prune) mcp_prune "$@" ;;
    -h | --help | help) mcp_usage ;;
    *) mcp_fail "unknown subcommand: ${cmd} (try: claude-usage mcp --help)" ;;
  esac
  rc=$?
  xtrace_restore
  return "${rc}"
}
