#!/usr/bin/env bash
# Smoke test for lib/director.sh: fake Claude Code and Codex directors (python3 copies named after each CLI, started
# detached so the session running this test lends none of its own rung), each running a probe that sources the lib.
# Off Linux only the macOS contract is checked: no director is found, rungs read 0, and director_skips_checks reads
# CLAUDE_PID's argv.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
S="$(cd "$(mktemp -d)" && pwd -P)"
FAIL=0
DRS_PIDS=()
drs_cleanup() {
  local p
  for p in ${DRS_PIDS[@]+"${DRS_PIDS[@]}"}; do kill "${p}" 2> /dev/null; done
  rm -rf "${S}"
}
trap drs_cleanup EXIT
drs_t() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
unset AGENT_WRITER AGENT_CONSULT GEMINI_WORKER CREW_WORKER CODEX_SANDBOX_NETWORK_DISABLED CODEX_SANDBOX

cat > "${S}/probe.sh" << EOF
. "${ROOT}/lib/director.sh"
if director_find; then echo "kind=\${DIRECTOR_KIND} rank=\${DIRECTOR_RANK} above=\${DIRECTOR_ABOVE} pid=\${DIRECTOR_PID}"
else echo "none: \${DIRECTOR_WHY}"; fi
director_is_worker && echo "worker=\${DIRECTOR_MARK}"
director_sandboxed && echo "sandboxed=\${DIRECTOR_MARK}"
exit 0
EOF

cat > "${S}/rule.sh" << EOF
. "${ROOT}/lib/director.sh"
case \$1 in
  start) director_may_start "\$2" && echo pass || echo "refused: \${DIRECTOR_WHY}" ;;
  steer) director_may_steer && echo pass || echo "refused: \${DIRECTOR_WHY}" ;;
  grant) director_may_grant "\$2" \${3:+"\$3"} && echo "grant=\${DIRECTOR_GRANT}" || echo "refused: \${DIRECTOR_WHY}" ;;
esac
EOF

# shellcheck source=../lib/director.sh
. "${ROOT}/lib/director.sh"
# director_home: $1 the marker, $2 HOME; prints the HOME it leaves, or the refusal.
drs_home() { (export GEMINI_WORKER=$1 HOME=$2; if director_home; then echo "${HOME}"; else echo "refused: ${DIRECTOR_WHY}"; fi); }
drs_t "home: under a Gemini worker, a subscription home with trailing slashes gives the home above it" \
  test "$(drs_home 1 /h/u/.gemini-accounts/sub//)" = /h/u
drs_t "home: without the marker, or with another HOME, it stays" \
  test "$(drs_home "" /h/u/.gemini-accounts/sub)|$(drs_home 1 /h/u/.gemini-accounts/subx)" = "/h/u/.gemini-accounts/sub|/h/u/.gemini-accounts/subx"
drs_t "home: a subscription home with nothing above it is refused" \
  test "$(drs_home 1 /.gemini-accounts/sub)" = "refused: HOME is a Gemini subscription home with nothing above it: /.gemini-accounts/sub"
if [[ ! -r /proc/$$/stat ]]; then
  drs_offlinux() { ! director_find && [[ ${DIRECTOR_WHY} == *Linux* ]]; }
  drs_t "off Linux: no director, and the reason names Linux" drs_offlinux
  drs_t "off Linux: the rung reads 0" test "$(director_rank)" = 0
  drs_t "off Linux: a worker marker in this environment counts" env CREW_WORKER=1 bash -c '. "$0"; director_is_worker' "${ROOT}/lib/director.sh"
  python3 -c 'import time; time.sleep(60)' --dangerously-skip-permissions &
  DRS_PIDS+=("$!")
  sleep 1
  drs_t "off Linux: director_skips_checks reads CLAUDE_PID's argv" env CLAUDE_PID="${DRS_PIDS[0]}" bash -c '. "$0"; director_skips_checks' "${ROOT}/lib/director.sh"
  drs_t "off Linux: ...and refuses without the flag" env CLAUDE_PID=$$ bash -c '. "$0"; ! director_skips_checks' "${ROOT}/lib/director.sh"
  drs_t "off Linux: a worker starts nothing and steers nothing" env CREW_WORKER=1 AGENT_MAY_START=all bash -c \
    '. "$0"; ! director_may_start crew && ! director_may_steer' "${ROOT}/lib/director.sh"
  drs_t "off Linux: ...while a non-worker passes" bash -c '. "$0"; director_may_start crew && director_may_steer' "${ROOT}/lib/director.sh"
  exit "${FAIL}"
fi

command -v python3 > /dev/null || { echo "skip  python3 not installed (fake directors)"; exit 0; }
command -v setsid > /dev/null || { echo "skip  setsid not installed"; exit 0; }
FD_DIR="${S}/fd"
# shellcheck source=fixtures/fake-director.sh
. "${ROOT}/tests/fixtures/fake-director.sh"
fd_init || { echo "FAIL  fake directors could not be made"; exit 1; }

# drs_case <label> <expected line> <fd_run args...>: the command exits 0 and the probe's first line, its pid left out,
# equals the expected one. A director names its pid: the fake's own when it is of the fake's kind, another otherwise.
drs_case() {
  local label=$1 want=$2 got rc pid same k ok=1
  shift 2
  fd_run "$@"
  rc=$?
  got=$(sed -n 1p "${S}/r.out")
  pid=$(sed -n 's/^kind=\([a-z]*\) .* pid=\([0-9]*\)$/\1 \2/p' <<< "${got}")
  ((rc == 0)) && [[ ${got% pid=*} == "${want}" ]] || ok=0
  # Of the fake's own kind exactly when it is the fake itself.
  if [[ ${want} == kind=* ]]; then
    [[ -n ${pid} ]] || ok=0
    k=${1%fd}
    [[ ${pid% *} == "${k%bg}" ]] && same=1 || same=0
    [[ ${pid#* } == "$(cat "${S}/r.pid")" ]] && ((same)) || { ((!same)) && [[ ${pid#* } != "$(cat "${S}/r.pid")" ]]; } || ok=0
  fi
  if ((ok)); then
    echo "ok    ${label}"
  else
    echo "FAIL  ${label} (exit ${rc}, got: ${got}, fake: $(cat "${S}/r.pid" 2> /dev/null))"
    FAIL=1
  fi
}
P=(bash "${S}/probe.sh")

# The test shell is no ancestor of a fake's, so this session's own rung never reaches a case.
drs_detached() {
  local p=$1 n
  for ((n = 0; n < 128 && p > 1; n++)); do
    ((p != $$)) && director_stat "${p}" || return 1
    p=${DS_PPID}
  done
}
FD_LINGER=1 fd_run claude "${S}/live" --dangerously-skip-permissions -- true
DRS_PIDS+=("$(cat "${S}/live.pid")")
drs_t "a fake director is detached from the test shell" drs_detached "${DRS_PIDS[0]}"
drs_case "no harness above: none, with a reason" "none: no Claude Code or Codex session above this command" plain "${S}/r" -- "${P[@]}"

drs_case "claude, no flag: rung 0" "kind=claude rank=0 above=3" claude "${S}/r" -- "${P[@]}"
drs_case "claude acceptEdits: rung 1" "kind=claude rank=1 above=3" claude "${S}/r" --permission-mode acceptEdits -- "${P[@]}"
drs_case "claude --permission-mode=auto: rung 2" "kind=claude rank=2 above=3" claude "${S}/r" --permission-mode=auto -- "${P[@]}"
drs_case "claude without permission checks: rung 3" "kind=claude rank=3 above=3" claude "${S}/r" --dangerously-skip-permissions -- "${P[@]}"
# agy as the Gemini engine starts it: exec'd from a descriptor (its comm a number, only its executable says agy), marked.
AGY=(bash -c 'exec 9< "$0" && exec /proc/self/fd/9 "$@"' "${FD_DIR}/agy" -c "${FD_CODE}")
GEMINI_WORKER=1 fd_run agyfd "${S}/hm" -- env -u GEMINI_WORKER HOME=/h/u/.gemini-accounts/sub bash -c \
  '. "$0" && director_home && printf "%s" "${HOME}"' "${ROOT}/lib/director.sh"
drs_t "home: a command that cleared GEMINI_WORKER below a Gemini worker's agy still gets the home above" test "$(cat "${S}/hm.out")" = /h/u
GEMINI_WORKER=1 drs_case "agy from a descriptor, without permission checks: rung 3" "kind=agy rank=3 above=3" agyfd "${S}/r" --dangerously-skip-permissions -- "${P[@]}"
GEMINI_WORKER=1 drs_case "agy without the flag: rung 0" "kind=agy rank=0 above=3" agyfd "${S}/r" -- "${P[@]}"
GEMINI_WORKER=1 drs_case "agy with the flag only as an option's value: rung 0" "kind=agy rank=0 above=3" agyfd "${S}/r" --model --dangerously-skip-permissions -- "${P[@]}"
GEMINI_WORKER=1 drs_case "agy with the flag as --conversation's value: rung 0" "kind=agy rank=0 above=3" agyfd "${S}/r" --conversation --dangerously-skip-permissions -- "${P[@]}"
GEMINI_WORKER=1 drs_case "agy with --permission-mode beside the flag: rung 0" "kind=agy rank=0 above=3" agyfd "${S}/r" --dangerously-skip-permissions --permission-mode acceptEdits -- "${P[@]}"
GEMINI_WORKER=1 drs_case "agy with --permission-mode bypassPermissions alone: rung 0" "kind=agy rank=0 above=3" agyfd "${S}/r" --permission-mode bypassPermissions -- "${P[@]}"
GEMINI_WORKER=1 drs_case "agy without checks below a gated claude proves only rung 0" "kind=agy rank=0 above=0" claude "${S}/r" -- "${AGY[@]}" --dangerously-skip-permissions -- "${P[@]}"
drs_case "an agy started by name is no harness" "none: no Claude Code or Codex session above this command" agy "${S}/r" --dangerously-skip-permissions -- "${P[@]}"
drs_case "a numeric comm whose executable is not agy is no harness" "none: no Claude Code or Codex session above this command" plainfd "${S}/r" --dangerously-skip-permissions -- "${P[@]}"
# Claude Code starts a spare with --bg-spare <socket> and hands it a session over that socket: its argv proves rung 0.
drs_case "a background session, its comm the version and its argv[0] its title: rung 0" "kind=claude rank=0 above=3" claudebg "${S}/r" --bg-spare "${S}/c.sock" -- "${P[@]}"
# Below its pty host, of the same form: the session is the director; its synthetic skip flag makes the pty host's rung
# bound observable.
BG=(bash -c 'exec -a "claude bg-$1" "$0" "${@:2}"' "${FD_DIR}/v/claude/versions/2.1.999")
fd_run plain "${S}/r" -- "${BG[@]}" pty-host -c "${FD_CODE}" --bg-pty-host "${S}/c.sock" 200 50 -- \
  "${BG[@]}" spare -c "${FD_CODE}" --dangerously-skip-permissions -- bash -c \
  '. "$0"; director_find && [[ ${DIRECTOR_PID} == "${PPID}" ]] && echo "kind=${DIRECTOR_KIND} rank=${DIRECTOR_RANK} above=${DIRECTOR_ABOVE}"; exit $?' \
  "${ROOT}/lib/director.sh"
drs_t "a background session below its pty host is the director, bound by the pty host's rung" test "$(cat "${S}/r.out")" = "kind=claude rank=0 above=0"
fd_run plainbg "${S}/r" --dangerously-skip-permissions -- "${P[@]}"
drs_t "a title claude bg-spare on another executable fails the walk" \
  test "$(sed -n 1p "${S}/r.out")" = "none: ancestor $(cat "${S}/r.pid") is named claude, but its executable is not that CLI's"
mkdir -p "${S}/lnk" && ln -s "$(command -v python3)" "${S}/lnk/agy"
drs_case "a symlink named agy to an interpreter, exec'd from a descriptor, is no harness" "none: no Claude Code or Codex session above this command" plain "${S}/r" -- \
  bash -c 'exec 9< "$0" && exec /proc/self/fd/9 "$@"' "${S}/lnk/agy" -c "${FD_CODE}" --dangerously-skip-permissions -- "${P[@]}"
drs_case "claude plan beats the skip flag: rung -1" "kind=claude rank=-1 above=3" claude "${S}/r" --permission-mode plan --dangerously-skip-permissions -- "${P[@]}"
drs_case "claude: a value that looks like the flag is a value" "kind=claude rank=0 above=3" claude "${S}/r" --model --dangerously-skip-permissions -- "${P[@]}"
drs_case "claude: a value of an option --help omits is a value" "kind=claude rank=0 above=3" claude "${S}/r" \
  --append-subagent-system-prompt --permission-mode=bypassPermissions -- "${P[@]}"
drs_case "claude: -pn takes the next argument as the name" "kind=claude rank=0 above=3" claude "${S}/r" -pn --dangerously-skip-permissions -- "${P[@]}"
drs_case "claude: -np names the session p" "kind=claude rank=3 above=3" claude "${S}/r" -np --dangerously-skip-permissions -- "${P[@]}"
drs_case "claude: a token after -- is not a flag" "kind=claude rank=0 above=3" claude "${S}/r" -- "${P[@]}" --dangerously-skip-permissions

drs_case "codex, no flag: rung 0" "kind=codex rank=0 above=3" codex "${S}/r" -- "${P[@]}"
drs_case "codex workspace-write with approval never: rung 1" "kind=codex rank=1 above=3" codex "${S}/r" -s workspace-write -c approval_policy=never -- "${P[@]}"
drs_case "codex workspace-write alone: rung 0" "kind=codex rank=0 above=3" codex "${S}/r" -s workspace-write -- "${P[@]}"
drs_case "codex --approve-for-me: rung 2" "kind=codex rank=2 above=3" codex "${S}/r" exec --approve-for-me -- "${P[@]}"
drs_case "codex bypass: rung 3" "kind=codex rank=3 above=3" codex "${S}/r" exec --dangerously-bypass-approvals-and-sandbox -- "${P[@]}"
drs_case "codex TUI danger-full-access with -a never: rung 3" "kind=codex rank=3 above=3" codex "${S}/r" -s danger-full-access -a never -- "${P[@]}"
drs_case "codex: -a before exec does not reach exec" "kind=codex rank=0 above=3" codex "${S}/r" -s danger-full-access -a never exec -- "${P[@]}"
drs_case "codex --sandbox=read-only: rung -1" "kind=codex rank=-1 above=3" codex "${S}/r" --sandbox=read-only --approve-for-me -- "${P[@]}"
drs_case "codex attached -sread-only: rung -1" "kind=codex rank=-1 above=3" codex "${S}/r" exec -sread-only -- "${P[@]}"
drs_case "codex -c sandbox_mode=\"read-only\": rung -1" "kind=codex rank=-1 above=3" codex "${S}/r" exec -c 'sandbox_mode="read-only"' -- "${P[@]}"
drs_case "codex: a -C value that looks like the flag is a value" "kind=codex rank=0 above=3" codex "${S}/r" exec -C --dangerously-bypass-approvals-and-sandbox -- "${P[@]}"
drs_case "codex: a profile's name that looks like the flag is a value" "kind=codex rank=0 above=3" codex "${S}/r" exec -p --dangerously-bypass-approvals-and-sandbox -- "${P[@]}"
drs_case "codex -s= and -a= values: rung 3" "kind=codex rank=3 above=3" codex "${S}/r" -s=danger-full-access -a=never -- "${P[@]}"
drs_case "codex -c with spaces around =: rung 1" "kind=codex rank=1 above=3" codex "${S}/r" -c 'sandbox_mode = "workspace-write"' -c 'approval_policy = "never"' -- "${P[@]}"
drs_case "codex -c: unmatched quotes are no known value" "kind=codex rank=-1 above=3" codex "${S}/r" -c "sandbox_mode=\"workspace-write'" -c approval_policy=never -- "${P[@]}"
drs_case "codex: a dotted approval_policy key replaces never with a table" "kind=codex rank=0 above=3" codex "${S}/r" -s danger-full-access -c approval_policy=never \
  -c 'approval_policy.granular={sandbox_approval=true,rules=true,mcp_elicitations=true}' -- "${P[@]}"
drs_case "codex: the bypass flag beside an approval other than never does not prove 3" "kind=codex rank=0 above=3" codex "${S}/r" --dangerously-bypass-approvals-and-sandbox -a on-request -- "${P[@]}"
drs_case "codex: exec's own sandbox replaces a root bypass" "kind=codex rank=1 above=3" codex "${S}/r" --dangerously-bypass-approvals-and-sandbox exec -s workspace-write -c approval_policy=never -- "${P[@]}"
drs_case "codex: of two sandbox values the tighter counts" "kind=codex rank=-1 above=3" codex "${S}/r" -s read-only -c sandbox_mode=danger-full-access -a never -- "${P[@]}"
drs_case "claude: a mode beside the skip flag is taken" "kind=claude rank=1 above=3" claude "${S}/r" --dangerously-skip-permissions --permission-mode acceptEdits -- "${P[@]}"
drs_case "codex: a root bypass reaches exec when exec sets nothing" "kind=codex rank=3 above=3" codex "${S}/r" --dangerously-bypass-approvals-and-sandbox exec -- "${P[@]}"
drs_case "codex: -a reaches a resumed TUI session" "kind=codex rank=3 above=3" codex "${S}/r" -s danger-full-access -a never resume -- "${P[@]}"
drs_case "codex: -a reaches a TUI started with a prompt" "kind=codex rank=3 above=3" codex "${S}/r" -s danger-full-access -a never "fix it" -- "${P[@]}"
drs_case "codex --sandbox read-only (separate value) beats --approve-for-me" "kind=codex rank=-1 above=3" codex "${S}/r" exec --sandbox read-only --approve-for-me -- "${P[@]}"
drs_case "codex: exec's separate --sandbox replaces a root bypass" "kind=codex rank=-1 above=3" codex "${S}/r" --dangerously-bypass-approvals-and-sandbox exec --sandbox read-only -- "${P[@]}"
drs_case "codex --config (separate value) is read" "kind=codex rank=-1 above=3" codex "${S}/r" exec --config 'sandbox_mode="read-only"' --approve-for-me -- "${P[@]}"
drs_case "codex long --sandbox and --ask-for-approval never: rung 3" "kind=codex rank=3 above=3" codex "${S}/r" --sandbox danger-full-access --ask-for-approval never -- "${P[@]}"
drs_case "codex: two approval values count as never only when both say so" "kind=codex rank=0 above=3" codex "${S}/r" -s danger-full-access -a on-request --ask-for-approval=never -- "${P[@]}"
drs_case "codex: a sandbox value spelled another way counts as read-only" "kind=codex rank=-1 above=3" codex "${S}/r" exec -c 'sandbox_mode="read\u002donly"' -c approval_policy=never -- "${P[@]}"
drs_case "codex: the bypass flag beside a narrower sandbox proves only that sandbox" "kind=codex rank=0 above=3" codex "${S}/r" exec --dangerously-bypass-approvals-and-sandbox -s workspace-write -- "${P[@]}"
drs_case "codex: exec after the TUI's prompt still drops -a" "kind=codex rank=0 above=3" codex "${S}/r" -s danger-full-access -a never "fix it" exec -- "${P[@]}"
drs_case "codex: a subcommand that starts no session reads 0" "kind=codex rank=0 above=3" codex "${S}/r" --dangerously-bypass-approvals-and-sandbox app-server -- "${P[@]}"

drs_case "the nearest harness names the director" "kind=codex rank=1 above=3" claude "${S}/r" --dangerously-skip-permissions -- \
  "${FD_DIR}/codex" -c "${FD_CODE}" -s workspace-write -c approval_policy=never -- "${P[@]}"
drs_case "a bypass session below a tighter one proves only the tighter rung" "kind=codex rank=0 above=0" claude "${S}/r" -- \
  "${FD_DIR}/codex" -c "${FD_CODE}" --dangerously-bypass-approvals-and-sandbox -- "${P[@]}"
ln -s "$(command -v python3)" "${S}/codex"
drs_case "a symlink named codex that runs an interpreter fails closed" "none: ancestor" claude "${S}/r" -- \
  bash -c '"$0" -c "$1" -- "${@:2}" | sed "s/ [0-9]* is named.*//"' "${S}/codex" "${FD_CODE}" "${P[@]}"

drs_case "a worker marker in an ancestor's environment counts after unset" "worker=AGENT_WRITER" claude "${S}/r" -- \
  env AGENT_WRITER=1 bash -c 'env -u AGENT_WRITER "$@" | sed -n 2p' _ "${P[@]}"
drs_case "...and none is found without one" "0" claude "${S}/r" -- bash -c '"$@" | grep -c worker= || true' _ "${P[@]}"
drs_case "a marker set after start counts too" "worker=CREW_WORKER" plain "${S}/r" -- \
  bash -c 'export CREW_WORKER=1; . "$0"; director_is_worker && echo "worker=${DIRECTOR_MARK}"' "${ROOT}/lib/director.sh"
drs_case "a consult marks everything below it" "worker=AGENT_CONSULT" claude "${S}/r" -- \
  env AGENT_CONSULT=1 bash -c 'env -u AGENT_CONSULT "$@" | sed -n 2p' _ "${P[@]}"
# Who may start what. Each "; exit $?" keeps bash from exec'ing the probe in place, which would drop the marked
# process from the ancestry. A worker's grant is read from the environments of the ancestors that carry a worker marker,
# intersected; the probe itself never carries one. drs_rule <label> <glob> <fd_run args...> matches the probe's line.
drs_rule() {
  local label=$1 want=$2 got rc
  shift 2
  fd_run "$@"
  rc=$?
  got=$(sed -n 1p "${S}/r.out" | sed "s/ancestor [0-9]*/ancestor N/")
  # shellcheck disable=SC2053 # $want is a glob
  if ((rc == 0)) && [[ ${got} == ${want} ]]; then echo "ok    ${label}"; else echo "FAIL  ${label} (exit ${rc}, got: ${got})"; FAIL=1; fi
}
R=(bash "${S}/rule.sh")
W=("${FD_DIR}/claude" -c "${FD_CODE}" --dangerously-skip-permissions --)
drs_rule "rule: a consult starts nothing" "refused: a consult or review leg starts nothing*" claude "${S}/r" \
  --dangerously-skip-permissions -- env AGENT_CONSULT=1 bash -c 'env -u AGENT_CONSULT "$@"; exit $?' _ "${R[@]}" start crew
drs_rule "rule: a writer starts nothing" "refused: a writer starts nothing*" claude "${S}/r" \
  --dangerously-skip-permissions -- env AGENT_WRITER=1 bash -c 'env -u AGENT_WRITER "$@"; exit $?' _ "${R[@]}" start crew
for m in AGENT_CONSULT AGENT_WRITER; do
  drs_rule "rule: ${m} steers nothing" "refused: * steers nothing (${m})" claude "${S}/r" --dangerously-skip-permissions -- \
    env "${m}=1" bash -c 'env -u "$0" "$@"; exit $?' "${m}" "${R[@]}" steer
done
drs_rule "rule: under a Gemini worker, a harness other than its agy steers nothing" \
  "refused: under a Gemini worker only its own agy session steers*" claude "${S}/r" --dangerously-skip-permissions -- \
  env GEMINI_WORKER=1 bash -c 'env -u GEMINI_WORKER "$@"; exit $?' _ "${R[@]}" steer
GEMINI_WORKER=1 CREW_WORKER=1 drs_rule "rule: under a Gemini worker, its own agy steers" "pass" agyfd "${S}/r" --dangerously-skip-permissions -- \
  "${R[@]}" steer
for k in gemini writer-codex; do
  GEMINI_WORKER=1 CREW_WORKER=1 AGENT_MAY_START=gemini,writer-codex drs_rule "rule: a granted agy without permission checks starts ${k}" "pass" \
    agyfd "${S}/r" --dangerously-skip-permissions -- "${R[@]}" start "${k}"
done
GEMINI_WORKER=1 CREW_WORKER=1 AGENT_MAY_START=gemini,writer-codex drs_rule "rule: ...but not crew, which its grant leaves out" \
  "refused: a worker (CREW_WORKER) starts only what its grant names (AGENT_MAY_START: gemini,writer-codex), not crew" \
  agyfd "${S}/r" --dangerously-skip-permissions -- "${R[@]}" start crew
GEMINI_WORKER=1 CREW_WORKER=1 AGENT_MAY_START=gemini drs_rule "rule: a granted agy with --permission-mode beside the flag starts nothing" \
  "refused: *they prove rung 0" agyfd "${S}/r" --dangerously-skip-permissions --permission-mode acceptEdits -- "${R[@]}" start gemini
GEMINI_WORKER=1 CREW_WORKER=1 AGENT_MAY_START=gemini drs_rule "rule: a granted agy started by name is no director" \
  "refused: under a worker (CREW_WORKER), no director: *" agy "${S}/r" --dangerously-skip-permissions -- "${R[@]}" start gemini
drs_rule "an agy from a descriptor without GEMINI_WORKER, even without permission checks, fails the walk" \
  "none: ancestor N runs agy, and the environment it started with holds no GEMINI_WORKER: an agy directs only with that marker" \
  agyfd "${S}/r" --dangerously-skip-permissions -- "${P[@]}"
drs_rule "rule: a numeric comm whose executable cannot be read fails the walk" \
  "none: ancestor N has a numeric name and an executable that cannot be read" plain "${S}/r" -- \
  bash -c 'exec 9< "$0" && exec /proc/self/fd/9 "$@"' "${FD_DIR}/plain" -c \
  'import ctypes, subprocess, sys; ctypes.CDLL(None).prctl(4, 0, 0, 0, 0); sys.exit(subprocess.call(sys.argv[1:]))' "${P[@]}"
drs_rule "rule: an ancestor whose environment cannot be read refuses, naming it" \
  "refused: the command's ancestry cannot be read (ancestor N, whose environment cannot be read)" claude "${S}/r" -- \
  python3 -c 'import ctypes, subprocess, sys; ctypes.CDLL(None).prctl(4, 0, 0, 0, 0); sys.exit(subprocess.call(sys.argv[1:]))' \
  "${R[@]}" start crew
drs_rule "rule: a non-worker passes, whatever its rung" "pass" claude "${S}/r" -- "${R[@]}" start crew
drs_rule "rule: a rung-3 worker starts what both marked ancestors grant" "pass" plain "${S}/r" -- \
  env CREW_WORKER=1 AGENT_MAY_START=crew,writer-claude "${W[@]}" env AGENT_MAY_START=crew,gemini bash -c \
  'env -u CREW_WORKER -u AGENT_MAY_START "$@"; exit $?' _ "${R[@]}" start crew
for k in gemini writer-claude; do
  drs_rule "rule: ...but not ${k}, which one of them leaves out" "refused: a worker (CREW_WORKER) starts only what its grant names (AGENT_MAY_START: crew), not ${k}" \
    plain "${S}/r" -- env CREW_WORKER=1 AGENT_MAY_START=crew,writer-claude "${W[@]}" env AGENT_MAY_START=crew,gemini bash -c \
    'env -u CREW_WORKER -u AGENT_MAY_START "$@"; exit $?' _ "${R[@]}" start "${k}"
done
drs_rule "rule: a worker below rung 3 starts nothing, even with a grant" "refused: *launch flags prove rung 3; they prove rung 2" \
  plain "${S}/r" -- env CREW_WORKER=1 AGENT_MAY_START=all "${FD_DIR}/claude" -c "${FD_CODE}" --permission-mode auto -- \
  bash -c 'env -u CREW_WORKER -u AGENT_MAY_START "$@"' _ "${R[@]}" start crew
drs_rule "rule: a grant only in the caller's own environment is not one" "refused: a worker (CREW_WORKER) starts only what its grant names (AGENT_MAY_START: none), not crew" \
  plain "${S}/r" -- env CREW_WORKER=1 "${W[@]}" env AGENT_MAY_START=all "${R[@]}" start crew
drs_rule "rule: a mark and grant in the caller's own environment, below no marked ancestor, are no grant" \
  "refused: a worker (CREW_WORKER) starts only what its grant names (AGENT_MAY_START: none), not crew" \
  plain "${S}/r" -- "${W[@]}" env CREW_WORKER=1 AGENT_MAY_START=all "${R[@]}" start crew
drs_rule "rule: a grant with a line break is malformed, whatever follows it" \
  "refused: a worker (CREW_WORKER) starts only what its grant names (AGENT_MAY_START: none), not gemini" \
  plain "${S}/r" -- env CREW_WORKER=1 AGENT_MAY_START=$'all\n,crew' "${W[@]}" "${R[@]}" start gemini
for g in $'all\n,crew' $'\n'; do
  drs_rule "rule: handing on a grant with a line break is refused" "refused: a grant is a comma-separated list of*" claude "${S}/r" -- \
    "${R[@]}" grant "${g}"
done
drs_rule "rule: a malformed grant is none" "refused: a worker (CREW_WORKER) starts only what its grant names (AGENT_MAY_START: none), not crew" \
  plain "${S}/r" -- env CREW_WORKER=1 AGENT_MAY_START=crew,bogus "${W[@]}" "${R[@]}" start crew
drs_rule "rule: a worker cannot widen what it hands on" "refused: a grant only narrows: gemini is not in this worker's grant (crew)" \
  plain "${S}/r" -- env CREW_WORKER=1 AGENT_MAY_START=crew "${W[@]}" "${R[@]}" grant all
drs_rule "rule: a non-worker hands on all of it" "grant=crew,gemini,writer-codex,writer-claude,consult" claude "${S}/r" -- "${R[@]}" grant all
drs_rule "rule: all means the child's possible kinds" "grant=gemini,writer-codex,writer-claude" claude "${S}/r" -- \
  "${R[@]}" grant all "gemini writer-codex writer-claude"
drs_rule "rule: ...and a kind the child cannot use is refused" "refused: a grant is a comma-separated list of*" claude "${S}/r" -- \
  "${R[@]}" grant crew "gemini writer-codex writer-claude"
drs_rule "rule: an empty grant is refused" "refused: a grant is a comma-separated list of*" claude "${S}/r" -- "${R[@]}" grant ""
drs_case "Codex's sandbox marker in an ancestor counts after unset" "sandboxed=CODEX_SANDBOX_NETWORK_DISABLED" codex "${S}/r" -- \
  env CODEX_SANDBOX_NETWORK_DISABLED=1 bash -c 'env -u CODEX_SANDBOX_NETWORK_DISABLED "$@" | sed -n 2p' _ "${P[@]}"

# A walk that cannot finish proves nothing: too deep, or past an ancestor whose environment cannot be read.
printf 'if [ "$1" -gt 0 ]; then n=$1; shift; sh "%s" $((n - 1)) "$@"; else shift; exec "$@"; fi\n' "${S}/deep.sh" > "${S}/deep.sh"
drs_case "more than 128 ancestors: none" "none: more than 128 ancestors" claude "${S}/r" --dangerously-skip-permissions -- \
  sh "${S}/deep.sh" 130 "${P[@]}"
# consult_admit: exit code, stderr lines, first stderr line. A mark may sit above the depth limit, never above the top.
A=(bash -c '. "$0"; consult_admit 2> "$1"; echo "rc=$? $(grep -c "" "$1") $(head -n 1 "$1")"' "${ROOT}/lib/consult.sh" "${S}/adm.err")
drs_rule "admission: a walk cut off at the depth limit refuses, with no mark found" \
  "rc=2 1 ERROR: the command's ancestry cannot be read (more than 128 ancestors)" plain "${S}/r" -- sh "${S}/deep.sh" 130 "${A[@]}"
drs_rule "admission: ...and one that reaches the top admits" "rc=0 0 " plain "${S}/r" -- sh "${S}/deep.sh" 100 "${A[@]}"
drs_case "a failed walk prints no rung above one it saw" "-1" plain "${S}/r" -- sh "${S}/deep.sh" 130 \
  "${FD_DIR}/claude" -c "${FD_CODE}" --permission-mode plan -- bash -c '. "$0"; director_rank; echo "rc=$?"' "${ROOT}/lib/director.sh"
# The kernel builds status again at every seek, and a busy process's State line changes width between reads.
python3 -c 'import time
while True: time.sleep(0.00002)' &
BUSY=$!
DRS_PIDS+=("${BUSY}")
drs_t "director_uid reads a busy live process as live, 6000 times in a row" bash -c '. "$0"
  for ((i = 0; i < 6000; i++)); do director_uid "$1"; (($? < 2)) || exit 1; done' "${ROOT}/lib/director.sh" "${BUSY}"
drs_case "an ancestor whose environment cannot be read counts as a mark" "worker=ancestor N, whose environment cannot be read" \
  claude "${S}/r" -- python3 -c 'import ctypes, subprocess, sys; ctypes.CDLL(None).prctl(4, 0, 0, 0, 0); sys.exit(subprocess.call(sys.argv[1:]))' \
  bash -c '"$@" | sed -n 2p | sed "s/ancestor [0-9]*/ancestor N/"' _ "${P[@]}"
ND='import ctypes, subprocess, sys; ctypes.CDLL(None).prctl(4, 0, 0, 0, 0); sys.exit(subprocess.call(sys.argv[1:]))'
drs_case "...yet a mark above it is still found" "worker=AGENT_CONSULT" claude "${S}/r" -- \
  env AGENT_CONSULT=1 bash -c 'env -u AGENT_CONSULT "$@" | sed -n 2p' _ python3 -c "${ND}" "${P[@]}"
drs_rule "rule: ...and a grant above it is still none" "refused: a grant only narrows: crew is not in this worker's grant (none)" \
  plain "${S}/r" -- env CREW_WORKER=1 AGENT_MAY_START=all "${W[@]}" python3 -c "${ND}" "${R[@]}" grant crew
# A login as sshd and Tailscale SSH make one: a root process forks, and the child switches to this uid without an exec.
# login and orphan: init or this user's subreaper first adopts that root process, so sudo, whose environment is hidden
# too, is no ancestor. below: sudo and what started it stay above. orphan: the child's own parent exits, and a root
# process of another name adopts it.
LOGIN='import ctypes, os, subprocess, sys
mode, uid, gid = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
def prctl(*a):
    if ctypes.CDLL(None).prctl(*a, *[0] * (5 - len(a))): os._exit(99)
def adopted(parent, by=None):
    while os.getppid() == parent: pass
    if by and os.getppid() != by: os._exit(98)
def child():
    os.setgroups([]); os.setgid(gid); os.setuid(uid)
    os.write(w, bytes([subprocess.call(sys.argv[4:])])); os._exit(0)
r, w = os.pipe()
if os.fork() == 0:
    first = os.getpid()
    if mode != "below":
        if os.fork(): os._exit(0)
        adopted(first)
    if mode == "orphan":
        prctl(36, 1); prctl(15, b"adopter"); adopter = os.getpid()
        if os.fork() == 0:
            prctl(15, b"orphan"); parent = os.getpid()
            if os.fork(): os._exit(0)
            adopted(parent, adopter); child()
    elif os.fork() == 0: child()
    while True:
        try: os.wait()
        except ChildProcessError: os._exit(0)
os.close(w); os.wait(); sys.exit(ord(os.read(r, 1) or b"x"))'
if [[ ${UID} != 0 && -x /usr/bin/python3 ]] && sudo -n true 2> /dev/null; then
  L=(sudo -n /usr/bin/python3 -I -c "${LOGIN}")
  drs_rule "login: a session switched from root refuses nothing" "pass" plain "${S}/r" -- \
    "${L[@]}" login "${UID}" "$(id -g)" "${R[@]}" start crew
  drs_rule "login: ...and is no worker and no sandbox" "lines=1" plain "${S}/r" -- \
    "${L[@]}" login "${UID}" "$(id -g)" bash -c 'echo "lines=$("$@" | grep -c .)"' _ "${P[@]}"
  drs_rule "login: ...yet a mark above it is still found" "worker=AGENT_CONSULT" plain "${S}/r" -- \
    env AGENT_CONSULT=1 bash -c '"$@"; exit $?' _ "${L[@]}" below "${UID}" "$(id -g)" bash -c '"$@" | sed -n 2p' _ "${P[@]}"
  drs_rule "login: ...and an orphan that hides its environment still refuses" \
    "refused: the command's ancestry cannot be read (ancestor N, whose environment cannot be read)" plain "${S}/r" -- \
    "${L[@]}" orphan "${UID}" "$(id -g)" "${R[@]}" start crew
else
  echo "skip  login: needs sudo without a password, /usr/bin/python3, and not uid 0"
fi
# Claude Code run by node from its npm package counts as Claude; once an upgrade removed the package, the walk stops.
{ mkdir -p "${S}/pkg/@anthropic-ai/claude-code" && printf '%s' "${FD_CODE}" > "${S}/pkg/@anthropic-ai/claude-code/cli.js" &&
  cp -L "$(command -v python3)" "${FD_DIR}/node"; } || echo "FAIL  fixture: an npm-style Claude Code"
drs_case "node running Claude Code's npm entry point is a harness" "kind=claude rank=3 above=3" plain "${S}/r" -- \
  "${FD_DIR}/node" "${S}/pkg/@anthropic-ai/claude-code/cli.js" --dangerously-skip-permissions -- "${P[@]}"
drs_case "...its flags read from after its entry point" "kind=claude rank=3 above=3" plain "${S}/r" -- \
  "${FD_DIR}/node" -- "${S}/pkg/@anthropic-ai/claude-code/cli.js" --dangerously-skip-permissions -- "${P[@]}"
printf '%s' "${FD_CODE}" > "${S}/runner.py" || echo "FAIL  fixture: a node script"
drs_case "...but a script that is given the entry point's path as data is not Claude Code" \
  "none: no Claude Code or Codex session above this command" plain "${S}/r" -- \
  "${FD_DIR}/node" "${S}/runner.py" "${S}/pkg/@anthropic-ai/claude-code/cli.js" --dangerously-skip-permissions -- "${P[@]}"
drs_case "...and an entry point after an option that may take a value ends the walk" \
  "none: ancestor N runs node, and whether that is Claude Code cannot be read" plain "${S}/r" -- \
  "${FD_DIR}/node" -W ignore "${S}/pkg/@anthropic-ai/claude-code/cli.js" -- bash -c '"$@" | sed "s/ancestor [0-9]*/ancestor N/"' _ "${P[@]}"
ln -s "${S}/pkg/@anthropic-ai/claude-code/cli.js" "${S}/run" || echo "FAIL  fixture: an entry point named run"
drs_t "operand: bun's run is taken once, so a script named run is the operand" bash -c '. "$0"
  director_node_entry bun "$1" bun run run; [ "$?:${DN_INDEX}" = 0:2 ]' "${ROOT}/lib/director.sh" "${S}"
mkdir -p "${S}/-vendor/@anthropic-ai/claude-code" && ln -s "${S}/pkg/@anthropic-ai/claude-code/cli.js" "${S}/-vendor/@anthropic-ai/claude-code/cli.js" ||
  echo "FAIL  fixture: an entry point under a dash-named dir"
drs_t "operand: after --, an operand that starts with - is still checked, after an option's value too" bash -c '. "$0"
  director_node_entry node "$1" node --no-warnings -- -vendor/@anthropic-ai/claude-code/cli.js --permission-mode plan; a=$?
  director_node_entry node "$1" node --require ./preload.cjs -- -vendor/@anthropic-ai/claude-code/cli.js --permission-mode plan
  [ "$a:$?" = 2:2 ]' "${ROOT}/lib/director.sh" "${S}"
drs_t "operand: an entry point after an eval or any other runtime option fails closed" bash -c '. "$0"
  director_node_entry node / node --eval=x "$1"; a=$?; director_node_entry bun / bun run --hot "$1"; [ "$a:$?" = 2:2 ]' \
  "${ROOT}/lib/director.sh" "${S}/pkg/@anthropic-ai/claude-code/cli.js"
mkdir -p "${S}/npm-bin" && ln -s "${S}/pkg/@anthropic-ai/claude-code/cli.js" "${S}/npm-bin/claude" || echo "FAIL  fixture: an npm bin link"
drs_case "...and one whose bin link an upgrade removed ends the walk" "none: ancestor N runs node, and whether that is Claude Code cannot be read" \
  plain "${S}/r" -- "${FD_DIR}/node" "${S}/npm-bin/claude" -- bash -c 'rm "$0"; "${@}" | sed "s/ancestor [0-9]*/ancestor N/"' "${S}/npm-bin/claude" "${P[@]}"
drs_case "...and one whose package an upgrade removed ends the walk" "none: ancestor N runs node, and whether that is Claude Code cannot be read" \
  plain "${S}/r" -- "${FD_DIR}/node" "${S}/pkg/@anthropic-ai/claude-code/cli.js" -- \
  bash -c 'rm -rf "$0"; "${@}" | sed "s/ancestor [0-9]*/ancestor N/"' "${S}/pkg" "${P[@]}"
drs_t "director_skips_checks: a bypass director passes" fd_run claude "${S}/r" --dangerously-skip-permissions -- \
  bash -c '. "$0"; director_skips_checks' "${ROOT}/lib/director.sh"
drs_t "director_skips_checks: a default one does not" fd_run claude "${S}/r" -- \
  bash -c '. "$0"; ! director_skips_checks' "${ROOT}/lib/director.sh"

# Every option the installed CLIs list with a required value is in lib/director.sh's tables, so a CLI update that adds
# one cannot let its value read as a flag. Skipped where a CLI is absent (CI installs neither).
drs_values() {
  local cli=$1 o l
  shift
  l=$("$@" --help < /dev/null 2> /dev/null | sed -nE 's/^ {2,6}((-{1,2}[A-Za-z][A-Za-z-]*,? )+)<.*/\1/p' | tr ',' ' ' | tr -s ' ' '\n' | grep .)
  [[ -n ${l} ]] || { echo "nothing read from: $*"; return; }
  printf '%s\n' "${l}" |
    while IFS= read -r o; do
      case ${cli}:${o} in claude:--permission-mode | codex:-s | codex:--sandbox | codex:-a | codex:--ask-for-approval | codex:-c | codex:--config) continue ;; esac
      bash -c '. "$0"; director_takes_value "$1" "$2"' "${ROOT}/lib/director.sh" "${cli}" "${o}" || echo "${cli} ${o}"
    done
}
# Every subcommand codex --help lists is classified, so none reads as a prompt to the TUI.
drs_subs() {
  local l
  l=$(codex --help < /dev/null 2> /dev/null | sed -n '/^Commands:/,/^$/s/^  \([a-z][a-z-]*\) .*/\1/p')
  [[ -n ${l} ]] || { echo "no subcommand read from: codex --help"; return; }
  printf '%s\n' "${l}" | while IFS= read -r c; do
    bash -c '. "$0"; director_codex_sub "$1"; [ $? -ne 3 ]' "${ROOT}/lib/director.sh" "${c}" || echo "${c}"
  done
}
for c in claude codex; do
  if command -v "${c}" > /dev/null; then
    missing=$(
      drs_values "${c}" "${c}"
      if [[ ${c} == codex ]]; then
        for s in exec review resume fork "exec resume" "exec review"; do
          # shellcheck disable=SC2086 # a subcommand path
          drs_values codex codex ${s}
        done
        drs_subs
      fi
    )
    drs_t "${c} --help: each option with a required value (and each codex subcommand) is in the tables${missing:+ (missing: ${missing//$'\n'/, })}" \
      test -z "${missing}"
  else
    echo "skip  ${c} --help table check: ${c} not installed"
  fi
done

exit "${FAIL}"
