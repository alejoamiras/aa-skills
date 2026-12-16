# shellcheck shell=bash disable=SC2016,SC2034 # literal $… in sh -c bodies; what it sets is read by the smokes
# The consult smokes' fixture (smoke-consult.sh, smoke-consult-worker.sh), sourced first: the consult scripts run
# through a skills dir linked the way install.sh links it, under env -i with a temp HOME, TMPDIR and XDG_STATE_HOME.
# Consult dirs land under the fixture HOME's .cache/consult, never in TMPDIR. PATH holds stub codex, claude and kimi
# beside the named system tools alone: no caller variable, real CLI, codex-usage or claude-usage is reachable, so no
# login or account is.
set -uo pipefail
unset CDPATH
export LC_ALL=C

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
S="$(mktemp -d)" && S="$(cd "$S" && pwd -P)" || { echo "FAIL  fixture setup: a temp dir"; exit 1; }
trap '[ -n "${KEEP:-}" ] && echo "kept $S" || rm -rf "$S"' EXIT
SK="$S/home/.claude/skills"
P="$S/prompt.md"
U=0c0dec00-0000-4000-8000-0000000000ff
FAIL=0
ENV_BIN=$(command -v env) || { echo "FAIL  fixture setup: env is not on PATH"; exit 1; }

cs_t() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
cs_key() { sed -n "s/^$1=//p" "$2" | tail -n 1; }
# git stops at the fixture and reads no system config, so a fixture made inside some checkout never reaches it.
cs_call() {
  "$ENV_BIN" -i HOME="$S/home" PATH="$S/bin" TMPDIR="$S/tmp" XDG_STATE_HOME="$S/state" GIT_CEILING_DIRECTORIES="$S" GIT_CONFIG_NOSYSTEM=1 \
    LC_ALL=C "$@"
}
cs_mode() { printf '%s' "$2" > "$S/mode/$1"; }
cs_files() { [ "$(ls "$1" | tr '\n' ' ')" = "$2 " ]; }
CR="$S/home/.cache/consult"
cs_dirs() { ls "$CR" 2> /dev/null | wc -l; }
# cs_placed <stdout> <key> <call>: silent when the dir the trailer's <key> names is a real dir directly under the fixture's
# consult root, where every script must put it on every platform; otherwise a FAIL line naming <call>.
cs_placed() {
  local d
  d=$(cs_key "$2" "$1")
  [[ $d == "$CR/"?* && ${d%/*} == "$CR" && $(cd "$d" 2> /dev/null && pwd -P) == "$d" ]] && return 0
  echo "FAIL  $3: its trailer's dir '$d' is not one under the fixture's consult root"; FAIL=1; return 1
}
# cs_turn <stdout> <exit> <keys> <dir> <id> <response> <log> <answer>: exit 0, stdout ending in exactly those keys in that
# order, the dir a directory, and the id, response and log as given, the response holding the answer.
cs_turn() {
  local keys
  read -r -a keys <<< "$3"
  [ "$2" -eq 0 ] && [ "$(tail -n "${#keys[@]}" "$1" | sed 's/=.*//' | tr '\n' ' ')" = "$3 " ] && [ -d "$4" ] &&
    [ "$(cs_key "${3%% *}" "$1")" = "$4" ] && [ "$(cs_key SESSION_ID "$1")" = "$5" ] &&
    [ "$(cs_key RESPONSE_FILE "$1")" = "$4/$6" ] && [ "$(cs_key LOG_FILE "$1")" = "$4/$7" ] && grep -qx "$8" "$4/$6"
}

# claude is reached through a link to a link, as a roster account's skill link is.
{ mkdir -p "$S/bin" "$S/calls" "$S/mode" "$SK" "$S/home/.agents/skills" "$S/tmp" "$S/state" "$S/plain" "$S/repo" "$S/out" &&
  ln -s "$ROOT/skills/codex" "$SK/codex" && ln -s "$ROOT/skills/kimi" "$SK/kimi" &&
  ln -s "$ROOT/skills/claude" "$S/home/.agents/skills/claude" && ln -s "$S/home/.agents/skills/claude" "$SK/claude" &&
  printf png > "$S/ref.png" && printf 'Review this.\nSecond line.\n' > "$P" && { printf "You are a subagent. Don't run memo.\n\n"; cat "$P"; } > "$S/sent.md"; } ||
  { echo "FAIL  fixture setup: dirs, skill links and the prompt"; exit 1; }
for c in bash cat head tail grep tr sort wc mktemp mkdir cp find awk diff git jq basename dirname ls rm touch readlink; do
  p=$(command -v "$c") && [[ $p == /* ]] && ln -s "$p" "$S/bin/$c" || { echo "FAIL  fixture setup: $c is not on PATH"; exit 1; }
done
# Optional: run-claude.sh falls back to /proc on Linux, and stock macOS has it.
p=$(command -v uuidgen) && ln -s "$p" "$S/bin/uuidgen"

# Each stub finds the fixture from its own path, since env -i leaves it nothing else.
cat > "$S/bin/codex" << 'STUB' || { echo "FAIL  fixture setup: the codex stub"; exit 1; }
#!/usr/bin/env bash
s="${BASH_SOURCE[0]%/bin/*}"
v=$(cat "$s/mode/codex-version" 2> /dev/null)
[[ $1 == --version ]] && { echo "${v:-0.169.0}" >> "$s/calls/codex.version"; echo "codex-cli ${v:-0.169.0}"; exit 0; }
printf '%s\n' "$@" > "$s/calls/codex.argv"
ir=no
for a in "$@"; do [[ $a == --ignore-rules ]] && ir=yes; done
sub=$2
[[ $2 == -C ]] && sub=$4
printf '%s %s\n' "$ir" "$sub" >> "$s/calls/codex.calls"
pwd -P > "$s/calls/codex.cwd"
export -p > "$s/calls/codex.env"
cat > "$s/calls/codex.stdin"
sid=0c0dec00-0000-4000-8000-000000000001 out="" prev=""
for a in "$@"; do
  case $prev in resume) sid=$a ;; -o) out=$a ;; esac
  prev=$a
done
m=$(cat "$s/mode/codex" 2> /dev/null)
[[ $m == silent ]] && exit 0
# image: a diagnostic first, as the real CLI's stderr can be; image_gen saves three images outside the out dir, and the
# reply names them (mode/codex-reply, else the first); mode/codex-noid drops the id event, mode/codex-exit sets the exit.
[[ $m == image ]] && echo "2026-12-16T00:00:00Z WARN codex_core: a diagnostic before the first event" >&2
[[ -e $s/mode/codex-noid ]] || printf '{"type":"thread.started","thread_id":"%s"}\n' "$sid"
[[ $m == fail ]] && exit 1
[[ $m == unsupported ]] && { echo '{"type":"error","message":"The model is not supported when using Codex with a ChatGPT account."}'; exit 1; }
if [[ $m == image ]]; then
  g=${CODEX_HOME:-$HOME/.codex}/generated_images/$sid
  mkdir -p "$g" && for n in 1 2 3; do printf 'png %s' "$n" > "$g/exec-$n.png"; done
  if [[ -f $s/mode/codex-reply ]]; then cat "$s/mode/codex-reply" > "$out"; else echo IMAGE=exec-1.png AS=image-1.png > "$out"; fi
  exit "$(cat "$s/mode/codex-exit" 2> /dev/null || echo 0)"
fi
echo "codex answer" > "$out"
STUB
cat > "$S/bin/claude" << 'STUB' || { echo "FAIL  fixture setup: the claude stub"; exit 1; }
#!/usr/bin/env bash
s="${BASH_SOURCE[0]%/bin/*}"
printf '%s\n' "$@" > "$s/calls/claude.argv"
export -p > "$s/calls/claude.env"
printf '%s' "${CLAUDE_CODE_EFFORT_LEVEL-unset}" > "$s/calls/claude.effort"
cat > "$s/calls/claude.stdin"
sid="" prev=""
for a in "$@"; do
  [[ $prev == --session-id || $prev == --resume ]] && sid=$a
  prev=$a
done
err=false
[[ $(cat "$s/mode/claude" 2> /dev/null) == error ]] && err=true
printf '{"type":"result","session_id":"%s","result":"claude answer","is_error":%s}\n' "$sid" "$err"
STUB
cat > "$S/bin/kimi" << 'STUB' || { echo "FAIL  fixture setup: the kimi stub"; exit 1; }
#!/usr/bin/env bash
s="${BASH_SOURCE[0]%/bin/*}"
pwd -P > "$s/calls/kimi.pwd"
export -p > "$s/calls/kimi.env"
: > "$s/calls/kimi.argv"
printf '%s' "${KIMI_MODEL_THINKING_EFFORT-unset}" > "$s/calls/kimi.effort"
sid=session_0c0dec01 prev=""
for a in "$@"; do
  case $a in --prompt=*) printf '%s\n' "${a#--prompt=}" > "$s/calls/kimi.prompt" ;; *) printf '%s\n' "$a" >> "$s/calls/kimi.argv" ;; esac
  [[ $prev == --session ]] && sid=$a
  prev=$a
done
echo "kimi answer"
echo "To resume this session: kimi -r $sid" >&2
case $(cat "$s/mode/kimi" 2> /dev/null) in write) echo x > stray.txt ;; blocked) exit 3 ;; esac
exit 0
STUB
{ chmod 755 "$S/bin/codex" "$S/bin/claude" "$S/bin/kimi" && cs_call git init -q "$S/repo"; } ||
  { echo "FAIL  fixture setup: the stubs and the kimi repo"; exit 1; }
