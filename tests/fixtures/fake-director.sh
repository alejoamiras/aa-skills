# shellcheck shell=bash
# Fake Claude Code and Codex directors for smokes, Linux only. lib/director.sh takes the lowest rung of every harness
# above a command, so a smoke run from an agent session would inherit that session's rung: fd_run starts each fake
# detached, with only init above it. Sourced; the caller sets FD_DIR to a scratch dir and runs fd_init once.

# Python that waits, for up to 5 s, until the process $FD_DETACH names is no longer among this one's ancestors: a
# process started by "(setsid ... &)" is init's once that subshell exits.
FD_DETACH_PY='
import os, time
def fd_below(pid):
    p = os.getppid()
    try:
        while p > 1:
            if p == pid:
                return True
            p = int(open("/proc/%d/stat" % p).read().rsplit(")", 1)[1].split()[1])
    except (OSError, ValueError, IndexError):
        return True
    return False
fd_t0 = time.time()
while os.environ.get("FD_DETACH") and fd_below(int(os.environ["FD_DETACH"])) and time.time() - fd_t0 < 5:
    time.sleep(0.01)
'
# The fake: a copy of python3 named claude or codex, so its comm and executable pass director_exe (one named plain is
# no harness), or one at claude/versions/<version>, which counts as claude. It runs the command after "--" with CLAUDE_PID (claude) or CODEX_THREAD_ID (codex) set to itself,
# records the exit code in $FD_RC, and with FD_LINGER then stays alive as a live director. Its own options sit before
# "--", where lib/director.sh reads them. With FD_QUEUE naming a dir it then serves, for up to 900 s or until that dir
# holds a file named quit, the commands fd_as queues there, each as its own child.
FD_CODE="${FD_DETACH_PY}"'
import subprocess, sys
a = sys.argv[1:]
cmd = a[a.index("--") + 1:]
env = {k: v for k, v in os.environ.items() if not k.startswith("FD_")}
exe = os.readlink("/proc/self/exe")
kind = "claude" if "/claude/versions/" in exe else os.path.basename(exe)
if kind == "claude":
    env["CLAUDE_PID"] = str(os.getpid())
elif kind == "codex":
    env["CODEX_THREAD_ID"] = "fake-thread-%d" % os.getpid()
if os.environ.get("FD_PID"):
    open(os.environ["FD_PID"], "w").write(str(os.getpid()))
rc = subprocess.call(cmd, env=env) if cmd else 0
if os.environ.get("FD_RC"):
    open(os.environ["FD_RC"] + ".tmp", "w").write(str(rc))
    os.rename(os.environ["FD_RC"] + ".tmp", os.environ["FD_RC"])
q = os.environ.get("FD_QUEUE")
while q and time.time() - fd_t0 < 900 and not os.path.exists(os.path.join(q, "quit")):
    for r in sorted(os.listdir(q)) if os.path.isdir(q) else []:
        if r.endswith(".req"):
            p = os.path.join(q, r[:-4])
            a = [x.decode() for x in open(p + ".req", "rb").read().split(b"\0")[:-1]]
            os.unlink(p + ".req")
            with open(a[0], "w") as fo, open(a[1], "w") as fe:
                n = subprocess.call(a[2:], stdin=subprocess.DEVNULL, stdout=fo, stderr=fe, env=env)
            open(p + ".tmp", "w").write(str(n))
            os.rename(p + ".tmp", p + ".rc")
    time.sleep(0.05)
if os.environ.get("FD_LINGER"):
    time.sleep(900)
sys.exit(rc)
'

fd_init() {
  local py
  py=$(command -v python3) || return 1
  mkdir -p "${FD_DIR:?}/v/claude/versions" && cp -L "${py}" "${FD_DIR}/claude" && cp -L "${py}" "${FD_DIR}/codex" &&
    cp -L "${py}" "${FD_DIR}/plain" && cp -L "${py}" "${FD_DIR}/agy" && cp -L "${py}" "${FD_DIR}/v/claude/versions/2.1.999"
}

# The argv that starts fake $1: agyfd and plainfd exec the copy named agy or plain from /proc/self/fd/9, as the Gemini
# engine execs agy, so its comm is "9" and only its executable names it. claudebg execs the version file with argv[0]
# "claude bg-spare", the title of a background session Claude Code's daemon started, so its comm is the version;
# plainbg so execs plain.
fd_cmd() {
  case $1 in
    agyfd | plainfd) FD_CMD=(bash -c 'exec 9< "$0" && exec /proc/self/fd/9 "$@"' "${FD_DIR}/${1%fd}") ;;
    claudebg) FD_CMD=(bash -c 'exec -a "claude bg-spare" "$0" "$@"' "${FD_DIR}/v/claude/versions/2.1.999") ;;
    plainbg) FD_CMD=(bash -c 'exec -a "claude bg-spare" "$0" "$@"' "${FD_DIR}/plain") ;;
    *) FD_CMD=("${FD_DIR}/$1") ;;
  esac
}

# fd_run <claude|codex|plain|agy|agyfd|plainfd|claudebg|plainbg> <prefix> [<its options>...] -- <command>...: runs the command under a detached fake. Its stdout
# and stderr land in <prefix>.out and <prefix>.err and the fake's pid in <prefix>.pid; returns the command's exit code,
# or 124 when it has not finished within FD_WAIT seconds (default 60).
fd_run() {
  local k=$1 p=$2 n
  shift 2
  rm -f "${p}.rc" "${p}.pid"
  fd_cmd "${k}"
  (FD_DETACH=$$ FD_RC="${p}.rc" FD_PID="${p}.pid" setsid "${FD_CMD[@]}" -c "${FD_CODE}" "$@" < /dev/null > "${p}.out" 2> "${p}.err" &)
  for ((n = 0; n < ${FD_WAIT:-60} * 10; n++)); do
    [[ -s ${p}.rc ]] && return "$(cat "${p}.rc")"
    sleep 0.1
  done
  return 124
}

# fd_nest <kind> [<its options>...] -- <command>...: the same fake, run in the foreground as this shell's child, for a
# harness inside another.
fd_nest() {
  fd_cmd "$1"
  shift
  "${FD_CMD[@]}" -c "${FD_CODE}" "$@"
}

# fd_as <queue> <stdout> <stderr> <command>...: runs the command as a child of the fake serving that queue (FD_QUEUE),
# and returns its exit code (124 when it has not ended within 60 s).
fd_as() {
  local q=$1 o=$2 e=$3 n i
  shift 3
  n="${EPOCHREALTIME/./}-${BASHPID}"
  { mkdir -p "${q}" && printf '%s\0' "${o}" "${e}" "$@" > "${q}/${n}.part" && mv "${q}/${n}.part" "${q}/${n}.req"; } || return 125
  for ((i = 0; i < 1200; i++)); do
    [[ -s ${q}/${n}.rc ]] && return "$(cat "${q}/${n}.rc")"
    sleep 0.05
  done
  return 124
}
