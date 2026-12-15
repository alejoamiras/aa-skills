#!/usr/bin/env bash
# Smoke for lib/models.sh against copies of lib/: every way the table, its place or the call can be wrong is one ERROR:
# line, exit 2 and nothing on stdout; a good table prints its value and its best_for entries. Bash 3.2 and the BSD
# userland too (consult.yml runs it under checks/stock-macos.sh).
set -uo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd -P)
T=$(mktemp -d "${TMPDIR:-/tmp}/smoke-models.XXXXXX") || exit 1
T=$(cd -P "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT
FAIL=0
sm_t() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
# sm_lib <name> [jq filter]: a copy of lib/'s reader at $T/<name>/lib, its table rewritten by the filter when one is given
sm_lib() {
  mkdir -p "$T/$1/lib" && cp "$HERE/lib/models.sh" "$T/$1/lib/" || return 1
  if [ -n "${2:-}" ]; then jq "$2" "$HERE/lib/models.json" > "$T/$1/lib/models.json"; else cp "$HERE/lib/models.json" "$T/$1/lib/"; fi
}
# sm_refused <dir> <stderr substring> <args…>: exit 2, nothing on stdout, exactly one stderr line, an ERROR: naming that
sm_refused() {
  local d=$1 want=$2 rc=0
  shift 2
  "$d/lib/models.sh" "$@" > "$T/out" 2> "$T/err" || rc=$?
  [ "$rc" = 2 ] && [ ! -s "$T/out" ] && [ "$(wc -l < "$T/err" | tr -d ' ')" = 1 ] && grep -q '^ERROR: ' "$T/err" &&
    grep -qF -- "$want" "$T/err"
}

# --- a good table
sm_lib good
sm_t "a default prints its one value" sh -c '[ "$("$0"/lib/models.sh codex.consult.model)" = "$(jq -r .defaults.codex.consult.model "$0"/lib/models.json)" ]' "$T/good"
sm_t "run as bash models.sh from inside lib/, it finds its table" sh -c 'cd "$0/lib" && [ "$(bash models.sh codex.consult.model)" = "$(jq -r .defaults.codex.consult.model models.json)" ]' "$T/good"
mkdir -p "$T/onlyjq" && ln -s "$(command -v jq)" "$T/onlyjq/jq"
sm_t "best needs jq and nothing else on PATH" sh -c '[ "$(PATH="$1" "$0"/lib/models.sh best research)" = "$(jq -c ".best_for.research[]" "$0"/lib/models.json)" ]' "$T/good" "$T/onlyjq"
"$T/good/lib/models.sh" best implement > "$T/best" 2> "$T/err"
sm_objects() { # <file> <n>: n lines, each one JSON object with a family
  [ "$(wc -l < "$1" | tr -d ' ')" = "$2" ] && jq -e -n --argjson n "$2" '[inputs] | length == $n and all(.[]; type == "object" and (.family | type == "string"))' "$1" > /dev/null &&
    ! grep -qv '^{.*}$' "$1"
}
sm_t "best implement writes nothing on stderr" sh -c '[ ! -s "$0" ]' "$T/err"
sm_t "best implement prints its compact JSON objects, one per line" sm_objects "$T/best" "$(jq '.best_for.implement | length' "$T/good/lib/models.json")"
sm_t "an unknown kind names the kinds there are" sm_refused "$T/good" "the kinds are: implement, review, research" best nope
sm_t "a key not shaped group.role.field is a usage error" sm_refused "$T/good" "usage: models.sh" codex.consult
sm_t "a key the table lacks is refused" sm_refused "$T/good" "has no default kimi.consult.model" kimi.consult.model

# --- a broken table
sm_lib missing && rm "$T/missing/lib/models.json"
sm_t "a missing table" sm_refused "$T/missing" "lib/models.json is missing" codex.consult.model
sm_lib invalid && printf '{\n' > "$T/invalid/lib/models.json"
sm_t "invalid JSON" sm_refused "$T/invalid" "is not valid JSON" codex.consult.model
sm_lib two && cat "$HERE/lib/models.json" "$HERE/lib/models.json" > "$T/two/lib/models.json"
sm_t "two JSON documents" sm_refused "$T/two" "holds 2 JSON documents, not one" codex.consult.model
sm_lib v2 '.version = 2'
sm_t "version 2" sm_refused "$T/v2" "is not a version 1 table" codex.consult.model
sm_lib null '.defaults.codex.consult.model = null'
sm_t "a null leaf" sm_refused "$T/null" "has no default codex.consult.model" codex.consult.model
sm_lib num '.defaults.codex.consult.model = 5'
sm_t "a number where a model goes" sm_refused "$T/num" "has no default codex.consult.model" codex.consult.model
sm_lib flat '.defaults.codex = "x"'
sm_t "a string where a group goes" sm_refused "$T/flat" "has no default codex.consult.model" codex.consult.model
sm_lib nl '.defaults.codex.consult.model = "gpt-6.2-astra\nrm"'
sm_t "a model with a newline" sm_refused "$T/nl" "is not a model name" codex.consult.model
sm_lib eff '.defaults.codex.consult.effort = "ultra"'
sm_t "an effort outside the list" sm_refused "$T/eff" "is not an effort" codex.consult.effort
sm_lib entry '.best_for.research[0].family = "gpt"'
sm_t "a malformed best_for entry" sm_refused "$T/entry" "malformed best_for entry under research" best research
sm_lib nosrc 'del(.best_for.research[0].source)'
sm_t "an entry without a source" sm_refused "$T/nosrc" "malformed best_for entry under research" best research
sm_lib conf '.best_for.research[0].confidence = "certain"'
sm_t "a confidence outside low, moderate, high" sm_refused "$T/conf" "malformed best_for entry under research" best research
sm_lib empty '.best_for.research = []'
sm_lib nul '.best_for["x\u0000y"] = []'
sm_t "a kind name that breaks the kind pattern stays out of the list, which stays one line" sm_refused "$T/nul" "the kinds are: implement, review, research, video-edit, motion-video, 3d" best nope
sm_t "a kind with no entries" sm_refused "$T/empty" "no entries for best_for kind research" best research

# --- the table's place
sm_lib link && mv "$T/link/lib/models.json" "$T/link/real.json" && ln -s "$T/link/real.json" "$T/link/lib/models.json"
sm_t "a linked table" sm_refused "$T/link" "a link" codex.consult.model
sm_lib dir && rm "$T/dir/lib/models.json" && mkdir "$T/dir/lib/models.json"
sm_t "a directory where the table goes" sm_refused "$T/dir" "lib/models.json is missing" codex.consult.model
mkdir -p "$T/nojq"
sm_t "no jq on PATH names the fix" sh -c 'PATH="$1" "$0/lib/models.sh" codex.consult.effort > "$2/out" 2> "$2/err"; [ $? = 2 ] && [ ! -s "$2/out" ] &&
  [ "$(cat "$2/err")" = "ERROR: jq is needed to read the default codex.consult.effort from lib/models.json: install jq, or pass the model and effort explicitly" ]' \
  "$T/good" "$T/nojq" "$T"

[ "$FAIL" = 0 ] && echo "smoke-models: ok"
exit "$FAIL"
