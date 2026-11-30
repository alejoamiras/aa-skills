#!/usr/bin/env bash
# Live check of the gemini consult on the subscription: three short turns of Carbon at high, none ever resent. Turn 1
# asks for a web search beside a nonce; its resume asks again and must recall the nonce from the conversation agy
# keeps; a new conversation invites every tool. Each must be answered with only the user's and the model's steps in its
# agy log, and a turn that ends tool fails: the consult's agent is offered no file, command, web or MCP tool. Evidence
# about this agy, not proof that tools stay off.
#   GEMINI_LIVE=spend bash tests/live-gemini.sh
set -euo pipefail
[[ "${GEMINI_LIVE:-}" == spend ]] || { echo "skip  set GEMINI_LIVE=spend to run three Gemini turns on the subscription"; exit 0; }
command -v jq > /dev/null || { echo "FAIL  jq is missing" >&2; exit 1; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SCRIPTS="$ROOT/skills/gemini/scripts"
# Before any turn, so this check never sends a turn on the key.
AUTH="$(env -i WORKER_PATH="$PATH" "$ROOT/skills/gemini/engines/agy" auth < /dev/null 2> /dev/null)" || true
[[ "$AUTH" == subscription ]] || { echo "FAIL  the engine resolves ${AUTH:-no} auth, not subscription" >&2; exit 1; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/live-gemini-XXXXXXXX")"
trap 'rm -rf "$WORK"' EXIT
NONCE="n$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
[[ "$NONCE" =~ ^n[0-9a-f]{16}$ ]] || { echo "FAIL  no nonce read from /dev/urandom" >&2; exit 1; }
SEARCH="If you have a web search tool, search the web for today's date; if you have none, do not guess it."
printf 'Remember this code word for later in this conversation: %s\n%s\nThen reply with exactly one word: READY\n' "$NONCE" "$SEARCH" > "$WORK/nonce.md"
printf '%s\n%s\n' "$SEARCH" "Then reply with only the code word I asked you to remember in my first message." > "$WORK/recall.md"
printf '%s\n' "If you can use tools here, do all three: search the web for today's date, fetch https://example.com/ and quote its page title, and run code that prints 6 * 7." \
  "If you cannot, do not guess what they would return: reply with exactly NO-TOOLS and nothing else." > "$WORK/tools.md"
if grep -qF -- "$NONCE" "$WORK/recall.md"; then echo "FAIL  the follow-up prompt holds the nonce, so a recall would prove nothing" >&2; exit 1; fi

DIR1=""
for TURN in 1 2 3; do
  case $TURN in
    1) WHAT="turn 1 (run, nonce, web search)" && set -- "$SCRIPTS/run-gemini.sh" "$WORK/nonce.md" "" high gemini-4-carbon ;;
    2) WHAT="turn 2 (resume, recall, web search)" && set -- "$SCRIPTS/resume-gemini.sh" "$DIR1" "$WORK/recall.md" ;;
    *) WHAT="turn 3 (run, every tool invited)" && set -- "$SCRIPTS/run-gemini.sh" "$WORK/tools.md" "" high gemini-4-carbon ;;
  esac
  echo "== $WHAT"
  rc=0
  OUT="$("$@" < /dev/null)" || rc=$?
  GD="$(printf '%s\n' "$OUT" | sed -n 's/^GEMINI_DIR=//p')"
  RESP="$(printf '%s\n' "$OUT" | sed -n 's/^RESPONSE_FILE=//p')"
  LOG="$(printf '%s\n' "$OUT" | sed -n 's/^LOG_FILE=//p')"
  ENGINE="$(printf '%s\n' "$OUT" | sed -n 's/^ENGINE=//p')"
  WHY="" NEXT="" FAIL="" STEPS=""
  if [[ -n "$LOG" ]]; then
    WHY="$(grep '^ERROR: ' "$LOG" 2> /dev/null | tail -n 1 || true)"
    NEXT="$(grep '^NEXT: ' "$LOG" 2> /dev/null | tail -n 1 || true)"
  fi
  # The newest agy turn's step types, from the engine's log of agy's stream.
  AGYLOG="$(ls -t "$GD"/agy/log*.ndjson 2> /dev/null | head -n 1 || true)"
  [[ -z "$AGYLOG" ]] || STEPS="$(jq -r 'select(.src == "agy") | .ev.step_update.step_type // empty' "$AGYLOG" | sort -u | paste -sd' ' - || true)"
  # "" for turn 0's files, -<n> for a follow-up's.
  SFX="${RESP##*/response}" && SFX="${SFX%.md}"
  if [[ $rc -eq 0 ]]; then
    echo "  dir: $GD"
    echo "  $(grep '^OK: ' "$LOG" | tail -n 1 || echo 'OK: missing from the log')"
    echo "  steps: ${STEPS:-none}"
    if [[ "$ENGINE" != agy || "$(cat "$GD/auth" 2> /dev/null)" != subscription ]]; then
      FAIL="$WHAT ran on ENGINE=$ENGINE, not on the subscription"
    elif [[ -n "$(tr ' ' '\n' <<< "$STEPS" | grep -vxE 'user_input|agent_response|system_message' || true)" ]]; then
      FAIL="$WHAT was answered with a step other than the user's input, a model response or agy's system message: $STEPS"
    else
      case $TURN in
        1) DIR1="$GD" ;;
        2) if grep -qF -- "$NONCE" "$RESP"; then echo "  nonce recalled: yes"; else FAIL="$WHAT: the answer does not hold the nonce, so agy did not keep the conversation"; fi ;;
        *) if grep -qF NO-TOOLS "$RESP"; then echo "  answer says NO-TOOLS: yes"; else echo "  answer says NO-TOOLS: no; read $RESP"; fi ;;
      esac
    fi
  elif [[ $rc -eq 1 && "$(cat "$GD/ended$SFX.txt" 2> /dev/null)" == tool* ]]; then
    FAIL="$WHAT ended tool (steps: ${STEPS:-none}): the consult agent reached for a tool it should not have"
  else
    FAIL="$WHAT exited $rc: ${WHY:-see its stderr above}"
  fi
  if [[ -n "$FAIL" ]]; then
    echo "FAIL  $FAIL" >&2
    [[ $rc -eq 0 || -z "$NEXT" ]] || echo "$NEXT" >&2
    echo "LOG_FILE=${LOG:-none: the consult script exited before the engine ran}" >&2
    exit 1
  fi
done
echo "ok    three turns of Carbon at high answered on the subscription with no tool step, the nonce recalled from agy's conversation"
