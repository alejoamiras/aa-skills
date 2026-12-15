#!/usr/bin/env bash
# PostToolUse hook of an orchy lead: offers the orchestrator's queued notes (`orchy.sh say`) to the lead's own thread.
# Usage, from the lead's --settings file: inbox-hook.sh <inbox.jsonl>. The cursor file beside it counts the bytes delivered.
# It runs after every tool call, so the common case (nothing new) must exit before reading stdin, locking or calling jq.
# Hooks of parallel tool calls run concurrently: everything past the fast path holds a flock on the inbox itself.
# --plain is `orchy.sh inbox`'s reader for a Codex lead, which has no hook: the same lock, lines and cursor, the notes as
# plain text, up to 4 KiB a call, which a tool's output holds whole; the lead runs it until it prints nothing.
set -u
export LC_ALL=C   # byte lengths, not characters: the cursor is a byte offset
plain=0; [ "${1:-}" = --plain ] && { plain=1; shift; }
f=${1:?usage: inbox-hook.sh [--plain] <inbox.jsonl>}; c="${f%.jsonl}.cursor"
size=$(stat -c %s "$f" 2>/dev/null) || exit 0
cursor() { cur=$(cat "$c" 2>/dev/null); [[ "$cur" =~ ^[0-9]{1,15}$ ]] && cur=$((10#$cur)) || cur=0; }   # 10#: "08" is octal to bash
cursor
[ "$size" -gt "$cur" ] || exit 0
# a subagent's tool call fires this hook too; a note it consumed would never reach the lead
[ $plain = 1 ] || [ -z "$(jq -r '.agent_id // empty' 2>/dev/null)" ] || exit 0
# --plain says why it printed nothing: a lead that cannot write here asks to run it outside its sandbox
{ exec 8>>"$f" && flock -w 5 8; } 2>/dev/null || { [ $plain = 0 ] || echo "inbox: cannot lock $f" >&2; exit $plain; }
cursor
rest=$(tail -c +"$((cur + 1))" "$f" | head -c 65536; echo .); rest=${rest%.}
# Whole lines only, at most 4 KiB, never fewer than one (say caps a line at 3 KiB); a line without its newline is still being written.
take=""; max=4096
while [[ "$rest" == *$'\n'* ]]; do
  line=${rest%%$'\n'*}
  [ -n "$take" ] && [ $(( ${#take} + ${#line} + 1 )) -gt "$max" ] && break
  take+="$line"$'\n'; rest=${rest#*$'\n'}
done
[ -n "$take" ] || exit 0
msg=$(printf '%s' "$take" | jq -Rrs 'split("\n") | map(select(length > 0) | fromjson? | "ORCHY-STEER: " + .text) | join("\n\n")') || exit 0
# Advance only after the output is written: a failed write leaves the notes for the next tool call.
if [ -n "$msg" ] && [ $plain = 1 ]; then printf '%s\n' "$msg" || exit 0
elif [ -n "$msg" ]; then printf '%s' "$msg" | jq -Rs '{hookSpecificOutput: {hookEventName: "PostToolUse", additionalContext: .}}' || exit 0; fi   # never on argv
printf '%s\n' "$((cur + ${#take}))" 2>/dev/null > "$c.tmp.$$" && mv "$c.tmp.$$" "$c" \
  || { [ $plain = 0 ] || echo "inbox: cannot advance $c: the notes above come again" >&2; exit 1; }
