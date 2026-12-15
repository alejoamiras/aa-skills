#!/bin/bash
# Reads lib/models.json, the one table of default models and efforts and of notes on what each model is good at, each
# with its source and a confidence (low, moderate, high). Executed, never sourced; bash 3.2 syntax, for stock macOS.
#   models.sh <group>.<role>.<model|effort>   prints that default
#   models.sh best <kind>                     prints the kind's best_for entries, one compact JSON object per line
# A caller runs it only when it has no explicit value, so a run that names its model never depends on the table. Any
# failure prints one ERROR: line on stderr and nothing on stdout, and exits 2, so no caller starts a CLI on a half-read
# default.
unset CDPATH
LC_ALL=C  # the key and kind patterns' ranges are ASCII

mr_err() {
  echo "ERROR: $*" >&2
  exit 2
}

key_re='^[a-z][a-z0-9_]*\.[a-z][a-z0-9_]*\.(model|effort)$'
kind_re='^[a-z0-9][a-z0-9-]*$'
if [[ $# -eq 1 && $1 =~ $key_re ]]; then
  mode=key k=$1
elif [[ $# -eq 2 && $1 == best && $2 =~ $kind_re ]]; then
  mode=best k=$2
else
  mr_err "usage: models.sh <group>.<role>.<model|effort> | models.sh best <kind>"
fi
if ! command -v jq > /dev/null 2>&1; then
  [[ $mode == key ]] || mr_err "jq is needed to read lib/models.json: install jq"
  mr_err "jq is needed to read the default $k from lib/models.json: install jq, or pass the model and effort explicitly"
fi

# Builtins only, so no tool on PATH decides where the table is.
case $0 in */*) d=${0%/*} d=${d:-/} ;; *) d=. ;; esac
d=$(cd -P -- "$d" 2> /dev/null && pwd -P) || mr_err "cannot resolve the dir of lib/models.sh"
[[ -O $d ]] || mr_err "lib/ is not owned by you, so lib/models.json is not read"
f="$d/models.json"
[[ -f $f && ! -L $f && -r $f && -O $f ]] || mr_err "lib/models.json is missing, a link, unreadable or not yours"

# One fixed program, values passed with --arg. Every refusal inside it becomes one "!" line; a value is one "=" line.
# -s reads every document in the file, so a second one is refused rather than silently read.
prog='
def bad(m): error("lib/models.json " + m);
def model_ok: type == "string" and test("\\A[a-z0-9][a-z0-9.-]*\\z");
def efforts: ["off", "minimal", "low", "medium", "high", "xhigh", "max"];
def entry_ok:
  if type != "object" then false
  else (.family as $x | ["claude", "codex", "gemini", "kimi"] | any(.[]; . == $x))
    and (.note | type == "string" and length > 0)
    and (.source | type == "string" and length > 0)
    and (.confidence as $c | ["low", "moderate", "high"] | any(.[]; . == $c))
    and (.as_of | type == "string" and test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}\\z"))
    and ((has("model") | not) or (.model | model_ok))
    and ((has("needs") | not) or (.needs | type == "string" and length > 0))
  end;
try (
  if length != 1 then bad("holds \(length) JSON documents, not one") else .[0] end
  | if type == "object" and .version == 1 then . else bad("is not a version 1 table") end
  | if $mode == "key" then
      ($k | split(".")) as $p
      | (try (.defaults | getpath($p)) catch null) as $v
      | if ($v | type) != "string" then bad("has no default \($k)")
        elif $p[2] == "model" then (if $v | model_ok then "=" + $v else bad("gives \($k) a value that is not a model name") end)
        elif (efforts | any(.[]; . == $v)) then "=" + $v
        else bad("gives \($k) a value that is not an effort (\(efforts | join(" ")))") end
    else
      (.best_for // {}) as $b
      | if ($b | type) != "object" then bad("has a best_for that is not an object")
        elif ($b | has($k) | not) then bad("has no best_for kind \($k); the kinds are: \([$b | keys_unsorted[] | select(test("\\A[a-z0-9][a-z0-9-]*\\z"))] | join(", "))")
        elif ($b[$k] | type) != "array" or ($b[$k] | length) == 0 then bad("has no entries for best_for kind \($k)")
        # collected before any is emitted: one malformed entry refuses the whole kind, never a partial list
        else [$b[$k][] | if entry_ok then "=" + tojson else bad("has a malformed best_for entry under \($k)") end] | .[] end
    end
) catch ("!" + (if type == "string" then . else "lib/models.json could not be read" end))
'
out=$(jq -r -s --arg mode "$mode" --arg k "$k" "$prog" "$f" 2> /dev/null) || mr_err "lib/models.json is not valid JSON"
case $out in
  =*) ;;
  '!'*) out=${out#!}; mr_err "${out%%$'\n'*}" ;;
  *) mr_err "lib/models.json gave nothing for $k" ;;
esac
if [[ $mode == key ]]; then
  [[ $out != *$'\n'* ]] || mr_err "lib/models.json gave more than one value for $k"
  printf '%s\n' "${out#=}"
else
  out=${out//$'\n'=/$'\n'}
  printf '%s\n' "${out#=}"
fi
