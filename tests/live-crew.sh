#!/usr/bin/env bash
# Live check of crew against a real claude-usage account: spawn a worker,
# confirm it registered with no first-run prompt, stop it, confirm it exited.
# Spends a sliver of that account's quota (one session start, no prompt).
#
#   CREW_LIVE=<account> [CREW_LIVE_MODE=<mode>] [CREW_LIVE_NESTED=<account>] bash tests/live-crew.sh
#
# CREW_LIVE_MODE is the worker's permission mode (default: default). Spawn
# accepts bypassPermissions only from a session started that way.
#
# CREW_LIVE_NESTED also starts a worker without permission checks, granted
# crew, and types into its pane one instruction: spawn a worker of its own on
# that account. It checks the parent's Bash tool proves it as the director and
# that the child gets no grant. Run it only from a session started without
# permission checks; it spends one model turn on CREW_LIVE's account.
#
# Run it from a Claude Code session's Bash tool: spawn needs the director's
# CLAUDE_PID and messaging socket. Without CREW_LIVE it skips.
# shellcheck disable=SC2329 # cleanup runs from trap
set -uo pipefail

[ -n "${CREW_LIVE:-}" ] || { echo "skip  set CREW_LIVE=<account> to run"; exit 0; }
if [ -z "${CLAUDE_PID:-}" ] || [ -z "${CLAUDE_CODE_MESSAGING_SOCKET:-}" ]; then
  echo "FAIL  run this from a Claude Code session's Bash tool (spawn needs the director)"
  exit 1
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
export PATH="$ROOT/bin:$PATH" CREW_TMUX_SOCKET="crew-live-$$"
CREW="$ROOT/skills/crew/scripts/crew.sh"
# Under the repo root, which the director trusts when it works in this repo.
DIR="$ROOT/.crew-live-$$"
mkdir -p "$DIR"
OUT=$(mktemp)
cleanup() {
  "$CREW" stop --mine > /dev/null 2>&1
  # A nested worker's director was a worker stopped above; this server is this run's alone.
  "$CREW" stop --orphans > /dev/null 2>&1
  tmux -L "$CREW_TMUX_SOCKET" kill-server 2> /dev/null
  rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$CREW_TMUX_SOCKET"
  rm -rf "$DIR" "$OUT"
}
trap cleanup EXIT
FAIL=0
ok() { echo "ok    $1"; }
bad() { echo "FAIL  $1"; FAIL=1; }

"$CREW" spawn "$CREW_LIVE" "$DIR" --permission-mode "${CREW_LIVE_MODE:-default}" --name live > "$OUT"; rc=$?
PID=$(sed -n 's/^CREW_PID=//p' "$OUT")
KEY=$(sed -n 's/^CREW_ACCOUNT=//p' "$OUT")
if [ "$rc" -eq 0 ] && [ -n "$PID" ]; then ok "spawn: $KEY registered as pid $PID"; else bad "spawn exited $rc"; exit 1; fi

HOME_DIR="${CLAUDE_ACCOUNTS_ROOT:-$HOME/.claude-accounts}/$KEY"
[ "$KEY" = main ] && HOME_DIR="$HOME/.claude"
if jq -e '.messagingSocketPath and .version' "$HOME_DIR/sessions/$PID.json" > /dev/null 2>&1; then
  ok "registration: Claude Code $(jq -r .version "$HOME_DIR/sessions/$PID.json") with a messaging socket"
else
  bad "registration file incomplete"
fi
PANE=$(tmux -L "$CREW_TMUX_SOCKET" capture-pane -p -t "=crew-live:")
if printf '%s' "$PANE" | grep -qiE 'trust (this|the files)|choose the text style|select.*theme|yes, I accept'; then bad "a first-run prompt is on screen"; else ok "no first-run prompt on screen"; fi

if "$CREW" stop live > /dev/null; then ok "stop: crew-live stopped"; else bad "stop refused"; fi
for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$PID" 2> /dev/null || break; sleep 1; done
if kill -0 "$PID" 2> /dev/null; then bad "pid $PID still alive after stop"; else ok "the worker process exited"; fi

[ -n "${CREW_LIVE_NESTED:-}" ] || exit "$FAIL"
lc_tmux() { tmux -L "$CREW_TMUX_SOCKET" "$@"; }
"$CREW" spawn "$CREW_LIVE" "$DIR" --permission-mode bypassPermissions --may-start crew --name parent > "$OUT"; rc=$?
PP=$(sed -n 's/^CREW_PID=//p' "$OUT")
if [ "$rc" -eq 0 ] && [ -n "$PP" ]; then ok "nested: a parent without permission checks, granted crew, registered as pid $PP"; else
  bad "nested: the parent did not start (exit $rc); this session must run without permission checks"; exit 1; fi
echo "      handle: session crew-parent, pid $PP, on tmux -L $CREW_TMUX_SOCKET, dir $DIR"
if tr '\0' '\n' < "/proc/$PP/environ" 2> /dev/null | grep -qx AGENT_MAY_START=crew; then ok "nested: the parent holds its grant"; else bad "nested: the parent has no AGENT_MAY_START=crew"; fi
mkdir -p "$DIR/child"
lc_tmux send-keys -t =crew-parent: -l "Run exactly this one command with your Bash tool, then stop and do nothing else: CREW_TMUX_SOCKET=$CREW_TMUX_SOCKET $CREW spawn $CREW_LIVE_NESTED $DIR/child --permission-mode default --name nested"
lc_tmux send-keys -t =crew-parent: Enter
for _ in $(seq 180); do
  OWNER=$(lc_tmux show-options -v -t =crew-nested: @crew_owner 2> /dev/null)
  [ -n "$OWNER" ] && break
  sleep 1
done
if [ "${OWNER%%:*}" = "$PP" ]; then ok "nested: the parent's spawn ran with the parent as its director"; else
  bad "nested: no crew-nested session tagged with the parent within 180 s; its pane:"
  lc_tmux capture-pane -p -t =crew-parent: | grep -v '^[[:space:]]*$' | tail -15
fi
NP=$(lc_tmux display -p -t =crew-nested: '#{pane_pid}' 2> /dev/null)
echo "      handle: session crew-nested, pid ${NP:-none}, owner ${OWNER:-none}, on tmux -L $CREW_TMUX_SOCKET, dir $DIR/child"
if [ -n "$NP" ] && ! tr '\0' '\n' < "/proc/$NP/environ" 2> /dev/null | grep -q '^AGENT_MAY_START='; then ok "nested: the child, spawned without --may-start, has no grant"; else
  bad "nested: the child is missing or holds a grant"; fi
if "$CREW" stop parent > /dev/null && "$CREW" stop --orphans > /dev/null && ! lc_tmux has-session -t =crew-nested 2> /dev/null; then
  for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$PP" 2> /dev/null || { [ -n "$NP" ] && kill -0 "$NP" 2> /dev/null; } || break; sleep 1; done
  ok "nested: stop ends the parent, then --orphans its child"
  for p in "$PP" "$NP"; do [ -z "$p" ] || ! kill -0 "$p" 2> /dev/null || bad "nested: pid $p is still alive"; done
else
  bad "nested: the parent or its child outlived stop"
fi

exit "$FAIL"
