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
# no harness). It runs the command after "--" with CLAUDE_PID (claude) or CODEX_THREAD_ID (codex) set to itself,
# records the exit code in $FD_RC, and with FD_LINGER then stays alive as a live director. Its own options sit before
# "--", where lib/director.sh reads them.
FD_CODE="${FD_DETACH_PY}"'
import subprocess, sys
a = sys.argv[1:]
cmd = a[a.index("--") + 1:]
env = {k: v for k, v in os.environ.items() if not k.startswith("FD_")}
kind = os.path.basename(os.readlink("/proc/self/exe"))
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
if os.environ.get("FD_LINGER"):
    time.sleep(900)
sys.exit(rc)
'

fd_init() {
  local py
  py=$(command -v python3) || return 1
  mkdir -p "${FD_DIR:?}" && cp -L "${py}" "${FD_DIR}/claude" && cp -L "${py}" "${FD_DIR}/codex" && cp -L "${py}" "${FD_DIR}/plain"
}

# fd_run <claude|codex|plain> <prefix> [<its options>...] -- <command>...: runs the command under a detached fake. Its stdout
# and stderr land in <prefix>.out and <prefix>.err and the fake's pid in <prefix>.pid; returns the command's exit code,
# or 124 when it has not finished within FD_WAIT seconds (default 60).
fd_run() {
  local k=$1 p=$2 n
  shift 2
  rm -f "${p}.rc" "${p}.pid"
  (FD_DETACH=$$ FD_RC="${p}.rc" FD_PID="${p}.pid" setsid "${FD_DIR}/${k}" -c "${FD_CODE}" "$@" < /dev/null > "${p}.out" 2> "${p}.err" &)
  for ((n = 0; n < ${FD_WAIT:-60} * 10; n++)); do
    [[ -s ${p}.rc ]] && return "$(cat "${p}.rc")"
    sleep 0.1
  done
  return 124
}

# fd_nest <claude|codex> [<its options>...] -- <command>...: the same fake, run in the foreground as this shell's
# child, for a harness inside another.
fd_nest() {
  local k=$1
  shift
  "${FD_DIR}/${k}" -c "${FD_CODE}" "$@"
}
