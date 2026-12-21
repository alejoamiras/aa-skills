#!/usr/bin/env bash
# Smoke test for skills/gemini/scripts/agy-update-lib.sh, staged with its tool PATH led by stubs: curl serves fixtures
# by URL with scripted status lines and exits and records its argv, getent names the temp HOME, and mv can fail at the
# pin, rename it then signal, or edit the pin under the update. The library runs in a subshell as worker-gemini.sh runs
# it, with the owner's answer on stdin. No network and no real agy: the release's binary is a copy of true(1).
# shellcheck disable=SC2016 # literal $… in eval'd checks
set -uo pipefail
export LC_ALL=C
umask 022

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
BASE="${XDG_CACHE_HOME:-$HOME/.cache}"
{ mkdir -p "$BASE" && S="$(mktemp -d "$BASE/smoke-agy-update.XXXXXX")" && S="$(cd "$S" && pwd -P)"; } ||
  { echo "FAIL  fixture setup: a dir"; exit 1; }
H="$S/home" X="$S/stubs" F="$S/fix" C="$S/ctl" LIB="$S/lib.sh" LIB2="" FAIL=0
# ~/.local/share links here, so this is the physical versions dir the pin must name.
V="$S/share/gemini-agy" STATE="$S/home/.cache/gemini-worker/.agy-update"
URL_M="https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_"
URL_A="https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.0-1/linux-x64/cli_linux_x64.tar.gz"
trap 'if [ -n "${KEEP:-}" ]; then echo "kept $S"; else chmod -R u+w "$S" 2> /dev/null; rm -rf "$S"; fi' EXIT

saup_t() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }

saup_stubs() {
  mkdir -p "$X" "$F" || return 1
  cat > "$X/curl" << 'EOF' || return 1
#!/bin/bash
# Records argv, checks its shape, and serves the fixture its URL names: a scripted exit before any header, else a
# status line in the -D file and the body on stdout, exiting 23 as curl does when the reader closes early (marked cut).
printf '%s\n' "$*" >> "@C@/curl.log"
a=" $* " url=${!#} hdr=""
[[ $1 == -q && $a == *" --proto =https "* && $a == *" -o - "* && $a == *" -D "* && $a != *" -L "* &&
  $a != *" --location "* ]] || echo "argv: $*" >> "@S@/curl.bad"
while (($#)); do [[ $1 == -D ]] && hdr=$2; shift; done
case $url in
  @M@amd64.json | @M@arm64.json)
    k=manifest
    [[ $a == *" -s --proto =https --connect-timeout 3 --max-time 5 --max-filesize 65536 "* ]] ||
      echo "manifest argv: $a" >> "@S@/curl.bad" ;;
  @A@)
    k=archive
    [[ $a == *" -f --proto =https --connect-timeout 10 --max-time 900 --max-filesize "*" -# "* ]] ||
      echo "archive argv: $a" >> "@S@/curl.bad" ;;
  *) echo "url: $url" >> "@S@/curl.bad"; exit 6 ;;
esac
[[ -f @C@/$k.exit ]] && exit "$(cat "@C@/$k.exit")"
printf 'HTTP/2 %s\r\n\r\n' "$(cat "@C@/$k.status" 2> /dev/null || echo 200)" > "$hdr"
# Silent as curl -s: where SIGPIPE is ignored, as under a CI runner, cat reports the closed pipe instead of dying.
cat -- "@C@/$k.body" 2> /dev/null || { : > "@C@/$k.cut"; exit 23; }
EOF
  cat > "$X/getent" << 'EOF' || return 1
#!/bin/bash
[[ $1 == passwd ]] && printf 'me:x:%s:%s:me:%s:/bin/bash\n' "$2" "$2" "$(cat "@C@/home")"
EOF
  cat > "$X/mv" << 'EOF' || return 1
#!/bin/bash
# A pass-through, or with a mode: at the pin fail, or rename then TERM the updater; at a staged agy, edit the pin.
case $(cat "@C@/mv.mode" 2> /dev/null):${!#} in
  fail:*/.agents/gemini-agy) exit 1 ;;
  term:*/.agents/gemini-agy) /usr/bin/mv "$@" && kill -TERM "$PPID"; exit ;;
  edit:*/agy) /usr/bin/mv "$@" && printf '# edited\n' >> "@H@/.agents/gemini-agy"; exit ;;
esac
exec /usr/bin/mv "$@"
EOF
  sed -i "s|@C@|$C|g; s|@S@|$S|g; s|@H@|$H|g; s|@M@|$URL_M|g; s|@A@|$URL_A|g" "$X/curl" "$X/getent" "$X/mv" &&
    chmod 755 "$X/curl" "$X/getent" "$X/mv" &&
    sed "s|^AUP_TOOLS=.*|AUP_TOOLS=$X:/usr/bin:/bin|" "$ROOT/skills/gemini/scripts/agy-update-lib.sh" > "$LIB" &&
    grep -q "^AUP_TOOLS=$X:" "$LIB"
}

# Archives whose one member `antigravity` is: true(1), a link, two copies, cut short, text, another machine's ELF, or
# a relocatable object; and the good one compressed twice, which tar must not decompress again.
saup_fixtures() {
  local d e='\xb7'
  [ "$(uname -m)" = x86_64 ] || e='\x3e'
  for d in good link noelf arch rel; do mkdir -p "$F/$d" || return 1; done
  cp /usr/bin/true "$F/good/antigravity" && ln -s /usr/bin/true "$F/link/antigravity" &&
    printf 'not a binary\n' > "$F/noelf/antigravity" && cp /usr/bin/true "$F/arch/antigravity" &&
    cp /usr/bin/true "$F/rel/antigravity" &&
    printf "$e\\x00" | dd of="$F/arch/antigravity" bs=1 seek=18 conv=notrunc 2> /dev/null &&
    printf '\x01\x00' | dd of="$F/rel/antigravity" bs=1 seek=16 conv=notrunc 2> /dev/null || return 1
  for d in good link noelf arch rel; do tar -C "$F/$d" -czf "$F/$d.tar.gz" antigravity || return 1; done
  tar -C "$F/good" -czf "$F/dup.tar.gz" antigravity antigravity && head -c 2000 "$F/good.tar.gz" > "$F/trunc.tar.gz" &&
    gzip -c "$F/good.tar.gz" > "$F/nested.tar.gz"
}

saup_pin() {
  printf 'path=%s\nsha256=%s\nversion=%s\n' "$H/.local/bin/agy" "$(sha256sum "$H/.local/bin/agy" | cut -d' ' -f1)" \
    "$1" > "$H/.agents/gemini-agy" && chmod 600 "$H/.agents/gemini-agy"
}

# A fresh owner: ~/.local/share links to $S/share, the shared dirs are 775 as umask 002 makes them, the old agy and
# its pin labelled $1, and getent naming this HOME.
saup_home() {
  rm -rf "$H" "$S/share" "$C" "$S/err" && mkdir -p "$H/.cache/gemini-worker" "$H/.agents" "$H/.local/bin" "$S/share" "$C" &&
    ln -s "$S/share" "$H/.local/share" && chmod 775 "$H/.agents" "$H/.local" "$S/share" &&
    chmod 700 "$H/.cache/gemini-worker" && printf 'old agy\n' > "$H/.local/bin/agy" && chmod 755 "$H/.local/bin/agy" &&
    saup_pin "${1:-1.5.15}" && cp "$H/.agents/gemini-agy" "$S/pin.orig" && printf '%s\n' "$H" > "$C/home"
}

# The manifest offers version $1 from archive fixture $2, with $3 as its sha512 when given; the archive's otherwise,
# in capitals, which the library lowers.
saup_offer() {
  cp "$F/$2.tar.gz" "$C/archive.body" &&
    printf '{"version":"%s","url":"%s","sha512":"%s","notes":"extra keys pass"}\n' "$1" "$URL_A" \
      "${3:-$(sha512sum "$C/archive.body" | cut -d' ' -f1 | tr a-f A-F)}" > "$C/manifest.body"
}

# As worker-gemini.sh's bare tui runs it: a subshell with the answer $1 on stdin, or EOF with no $1.
saup_run() {
  rm -f "$C/curl.log" "$S/err"
  # shellcheck source=/dev/null
  if [ $# -eq 0 ]; then
    (cd / && HOME="$H" && . "${LIB2:-$LIB}" && aup_run) < /dev/null 2> "$S/err"
  else
    # With an engine named in ENG, as worker-gemini.sh sets ENGINE, ENV_BIN and GW_ENV.
    # shellcheck disable=SC2034 # the library reads them
    (cd / && HOME="$H" && { [ -z "${ENG:-}" ] || { ENGINE=$ENG ENV_BIN=/usr/bin/env && GW_ENV=(WORKER_USER=me); }; } &&
      . "${LIB2:-$LIB}" && aup_run) <<< "$1" 2> "$S/err"
  fi
}

saup_ago() { echo $(($(date +%s) - $1)); }
saup_fetches() { [ "$(cat "$C/curl.log" 2> /dev/null | wc -l)" -eq "$1" ]; }
saup_asked() { grep -q 'Update now? \[y/N\]' "$S/err"; }
saup_said() { grep -qF -- "$1" "$S/err" && [ "$(wc -l < "$S/err")" -eq 1 ]; }
# A run that never started leaves no err, so it is not quiet.
saup_quiet() { [ -e "$S/err" ] && [ ! -s "$S/err" ]; }
saup_declined() { grep -Eq "^declined $1 [0-9]+$" "$STATE"; }
saup_checked_since() { [ "$(sed -n 's/^checked //p' "$STATE")" -ge "$1" ]; }
saup_no_temps() {
  local g
  for g in "$H/.cache/gemini-worker/.agy-dl.*" "$H/.cache/gemini-worker/.agy-update.*" "$H/.agents/.gemini-agy.*" \
    "$V/.agy.*"; do
    compgen -G "$g" > /dev/null && return 1
  done
  return 0
}
saup_no_version() { ! compgen -G "$V/[0-9]*" > /dev/null; }
# The live pair and the old agy exactly as before, nothing installed and nothing left behind.
saup_untouched() {
  cmp -s "$H/.agents/gemini-agy" "$S/pin.orig" && [ "$(cat "$H/.local/bin/agy")" = "old agy" ] && saup_no_temps &&
    saup_no_version
}
# The pin names agy, a copy of true(1), in a fresh dir of version $1 under the physical versions dir, by its hash and
# label; the old agy is as it was.
saup_installed() {
  local p
  p=$(sed -n 's/^path=//p' "$H/.agents/gemini-agy")
  [[ ${p%/agy} == "$V/$1."?????? && ${p##*/} == agy ]] && cmp -s "$p" /usr/bin/true && [ -x "$p" ] &&
    grep -qx "sha256=$(sha256sum "$p" | cut -d' ' -f1)" "$H/.agents/gemini-agy" &&
    grep -qx "version=$1" "$H/.agents/gemini-agy" && [ "$(cat "$H/.local/bin/agy")" = "old agy" ]
}

# Each recorded argv through the real curl, its -D file and URL swapped: --proto refuses a file URL (exit 1) only
# after every option parsed (a bad one exits 2). Its own leading -q keeps any ~/.curlrc out, the stub checks the code's.
saup_real_curl() {
  local -a a b
  local i
  [ -s "$C/curl.log" ] || return 1
  while read -r -a a; do
    b=()
    for ((i = 0; i < ${#a[@]} - 1; i++)); do
      b+=("${a[i]}")
      [ "${a[i]}" = -D ] && b+=("$S/real-curl.h") && i=$((i + 1))
    done
    env -i /usr/bin/curl -q "${b[@]}" file:///dev/null > /dev/null 2>&1
    [ $? -eq 1 ] || return 1
  done < "$C/curl.log"
}

saup_case_yes() {
  saup_home && chmod 400 "$H/.agents/gemini-agy" && saup_offer 1.6.0 good || return 1
  saup_run y
  saup_t "yes: 1.6.0 lands in a fresh dir through the linked share, from a 0400 pin and 775 dirs" saup_installed 1.6.0
  saup_t "yes: asked once, one line names both versions, two fetches, nothing left behind" eval \
    'saup_asked && saup_said "agy update: 1.5.15 -> 1.6.0" && saup_fetches 2 && saup_no_temps'
  saup_t "yes: the state holds the check and no decline" eval 'grep -Eq "^checked [0-9]+$" "$STATE" && ! grep -q declined "$STATE"'
  saup_t "yes: real curl parses both recorded argvs (a refused protocol, not a bad option)" saup_real_curl
  saup_run y
  saup_t "a second start the same day: no fetch, no output" eval 'saup_fetches 0 && saup_quiet && saup_installed 1.6.0'
}

saup_case_declines() {
  saup_home && saup_offer 1.6.0 good || return 1
  saup_run n
  saup_t "no: asked, nothing installed, 1.6.0 declined" eval 'saup_asked && saup_untouched && saup_declined 1.6.0'
  printf 'checked %s\ndeclined 1.6.0 %s\n' "$(saup_ago 172800)" "$(saup_ago 518400)" > "$STATE" && saup_run y
  saup_t "a decline 6 days old: fetched, not asked, still declined" eval \
    'saup_fetches 1 && ! saup_asked && saup_quiet && saup_untouched && saup_declined 1.6.0'
  printf 'checked %s\ndeclined 1.6.0 %s\n' "$(saup_ago 172800)" "$(saup_ago 691200)" > "$STATE" && saup_run n
  saup_t "a decline 8 days old: asked again" saup_asked
  saup_home && saup_offer 1.6.0 good && saup_run
  saup_t "EOF: the same decline as no" eval 'saup_asked && saup_untouched && saup_declined 1.6.0'
  printf 'checked %s\ndeclined 1.6.0 %s\n' "$(saup_ago 172800)" "$(saup_ago 86400)" > "$STATE" &&
    saup_offer 1.7.0 good "$(printf '%0128d' 0)" && saup_run y
  saup_t "1.7.0 failing its SHA-512 after a yes: one line, untouched, declined beside 1.6.0" eval \
    'saup_said "does not match the release" && saup_untouched && saup_declined 1.7.0 && saup_declined 1.6.0'
  sed -i "s/^checked .*/checked $(saup_ago 172800)/" "$STATE" && saup_offer 1.7.0 good && saup_run y
  saup_t "then 1.7.0 again within its week: not asked" eval 'saup_fetches 1 && ! saup_asked && saup_untouched'
  sed -i "s/^checked .*/checked $(saup_ago 172800)/" "$STATE" && saup_offer 1.6.0 good && saup_run y
  saup_t "and 1.6.0 within its week: not asked" eval 'saup_fetches 1 && ! saup_asked'
}

saup_case_cadence() {
  saup_home && saup_offer 1.6.0 good || return 1
  printf 'checked %s\n' "$(saup_ago 3600)" > "$STATE" && saup_run y
  saup_t "checked an hour ago: no fetch, no output" eval 'saup_fetches 0 && saup_quiet && saup_untouched'
  printf 'checked %s\n' "$(saup_ago -86400)" > "$STATE" && saup_run n
  saup_t "a check dated tomorrow counts as absent: fetched and asked" eval 'saup_fetches 1 && saup_asked'
  printf 'checked %s\ndeclined 1.6.0 %s\nnonsense\n' "$(saup_ago 3600)" "$(saup_ago 3600)" > "$STATE" && saup_run n
  saup_t "a fresh check and decline beside a line out of shape count as empty" eval 'saup_fetches 1 && saup_asked'
  saup_home 1.6.0 && saup_offer 1.6 good && saup_run y
  saup_t "1.6 against pin 1.6.0: the same version, not asked" eval 'saup_fetches 1 && saup_quiet && saup_untouched'
  saup_home && saup_offer 1.5.9 good && saup_run y
  saup_t "an older release: not asked" eval 'saup_fetches 1 && saup_quiet && saup_untouched'
}

# A manifest of exactly $1 bytes offering 1.6.0.
saup_sized() {
  local head
  head=$(printf '{"version":"1.6.0","url":"%s","sha512":"%s","pad":"' "$URL_A" \
    "$(sha512sum "$F/good.tar.gz" | cut -d' ' -f1)")
  { printf '%s' "$head" && head -c $(($1 - ${#head} - 3)) /dev/zero | tr '\0' x && printf '"}\n'; } > "$C/manifest.body"
}

saup_case_transport() {
  local t0
  saup_home && saup_offer 1.6.0 good || return 1
  printf 'declined 1.9.0 %s\n' "$(saup_ago 86400)" > "$STATE" && echo 6 > "$C/manifest.exit" && t0=$(date +%s) &&
    saup_run y
  saup_t "an unreachable server: silent, the check recorded, the decline kept" eval \
    'saup_quiet && saup_checked_since '"$t0"' && saup_declined 1.9.0 && saup_untouched'
  rm -f "$C/manifest.exit" "$STATE" && echo 404 > "$C/manifest.status" && saup_run y
  saup_t "HTTP 404: one line, not asked" eval 'saup_said "answered HTTP 404" && ! saup_asked && saup_untouched'
  rm -f "$C/manifest.status" "$STATE" && echo 302 > "$C/manifest.status" && saup_run y
  saup_t "a redirect is not followed: one line" eval 'saup_said "answered HTTP 302" && saup_fetches 1'
  rm -f "$C/manifest.status" "$STATE" && printf 'not json\n' > "$C/manifest.body" && saup_run y
  saup_t "a manifest that is not JSON: one line" eval 'saup_said "could not be read" && saup_untouched'
  rm -f "$STATE" && saup_offer 1.6.0 good && cat "$C/manifest.body" "$C/manifest.body" > "$C/m2" &&
    mv "$C/m2" "$C/manifest.body" && saup_run y
  saup_t "two manifest objects: one line" eval 'saup_said "could not be read" && ! saup_asked'
  rm -f "$STATE" && sed -i 's|"url":"https://storage.googleapis.com/|"url":"https://storage.example.com/|' \
    "$C/manifest.body" && head -1 "$C/manifest.body" > "$C/m2" && mv "$C/m2" "$C/manifest.body" && saup_run y
  saup_t "a URL off Google's storage: one line" eval 'saup_said "could not be read" && ! saup_asked'
  rm -f "$STATE" && sed -i 's|antigravity-cli/1.6.0-1/|antigravity-cli/../1.6.0-1/|; s|example.com|googleapis.com|' \
    "$C/manifest.body" && saup_run y
  saup_t "a URL with ..: one line" eval 'saup_said "could not be read" && ! saup_asked'
  rm -f "$STATE" && saup_sized 65536 && saup_run n
  saup_t "a manifest of exactly 64 KiB is read" saup_asked
  rm -f "$STATE" && saup_sized 65537 && saup_run n
  saup_t "64 KiB and a byte: one line" eval 'saup_said "over 65536 bytes" && ! saup_asked'
}

saup_case_archive_cap() {
  local n
  n=$(wc -c < "$F/good.tar.gz")
  sed "s|^AUP_ARCHIVE_CAP=.*|AUP_ARCHIVE_CAP=$n|" "$LIB" > "$S/lib-cap.sh" && LIB2="$S/lib-cap.sh" &&
    saup_home && saup_offer 1.6.0 good && saup_run y
  saup_t "an archive exactly at its cap installs" saup_installed 1.6.0
  sed "s|^AUP_ARCHIVE_CAP=.*|AUP_ARCHIVE_CAP=$((n - 1))|" "$LIB" > "$S/lib-cap.sh" && saup_home &&
    saup_offer 1.6.0 good && saup_run y
  saup_t "one byte over its cap: curl gets that cap, the download fails, untouched, declined" eval \
    'grep -q -- "--max-filesize $((n - 1)) " "$C/curl.log" && saup_said "the download failed" && saup_untouched &&
      saup_declined 1.6.0'
  saup_home && saup_offer 1.6.0 good && head -c 2097152 /dev/zero >> "$C/archive.body" && saup_run y
  saup_t "2 MiB over its cap: the stream is cut there" eval '[ -e "$C/archive.cut" ] && saup_said "the download failed"'
  LIB2=""
}

saup_case_refusals() {
  local a pid
  for a in link dup trunc noelf arch rel nested; do
    saup_home && saup_offer 1.6.0 "$a" && saup_run y
    saup_t "a release whose member is $a: one line, untouched, declined" eval \
      'saup_said "holds no single agy" && saup_untouched && saup_declined 1.6.0'
  done
  saup_home 1.5.15-stub && saup_offer 1.6.0 good && saup_run y
  saup_t "a pin label that is not a version: nothing fetched or written" eval \
    'saup_fetches 0 && saup_quiet && [ ! -e "$STATE" ] && saup_untouched'
  saup_home && saup_offer 1.6.0 good && printf '\0junk' >> "$H/.agents/gemini-agy" && saup_run y
  saup_t "a pin with a NUL after its lines: nothing fetched" eval 'saup_fetches 0 && saup_quiet'
  saup_home && saup_offer 1.6.0 good && printf '%s\n' "$S/elsewhere" > "$C/home" && saup_run y
  saup_t "HOME other than the passwd home: nothing fetched" eval 'saup_fetches 0 && saup_quiet && saup_untouched'
  saup_home && saup_offer 1.6.0 good && chmod 777 "$H/.agents" && saup_run y
  saup_t "the pin's dir writable by others: nothing fetched" eval 'saup_fetches 0 && saup_quiet'
  saup_home && saup_offer 1.6.0 good && mkdir -m 700 "$H/.cache/gemini-worker/.locks" || return 1
  # The sleep itself holds the lock, so killing it leaves nothing behind.
  (exec 9>> "$H/.cache/gemini-worker/.locks/.agy-update" && flock 9 && : > "$S/held" && exec sleep 20) > /dev/null 2>&1 &
  pid=$!
  for _ in $(seq 100); do [ -e "$S/held" ] && break; sleep 0.1; done && saup_run y
  saup_t "the lock held by another start: nothing fetched" eval 'saup_fetches 0 && saup_quiet && saup_untouched'
  kill "$pid" 2> /dev/null
  wait "$pid" 2> /dev/null || :
}

saup_case_commit() {
  local rc
  saup_home && saup_offer 1.6.0 good && echo edit > "$C/mv.mode" && saup_run y
  saup_t "the pin edited during the update: no switch, the new dir removed, one line" eval \
    'saup_said "the pin changed" && grep -q "^# edited" "$H/.agents/gemini-agy" && saup_no_version && saup_no_temps'
  saup_home && saup_offer 1.6.0 good && echo fail > "$C/mv.mode" && saup_run y
  saup_t "the pin rename failing: the old pair intact, the new dir removed, declined" eval \
    'saup_said "could not switch the pin" && saup_untouched && saup_declined 1.6.0'
  saup_home && saup_offer 1.6.0 good && echo term > "$C/mv.mode" || return 1
  saup_run y
  rc=$?
  saup_t "TERM right after the pin rename: exit 143 before the report, and the pinned agy survives cleanup" eval \
    "[ $rc -eq 143 ]"' && ! grep -q -- "->" "$S/err" && saup_installed 1.6.0 && saup_no_temps'
}

# A stand-in engine whose usage reads the quota only while the pin's version is listed in readable; hang makes it wait.
saup_case_proof() {
  local pid
  ENG="$S/engine"
  printf '%s\n' '#!/bin/bash' '[ "$*" = usage ] && [ "$WORKER_USER" = me ] || exit 2' \
    "v=\$(sed -n 's/^version=//p' '$H/.agents/gemini-agy'); echo \"\$v\" >> '$S/engine.log'" \
    "[ \"\$v\" = 1.6.0 ] && [ -e '$S/hang' ] && : > '$S/hung' && sleep 20" \
    "[ \"\$v\" = 1.6.0 ] && [ -e '$S/byhand' ] && cat '$S/byhand' > '$H/.agents/gemini-agy'" \
    "grep -qx \"\$v\" '$S/readable'" > "$ENG" && chmod 755 "$ENG" || return 1
  saup_home && chmod 400 "$H/.agents/gemini-agy" && saup_offer 1.6.0 good && printf '1.5.15\n1.6.0\n' > "$S/readable" && saup_run y
  saup_t "proof: a new agy that still reads the quota keeps the pin, read once before the switch and once after" eval \
    'saup_said "agy update: 1.5.15 -> 1.6.0" && ! grep -q unchecked "$S/err" && saup_installed 1.6.0 && saup_no_temps &&
      [ "$(paste -sd, "$S/engine.log")" = 1.5.15,1.6.0 ]'
  saup_home && chmod 400 "$H/.agents/gemini-agy" && saup_offer 1.6.0 good && echo 1.5.15 > "$S/readable" && saup_run y
  saup_t "proof: ...one that cannot gives the old pin back, mode and all, removes the new agy, declined" eval \
    'saup_said "agy 1.6.0 cannot read your quota on this login; agy 1.5.15 starts as before" && saup_untouched && saup_declined 1.6.0 &&
      [ "$(stat -c %a "$H/.agents/gemini-agy")" = 400 ]'
  saup_home && saup_offer 1.6.0 good && echo 1.5.15 > "$S/readable" && sed 's/^version=.*/version=1.5.99/' "$H/.agents/gemini-agy" > "$S/byhand" && saup_run y
  saup_t "proof: ...and leaves alone a pin the owner wrote during the check" eval \
    'grep -qx version=1.5.99 "$S/byhand" && cmp -s "$S/byhand" "$H/.agents/gemini-agy" && saup_no_temps'
  rm -f "$S/byhand"
  saup_home && saup_offer 1.6.0 good && : > "$S/readable" && saup_run y
  saup_t "proof: with no reading before the switch the update goes on, and says it is unchecked" eval \
    'saup_said "1.5.15 -> 1.6.0 (unchecked: agy 1.5.15 read no quota on this login either)" && saup_installed 1.6.0'
  saup_home && saup_offer 1.6.0 good && printf '1.5.15\n1.6.0\n' > "$S/readable" && : > "$S/hang" && rm -f "$S/hung" || return 1
  saup_run y &
  pid=$!
  for _ in $(seq 100); do [ -e "$S/hung" ] && break; sleep 0.1; done
  pkill -TERM -P "$pid"
  wait "$pid"
  saup_t "proof: TERM while the new agy is being checked gives the old pin back" eval '[ -e "$S/hung" ] && saup_untouched'
  rm -f "$S/hang"
  ENG=""
}

saup_case_second() {
  local p
  saup_home && saup_offer 1.6.0 good && (umask 002 && saup_run y) && p=$(sed -n 's/^path=//p' "$H/.agents/gemini-agy") &&
    rm -rf "$STATE" "$H/.cache/gemini-worker/.locks" && saup_offer 1.7.0 good && (umask 002 && saup_run y)
  saup_t "a second update under umask 002 with no .locks: 1.7.0 pinned, 1.6.0 pruned" eval \
    'saup_installed 1.7.0 && [ ! -e "$p" ] && [ "$(compgen -G "$V/[0-9]*" | wc -l)" -eq 1 ]'
  saup_t "its files are private under umask 002: version dirs 700, agy 755, pin, state and lock 600" eval '
    d=$(sed -n "s/^path=//p" "$H/.agents/gemini-agy") && l="$H/.cache/gemini-worker/.locks" &&
    [ "$(stat -c %a "${d%/agy}" "$d" "$V" "$H/.agents/gemini-agy" "$STATE" "$l" "$l/.agy-update" |
      tr "\n" " ")" = "700 755 700 600 600 700 600 " ]'
}

# Ctrl-C at the prompt: SIGINT to the process group, as a terminal sends it; python restores SIGINT's default, which
# a non-interactive bash cannot.
saup_case_sigint() {
  local rc
  saup_home && saup_offer 1.6.0 good || return 1
  python3 - "$LIB" "$H" "$S/int" << 'PY'
import os, signal, subprocess, sys, time
lib, home, out = sys.argv[1:4]
r, w = os.pipe()
with open(out + ".err", "w") as err:
    p = subprocess.Popen(["/bin/bash", "-c", '(cd / && HOME="$1" && . "$2" && aup_run); echo "after $?" > "$3"', "_",
                          home, lib, out], stdin=r, stdout=subprocess.DEVNULL, stderr=err,
                         preexec_fn=lambda: (signal.signal(signal.SIGINT, signal.SIG_DFL), os.setsid()))
    seen = False
    for _ in range(100):
        time.sleep(0.1)
        if "Update now?" in open(out + ".err").read():
            seen = True
            break
    os.killpg(p.pid, signal.SIGINT)
    p.wait(timeout=20)
sys.exit(0 if seen else 3)
PY
  rc=$?
  saup_t "Ctrl-C at the prompt: the launcher goes on, nothing declined or installed" eval \
    "[ $rc -eq 0 ]"' && grep -qx "after 130" "$S/int" && ! grep -q declined "$STATE" && saup_untouched'
}

if ! saup_stubs || ! saup_fixtures; then
  echo "FAIL  fixture setup: stubs and archives"
  exit 1
fi
for c in yes declines cadence transport archive_cap refusals commit proof second sigint; do
  "saup_case_$c" || { echo "FAIL  $c: its setup failed"; FAIL=1; }
done
saup_t "curl's argv kept its shape in every call" test ! -e "$S/curl.bad"
exit "$FAIL"
