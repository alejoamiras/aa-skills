#!/bin/bash
# Reads lib/models.json, the one table of default models and efforts. Executed, never sourced; bash 3.2 syntax, for
# stock macOS.
#   models.sh <group>.<role>.<model|effort>   prints that default
# A caller runs it only when it has no explicit value, so a run that names its model never depends on the table. Any
# failure prints one ERROR: line on stderr and nothing on stdout, and exits 2, so no caller starts a CLI on a half-read
# default.
unset CDPATH
LC_ALL=C  # the key pattern's ranges are ASCII

mr_err() {
  echo "ERROR: $*" >&2
  exit 2
}

key_re='^[a-z][a-z0-9_]*\.[a-z][a-z0-9_]*\.(model|effort)$'
if [[ $# -eq 1 && $1 =~ $key_re ]]; then
  k=$1
else
  mr_err "usage: models.sh <group>.<role>.<model|effort>"
fi
if ! command -v jq > /dev/null 2>&1; then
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
try (
  if length != 1 then bad("holds \(length) JSON documents, not one") else .[0] end
  | if type == "object" and .version == 1 then . else bad("is not a version 1 table") end
  | ($k | split(".")) as $p
  | (try (.defaults | getpath($p)) catch null) as $v
  | if ($v | type) != "string" then bad("has no default \($k)")
    elif $p[2] == "model" then (if $v | model_ok then "=" + $v else bad("gives \($k) a value that is not a model name") end)
    elif (efforts | any(.[]; . == $v)) then "=" + $v
    else bad("gives \($k) a value that is not an effort (\(efforts | join(" ")))") end
) catch ("!" + (if type == "string" then . else "lib/models.json could not be read" end))
'
out=$(jq -r -s --arg k "$k" "$prog" "$f" 2> /dev/null) || mr_err "lib/models.json is not valid JSON"
case $out in
  =*) ;;
  '!'*) out=${out#!}; mr_err "${out%%$'\n'*}" ;;
  *) mr_err "lib/models.json gave nothing for $k" ;;
esac
[[ $out != *$'\n'* ]] || mr_err "lib/models.json gave more than one value for $k"
printf '%s\n' "${out#=}"
