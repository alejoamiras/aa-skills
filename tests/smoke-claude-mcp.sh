#!/usr/bin/env bash
# Smoke test for `claude-usage mcp` (lib/mcp.sh) and config_update's write path: a throwaway HOME and accounts
# root, a jq shim that records its argv and a claude stub on PATH. No real account, config or ~/.claude is touched.
# Server names are invented; MARK is planted in every value and must surface nowhere.
# shellcheck disable=SC2016 # literal ${NAME} references and jq programs
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CU="$ROOT/bin/claude-usage"
S="$(cd "$(mktemp -d)" && pwd -P)"
KIDS=()
trap 'kill ${KIDS[@]+"${KIDS[@]}"} 2>/dev/null; chmod -R u+rwx "$S" 2>/dev/null; rm -rf "$S"' EXIT
export HOME="$S/home" XDG_CACHE_HOME="$S/cache" XDG_STATE_HOME="$S/state" TMPDIR="$S/tmp"
export CLAUDE_ACCOUNTS_ROOT="$HOME/.claude-accounts"
unset CLAUDE_CONFIG_DIR CLAUDE_USAGE_SKIP_MAIN XDG_RUNTIME_DIR CLAUDE_CODE_TMPDIR
case "$HOME/$CLAUDE_ACCOUNTS_ROOT/$TMPDIR" in "$S"/*"$S"/*"$S"/*) ;; *) echo "scratch roots escaped $S" >&2; exit 1 ;; esac
A="$CLAUDE_ACCOUNTS_ROOT" M="$HOME/.claude" P="$S/plugin" MARK=planted-marker
REALJQ=$(command -v jq) || { echo "jq is required" >&2; exit 1; }
mkdir -p "$S/bin" "$TMPDIR"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/jq.argv"\nexec "%s" "$@"\n' "$S" "$REALJQ" > "$S/bin/jq"
cat > "$S/bin/claude" <<STUB
#!/usr/bin/env bash
[[ \$1 == --version ]] && { echo "9.9.9 (Claude Code)"; exit 0; }
if [[ \$1 == plugin && \$2 == validate ]]; then
  printf '%s\n' "\${CLAUDE_CONFIG_DIR-unset}" > "$S/validate.dir"
  [[ -f "$S/validate.swap" ]] && mv "$S/validate.swap" "$P/.mcp.json"
  exit "\$(cat "$S/validate.rc" 2>/dev/null || echo 0)"
fi
exit 0
STUB
chmod +x "$S/bin/jq" "$S/bin/claude"
export PATH="$S/bin:$PATH"
# No jq and no claude: the system dirs minus jq; bin.jq adds the jq shim back. The claude stub is only on PATH.
mkdir -p "$S/nojq" "$S/bin.jq"
tools=(); for f in /usr/bin/* /bin/*; do [ "${f##*/}" = jq ] || tools+=("$f"); done
ln -sf "${tools[@]}" "$S/nojq/" 2>/dev/null; ln -s "$S/bin/jq" "$S/bin.jq/jq"
FAIL=0

# mc_rc <rc> <label> <cmd...>: the command exits <rc>; its output lands in $S/out and $S/err.
mc_rc() {
  local want="$1" label="$2" rc; shift 2
  "$@" > "$S/out" 2> "$S/err"; rc=$?
  if [[ $rc == "$want" ]]; then echo "ok    $label"; else echo "FAIL  $label (exit $rc, want $want)"; sed 's/^/  | /' "$S/out" "$S/err"; FAIL=1; fi
}
mc_ok() { local label="$1"; shift; if "$@" >/dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; sed 's/^/  | /' "$S/out" "$S/err"; FAIL=1; fi; }
mc_has() { grep -qxF -- "$1" "$S/out"; }
mc_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
mc_sum() { cksum < "$1"; }

# The world: a shared plugin with two servers, the slot and two roster homes (key k-b shows as "bee"),
# every account linked and holding identical copies of both, plus a server of its own.
mc_reset() {
  rm -rf "$HOME" "$P" "$XDG_CACHE_HOME"; mkdir -p "$P/.claude-plugin" "$M/skills" "$A/a1/skills" "$A/k-b/skills"
  printf '{"name":"shared-mcp","description":"shared"}\n' > "$P/.claude-plugin/plugin.json"
  cat > "$P/.mcp.json" <<EOF
{"mcpServers":{
  "alpha-mcp":{"type":"http","url":"https://alpha.example/mcp/$MARK","headersHelper":"cat ~/.config/$MARK"},
  "beta-mcp":{"type":"http","url":"https://beta.example/$MARK/","headers":{"Authorization":"Bearer \${BETA_TOKEN}"}}}}
EOF
  printf '{}\n' > "$M/settings.json"
  ln -s "$P" "$M/skills/shared-mcp"
  printf 'k-b=bee\n' > "$A/labels.conf"
  local h
  for h in "$A/a1" "$A/k-b"; do ln -s "$M/skills/shared-mcp" "$h/skills/shared-mcp"; ln -s "$M/settings.json" "$h/settings.json"; done
  for h in "$HOME/.claude.json" "$A/a1/.claude.json" "$A/k-b/.claude.json"; do mc_cfg "$h" '.mcpServers += {"own-mcp": {"type": "http", "url": ("https://own.example/" + $x)}}'; done
}
# mc_cfg <file> [jq edit]: the shared servers plus the edit, mode 600, numStartups kept as an unrelated key.
mc_cfg() {
  "$REALJQ" -n --slurpfile sh "$P/.mcp.json" --arg x "$MARK" "{numStartups: 3, mcpServers: \$sh[0].mcpServers} | ${2:-.}" > "$1"
  chmod 600 "$1"
}
mc_no_mark() { ! grep -qF "$MARK" "$S/out" "$S/err" "$S/jq.argv"; }

mc_reset; mc_cfg "$A/a1/.claude.json" '.mcpServers += {"own-mcp": {"type": "http", "url": ("https://own.example/" + $x)}, "zeta": null}'
mc_rc 1 "redundant copies everywhere: check lists them" "$CU" mcp check
mc_ok "check: shared line, slot and label rows" eval 'mc_has "shared   shared-mcp: alpha-mcp, beta-mcp" && mc_has "main     redundant: alpha-mcp, beta-mcp" && mc_has "bee      redundant: alpha-mcp, beta-mcp"'
mc_ok "check: a server every account holds alike is no difference" eval '! grep -q own-mcp "$S/out"'
before=$(mc_sum "$A/a1/.claude.json")
mc_rc 1 "prune lists without writing" "$CU" mcp prune
mc_ok "prune: would remove, file unchanged" eval 'mc_has "a1       would remove: alpha-mcp, beta-mcp" && test "$(mc_sum "$A/a1/.claude.json")" = "$before"'
mc_rc 0 "prune --delete a1" "$CU" mcp prune --delete a1
mc_ok "delete: names removed, other keys, mode 600 and other homes kept" eval 'mc_has "a1       removed: alpha-mcp, beta-mcp" &&
  test "$("$REALJQ" -c "[.numStartups, (.mcpServers | keys)]" "$A/a1/.claude.json")" = "[3,[\"own-mcp\",\"zeta\"]]" &&
  test "$(mc_mode "$A/a1/.claude.json")" = 600 && "$REALJQ" -e ".mcpServers[\"alpha-mcp\"]" "$A/k-b/.claude.json"'
mc_ok "delete: the validator ran in a throwaway config dir, removed after" eval 'd=$(cat "$S/validate.dir") && case $d in "$TMPDIR"/*) test ! -e "$d" ;; *) false ;; esac'
mc_rc 0 "prune --delete by label" "$CU" mcp prune --delete bee
mc_ok "label: key's file pruned, no dir named after the label" eval 'test ! -e "$A/bee" && ! "$REALJQ" -e ".mcpServers[\"beta-mcp\"]" "$A/k-b/.claude.json"'
mc_rc 0 "prune --delete main" "$CU" mcp prune --delete main
mc_rc 0 "all pruned: check exits 0" "$CU" mcp check
mc_ok "sentinel absent from output and jq argv so far" mc_no_mark

mc_reset; rm "$A/a1/skills/shared-mcp" "$A/a1/settings.json" "$A/k-b/skills/shared-mcp"; printf '{}\n' > "$A/a1/settings.json"
mc_rc 1 "unlinked and own-settings homes" "$CU" mcp check
mc_ok "check names them; own settings show even when unlinked" eval 'mc_has "a1       own settings.json, not linked" && mc_has "bee      not linked"'
mc_rc 1 "prune --delete skips such a home" "$CU" mcp prune --delete a1
mc_ok "skip line, copies kept" eval 'mc_has "a1       skipped: own settings.json, not linked" && "$REALJQ" -e ".mcpServers[\"alpha-mcp\"]" "$A/a1/.claude.json"'
mc_cfg "$A/k-b/.claude.json" 'del(.mcpServers["alpha-mcp", "beta-mcp"])'
mc_rc 0 "an unlinked home with no copy: prune says nothing" "$CU" mcp prune bee
mc_reset; rm "$M/settings.json" "$A/a1/settings.json" "$A/k-b/settings.json"
mc_rc 1 "no settings.json anywhere counts as shared" "$CU" mcp check
mc_ok "no own-settings line" eval '! grep -q "own settings" "$S/out"'

mc_reset; printf '{"enabledPlugins":{"shared-mcp@skills-dir":false}}\n' > "$M/settings.json"
mc_rc 1 "an explicit false disables the plugin" "$CU" mcp prune --delete a1
mc_ok "disabled: skipped, copies kept" eval 'mc_has "a1       skipped: plugin disabled" && "$REALJQ" -e ".mcpServers[\"alpha-mcp\"]" "$A/a1/.claude.json"'
printf '{"enabledPlugins":"%s"}\n' "$MARK" > "$M/settings.json"
mc_rc 2 "enabledPlugins of the wrong type" "$CU" mcp check
mc_ok "its value is not shown" mc_no_mark

mc_reset; before=$(mc_sum "$A/a1/.claude.json")
printf 'k-b=another\n' > "$A/labels.conf"
for q in "" best other anoth nobody alias; do
  [[ $q == alias ]] && ln -s "$A/a1" "$A/alias"
  mc_rc 2 "prune --delete '${q}' refuses" "$CU" mcp prune --delete ${q:+"$q"}
done
printf 'k-b=a1\n' > "$A/labels.conf"
mc_rc 2 "a query that is one home's key and another's label refuses" "$CU" mcp prune --delete a1
mc_ok "refusals wrote nothing" test "$(mc_sum "$A/a1/.claude.json")" = "$before"

mc_reset; sleep 300 & KIDS+=($!); live=$!
sh -c 'exit 0' & dead=$!; wait "$dead"
mkdir -p "$A/a1/sessions"; printf '{"pid":%s}\n' "$dead" > "$A/a1/sessions/old.json"
before=$(mc_sum "$A/a1/.claude.json")
printf '{"pid":%s}\n' "$live" > "$A/a1/sessions/live.json"
mc_rc 1 "a session file naming a live pid, no procStart, is busy" "$CU" mcp prune --delete a1
rm "$A/a1/sessions/live.json"; chmod 000 "$A/a1/sessions"
mc_rc 1 "an unlistable sessions dir is busy" "$CU" mcp prune --delete a1
chmod 700 "$A/a1/sessions"; mkdir -p "$XDG_CACHE_HOME/claude-usage/refresh.lock"; printf '%s' "$live" > "$XDG_CACHE_HOME/claude-usage/refresh.lock/pid"
mc_rc 1 "a running usage refresh is busy" "$CU" mcp prune --delete a1
mc_ok "busy: file byte-identical, lock left to its holder" eval 'test "$(mc_sum "$A/a1/.claude.json")" = "$before" && test "$(cat "$XDG_CACHE_HOME/claude-usage/refresh.lock/pid")" = "$live"'
rm -rf "$XDG_CACHE_HOME/claude-usage/refresh.lock"
mc_rc 0 "a dead session file does not block" "$CU" mcp prune --delete a1
mc_ok "the refresh lock is released after the write" test ! -e "$XDG_CACHE_HOME/claude-usage/refresh.lock"

mc_reset
mc_cfg "$HOME/.claude.json" '.mcpServers["beta-mcp"] = null'
mc_cfg "$A/a1/.claude.json" '.mcpServers["alpha-mcp"].url += "x"'
mc_cfg "$A/k-b/.claude.json" '.mcpServers["beta2"] = (.mcpServers["beta-mcp"] | .url |= sub("example/"; "EXAMPLE:443/") | .url |= rtrimstr("/"))'
mc_rc 1 "conflict and shadows" "$CU" mcp check
mc_ok "conflict, null not redundant, shadows by endpoint hold back the copy they hide" eval 'mc_has "a1       conflict: alpha-mcp" &&
  mc_has "a1       redundant: beta-mcp" && mc_has "main     conflict: beta-mcp" && mc_has "bee      redundant: alpha-mcp" &&
  mc_has "bee      shadows: beta2 (same endpoint as shared beta-mcp)"'
mc_rc 0 "prune --delete a1: the identical copy goes" "$CU" mcp prune --delete a1
mc_ok "the conflicting copy stays" eval 'mc_has "a1       removed: beta-mcp" && test "$("$REALJQ" -c ".mcpServers | keys" "$A/a1/.claude.json")" = "[\"alpha-mcp\"]"'
mc_rc 0 "prune --delete bee" "$CU" mcp prune --delete bee
mc_ok "a copy another user entry shadows stays" test "$("$REALJQ" -c ".mcpServers | keys" "$A/k-b/.claude.json")" = '["beta-mcp","beta2"]'
mc_cfg "$A/a1/.claude.json" '.mcpServers += {"beta3": (.mcpServers["beta-mcp"] | .url += "?p=o"), "beta4": (.mcpServers["beta-mcp"] | .url |= sub("://"; "://u@"))}'
mc_rc 0 "prune --delete a1 beside aliases that differ by query or userinfo" "$CU" mcp prune --delete a1
mc_ok "a query or userinfo makes another endpoint: both copies go" eval 'mc_has "a1       removed: alpha-mcp, beta-mcp" && test "$("$REALJQ" -c ".mcpServers | keys" "$A/a1/.claude.json")" = "[\"beta3\",\"beta4\"]"'

mc_reset; rm "$A/k-b/.claude.json"
mc_cfg "$HOME/.claude.json" '.mcpServers = {"own-mcp": {"type": "http", "url": ("https://own.example/" + $x)}}'
mc_cfg "$A/a1/.claude.json" '.mcpServers = {"own-mcp": {"type": "http", "url": "https://other.example/"}, "esc\u001b[31m": {}, "odd": {"command": "run", "args": "-x"}} | .projects = {"/p1": {"disabledMcpServers": ["alpha-mcp"]}, "/p2": {"disabledMcpServers": ["alpha-mcp", 7]}}'
mc_rc 0 "per-account servers and opt-outs are informational" "$CU" mcp check
mc_ok "a home without .claude.json reads as empty; only, differs, opt-outs" eval 'mc_has "only     own-mcp: main, a1" && mc_has "differs  own-mcp: main, a1" && mc_has "a1       opt-outs: alpha-mcp in 2 project(s)"'
mc_ok "a control character in a name never reaches the terminal" eval 'mc_has "only     esc?[31m: a1" && ! grep -q "$(printf "\033")" "$S/out"'

mc_reset; rm "$A/a1/skills/shared-mcp"; mkdir -p "$S/cand/.claude-plugin"; cp "$P/.claude-plugin/plugin.json" "$S/cand/.claude-plugin/"
"$REALJQ" --arg x "$MARK" '.mcpServers += {
  "e1": {"command": "run", "env": {"K": $x}}, "e2": {"command": "run", "env": {"K": "${K}"}},
  "h1": {"type": "http", "url": "https://h.example/", "headers": {"X": ("Bearer " + $x)}},
  "u1": {"type": "http", "url": ("https://h.example/?k=" + $x)}, "u2": {"type": "sse", "url": ("https://u:" + $x + "@h.example/")},
  "u3": {"type": "http", "url": "http://h.example/"}, "u4": {"type": "http", "url": "https://h.example/@org/mcp"},
  "u5": {"type": "ws", "url": "ws://127.0.0.1:8080/mcp"}, "u6": {"type": "http", "url": "http://127.evil.example/mcp"}}' "$P/.mcp.json" > "$S/cand/.mcp.json"
mc_rc 1 "candidate lint" "$CU" mcp check "$S/cand"
mc_ok "secret lines name server and field only" eval 'test "$(grep -c "^secret" "$S/out")" = 6 && mc_has "secret   u6: url scheme (https or wss)" && mc_has "secret   e1: env K" && mc_has "secret   h1: header X" && mc_has "secret   u1: url query" && mc_has "secret   u2: url userinfo" && mc_has "secret   u3: url scheme (https or wss)"'
mc_ok "candidate: no link lines, nothing leaked" eval '! grep -q "not linked" "$S/out" && mc_no_mark'

# Shared entries on one endpoint, every account holding identical copies: Claude Code loads only the first.
mc_reset; "$REALJQ" --arg x "$MARK" '.mcpServers += {"dup-a": {"type": "http", "url": ("http://127.0.0.1/dup/" + $x), "headersHelper": ("cat a" + $x)},
  "dup-b": {"type": "http", "url": ("http://127.0.0.1/dup/" + $x), "headersHelper": ("cat b" + $x)}, "dup-c": {"type": "sse", "url": ("HTTP://127.0.0.1:80/dup/" + $x + "/?#f")},
  "dup-d": {"command": "run-dup"}, "dup-e": {"command": "run-dup", "args": [], "env": {}}}' "$P/.mcp.json" > "$S/tmp.json" && mv "$S/tmp.json" "$P/.mcp.json"
for h in "$HOME/.claude.json" "$A/a1/.claude.json" "$A/k-b/.claude.json"; do mc_cfg "$h"; done; before=$(mc_sum "$A/a1/.claude.json")
mc_rc 2 "shared servers on one endpoint: check <dir> refuses" "$CU" mcp check "$P"
mc_ok "it names each group, prints nothing on stdout, leaks no value" eval 'grep -qF "dup-a, dup-b, dup-c" "$S/err" && grep -qF "dup-d, dup-e" "$S/err" && test ! -s "$S/out" && mc_no_mark'
mc_rc 2 "prune --delete refuses them too, under bash -x" bash -x "$CU" mcp prune --delete a1
mc_ok "no copy deleted, nothing on stdout or in the trace" eval 'test "$(mc_sum "$A/a1/.claude.json")" = "$before" && test ! -s "$S/out" && mc_no_mark'
mc_reset; dup='.mcpServers["dup-b"] = (.mcpServers["alpha-mcp"] | .headersHelper += "2")'
"$REALJQ" "$dup" "$P/.mcp.json" > "$S/validate.swap"; mc_cfg "$A/a1/.claude.json" "$dup"; before=$(mc_sum "$A/a1/.claude.json")
mc_rc 1 "a duplicate that joins the shared set after its check" "$CU" mcp prune --delete a1
mc_ok "the write sees it and deletes nothing" test "$(mc_sum "$A/a1/.claude.json")" = "$before"

mc_schema() {
  mc_reset; local label="$1" file="$2" edit="$3"
  "$REALJQ" --arg x "$MARK" "$edit" "$file" > "$S/tmp.json" && mv "$S/tmp.json" "$file"
  mc_rc 2 "$label" "$CU" mcp check
  mc_ok "$label: file named, nothing leaked" eval 'grep -qF "${file##*/}" "$S/err" && mc_no_mark'
}
mc_schema "manifest {}" "$P/.claude-plugin/plugin.json" '{}'
mc_schema "manifest with mcpServers" "$P/.claude-plugin/plugin.json" '.mcpServers = {"z": {"url": $x}}'
mc_schema "manifest named otherwise" "$P/.claude-plugin/plugin.json" '.name = $x'
mc_schema "manifest version 17" "$P/.claude-plugin/plugin.json" '.version = 17'
mc_schema "mcpServers a string" "$P/.mcp.json" '.mcpServers = $x'
mc_schema "an entry a string" "$P/.mcp.json" '.mcpServers["alpha-mcp"] = $x'
mc_schema "an unknown entry key" "$P/.mcp.json" '.mcpServers["alpha-mcp"].oauth = $x'
mc_schema "url a number" "$P/.mcp.json" '.mcpServers["alpha-mcp"].url = 17'
mc_schema "url without type" "$P/.mcp.json" '.mcpServers["alpha-mcp"] |= del(.type)'
mc_schema "command and url" "$P/.mcp.json" '.mcpServers["alpha-mcp"].command = $x'
mc_schema "stdio type false" "$P/.mcp.json" '.mcpServers["alpha-mcp"] = {"command": $x, "type": false}'
mc_schema "remote args" "$P/.mcp.json" '.mcpServers["alpha-mcp"].args = 17'
mc_schema "stdio headers" "$P/.mcp.json" '.mcpServers["alpha-mcp"] = {"command": "run", "headers": $x}'
mc_schema "a home's mcpServers not an object" "$A/a1/.claude.json" '.mcpServers = $x'
mc_reset; printf '{"a": "%s"} {}\n' "$MARK" > "$A/a1/.claude.json"
mc_rc 2 "a two-document config" "$CU" mcp check
printf '{"a": "%s"\n' "$MARK" > "$A/a1/.claude.json"
mc_rc 2 "a malformed config" "$CU" mcp check
mc_ok "malformed: path named, content not" eval 'grep -qF "$A/a1/.claude.json" "$S/err" && mc_no_mark'
rm "$A/a1/.claude.json"; ln -s "$S/gone" "$A/a1/.claude.json"
mc_rc 2 "a broken symlink config" "$CU" mcp check
mc_reset; rm "$M/skills/shared-mcp"
mc_rc 2 "no shared plugin" "$CU" mcp check
mc_ok "nothing on stdout" test ! -s "$S/out"

mc_reset; mv "$A/a1/.claude.json" "$S/real.json"; ln -s "$S/real.json" "$A/a1/.claude.json"; before=$(mc_sum "$S/real.json")
mc_rc 2 "a symlinked config is not rewritten" "$CU" mcp prune --delete a1
mc_ok "link and target intact" eval 'test -L "$A/a1/.claude.json" && test "$(mc_sum "$S/real.json")" = "$before"'
mc_reset; echo 1 > "$S/validate.rc"; before=$(mc_sum "$A/a1/.claude.json")
mc_rc 2 "the validator rejects the plugin" "$CU" mcp prune --delete a1
rm "$S/validate.rc"
mc_rc 2 "no claude CLI for --delete" env PATH="$S/nojq:$S/bin.jq" bash "$CU" mcp prune --delete a1
mc_ok "validator refusals wrote nothing" test "$(mc_sum "$A/a1/.claude.json")" = "$before"
mc_rc 1 "check needs no claude CLI" env PATH="$S/bin.jq:$S/nojq" bash "$CU" mcp check
mc_rc 1 "the listing needs no claude CLI" env PATH="$S/bin.jq:$S/nojq" bash "$CU" mcp prune
mc_rc 2 "no jq" env PATH="$S/nojq" bash "$CU" mcp check

mc_reset; : > "$S/jq.argv"
mc_rc 0 "prune --delete under bash -x" bash -x "$CU" mcp prune --delete a1
mc_ok "xtrace, output and jq argv hold no value" mc_no_mark

echo ""
if [ "$FAIL" = 0 ]; then echo "ALL SMOKE TESTS PASSED"; else echo "SMOKE FAILURES PRESENT"; exit 1; fi
