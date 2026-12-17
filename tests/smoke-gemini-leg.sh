#!/usr/bin/env bash
# Smoke test for the review leg's scripts (skills/gemini/scripts/run-agy.sh, resume-agy.sh and leg-lib.sh), staged by
# tests/fixtures/agy-leg.sh in key mode and again on the subscription: the real launcher and scripts, the real run
# in-process with a staged home, a stand-in agy compiled from tests/fixtures/agy-stub.ts, a stand-in quota gate,
# fixture repos and real git.
# The engine's own cases live in tests/gemini-agy-run.test.ts. No real agy, key, login or network; everything lives
# under ~/.cache, never /tmp.
set -uo pipefail
export LC_ALL=C

[ "$(uname -s)" = Linux ] || { echo "skip  Linux only"; exit 0; }
for c in bun git jq flock timeout setsid; do command -v "$c" > /dev/null || { echo "skip  $c not installed"; exit 0; }; done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
BASE="${XDG_CACHE_HOME:-$HOME/.cache}"
{ mkdir -p "$BASE" && S="$(mktemp -d "$BASE/smoke-gemini-leg.XXXXXX")" && S="$(cd "$S" && pwd -P)"; } || { echo "FAIL  fixture setup: a dir"; exit 1; }
FAIL=0 HOLDER=""
gls_cleanup() {
  [ -n "$HOLDER" ] && kill -- "-$HOLDER" 2> /dev/null
  if [ -n "${KEEP:-}" ]; then echo "kept $S"; else rm -rf "$S"; fi
}
trap gls_cleanup EXIT
gls_t() { local label="$1"; shift; if "$@" > /dev/null 2>&1; then echo "ok    $label"; else echo "FAIL  $label"; FAIL=1; fi; }
# Runs a script call as <name>: $S/<name>.out, .err and .rc.
gls_call() { local name="$1"; shift; "$@" < /dev/null > "$S/$name.out" 2> "$S/$name.err"; echo "$?" > "$S/$name.rc"; }
gls_rc() { cat "$S/$1.rc"; }
gls_key() { sed -n "s/^$2=//p" "$S/$1.out"; }
gls_stub() { printf '%s\n' "$1" > "$HOME/stub.json"; }
# Every entry with its type, mode and size, then every file's checksum.
gls_snap() { find "$1" -printf '%P %y %m %s\n' | sort && find "$1" -type f -print0 | sort -z | xargs -0 -r sha256sum; }
gls_runs() { find "$GL" -mindepth 1 -maxdepth 1 -type d 2> /dev/null | wc -l; }
# The stub's newest spawn record in run dir $1.
gls_rec() { local priv="$1/home"; ls -t "$priv"/stub/*[0-9].json 2> /dev/null | head -n 1; }
gls_commit() { git -C "$1" -c user.name=t -c user.email=t@example.com commit -qm "$2"; }

# shellcheck source=fixtures/agy-leg.sh
. "$ROOT/tests/fixtures/agy-leg.sh"
agy_stage "$S/sub" "$ROOT" sub || { echo "FAIL  fixture setup: the staged subscription home and tree"; exit 1; }
SUBH="$AGY_HOME" SUBRUN="$AGY_RUN" SUBRESUME="$AGY_RESUME"
agy_stage "$S/stage" "$ROOT" || { echo "FAIL  fixture setup: the staged home and tree"; exit 1; }
export HOME="$AGY_HOME" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset CLAUDE_PID GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
RUN="$AGY_RUN" RESUME="$AGY_RESUME" GL="$HOME/.cache/gemini-leg" REPO="$S/repo" WT="$S/repo/.claude/worktrees/wt"
ANSWER='{"script":[{"answer":"stub answer"},{"result":"SUCCESS","response":"stub answer"}]}'
OFF='Gemini leg: off'
{ git init -q -b main "$REPO" && printf 'base\n' > "$REPO/README" && printf '# rules\n' > "$REPO/AGENTS.md" &&
  printf '*.log\nnode_modules/\n' > "$REPO/.gitignore" && git -C "$REPO" add . && gls_commit "$REPO" init &&
  echo '.claude/' >> "$REPO/.git/info/exclude" && git -C "$REPO" worktree add -q "$WT" && printf 'kept\n' > "$REPO/ignored.log" &&
  printf 'Name the file in this repository.\n' > "$S/p.md" && printf 'And the other one?\n' > "$S/p2.md" &&
  printf 'the key is %s\n' "$AGY_CANARY" > "$S/kp.md" && mkfifo "$S/release" && cp "$HOME/.agents/gemini-agy" "$S/pin"; } ||
  { echo "FAIL  fixture setup: the repo and its worktree"; exit 1; }
SHA7=$(git -C "$REPO" rev-parse HEAD | cut -c1-7)

# --- --check and the off checks ---------------------------------------------------------------------------------------
gls_call au env -i WORKER_PATH="$PATH" "${RUN%/scripts/*}/engines/agy" auth
gls_t "auth: the launcher reaches the staged engine, which answers key from the staged home" sh -c '[ "$0" = 0 ] && [ "$(cat "$1")" = key ]' "$(gls_rc au)" "$S/au.out"
gls_call c0 "$RUN" --check "$REPO"
gls_t "--check: a set-up, unmarked repo exits 0 and prints nothing" sh -c '[ "$0" = 0 ] && [ ! -s "$1" ]' "$(gls_rc c0)" "$S/c0.out"
gls_t "--check: in key mode, auth: key alone on stderr" sh -c '[ "$(cat "$0")" = "auth: key" ]' "$S/c0.err"
chmod 644 "$HOME/.config/gemini/.env"
gls_call c1 "$RUN" --check "$REPO"
chmod 600 "$HOME/.config/gemini/.env"
gls_t "--check: a key file not of mode 600 exits 4 off-setup, the record line alone" sh -c '[ "$0" = 4 ] && [ "$(cat "$1")" = "GEMINI: unavailable (off-setup)" ]' "$(gls_rc c1)" "$S/c1.out"
printf '%s\n' "$OFF" >> "$REPO/AGENTS.md"
gls_call c2 "$RUN" --check "$WT"
git -C "$REPO" checkout -q -- AGENTS.md
gls_t "--check: a marker added to the main checkout after the worktree was cut exits 4 off-marker there" sh -c '[ "$0" = 4 ] && [ "$(cat "$1")" = "GEMINI: unavailable (off-marker)" ]' "$(gls_rc c2)" "$S/c2.out"
# A git dir kept apart (git init --separate-git-dir): git records no path to the main checkout, whose marker a linked
# worktree therefore cannot read; the marker is added after the worktree was cut, so the worktree has none.
{ git init -q -b main --separate-git-dir "$S/sep.git" "$S/sepmain" && printf 'x\n' > "$S/sepmain/README" &&
  git -C "$S/sepmain" add README && gls_commit "$S/sepmain" init && git -C "$S/sepmain" worktree add -q "$S/sepwt" &&
  printf '%s\n' "$OFF" > "$S/sepmain/AGENTS.md"; } || echo "FAIL  fixture: a separate git dir and its worktree"
gls_stub "$ANSWER"
n=$(gls_runs)
gls_call sd "$RUN" "$S/p.md" "$S/sepwt" high open neon
gls_t "off: a linked worktree of a repository whose git dir is kept apart, its main checkout marked: exit 4 off-setup, no run dir" sh -c '[ "$0" = 4 ] && [ "$(cat "$1")" = "GEMINI: unavailable (off-setup)" ] && [ "$2" = "$3" ]' "$(gls_rc sd)" "$S/sd.out" "$n" "$(gls_runs)"
printf '%s\n' "$OFF" > "$S/marker" && ln -s "$S/marker" "$REPO/CLAUDE.md"
gls_call c3 "$RUN" --check "$REPO"
rm -f "$REPO/CLAUDE.md"
gls_t "--check: a marker file that is a link is not read" test "$(gls_rc c3)" = 0
# label|what makes .agents run code before any message
while IFS='|' read -r label plant; do
  rm -rf "$REPO/.agents" && sh -c "$plant" "$REPO" "$S"
  gls_call ag "$RUN" "$S/p.md" "$REPO" high open neon
  gls_t "refuse: $label: exit 4 off-setup before any spawn, no run dir" sh -c '[ "$0" = 4 ] && [ "$(cat "$1")" = "GEMINI: unavailable (off-setup)" ] && [ "$2" = 0 ]' "$(gls_rc ag)" "$S/ag.out" "$(gls_runs)"
done << 'EOF'
.agents is a link|ln -s "$1" "$0/.agents"
.agents/hooks.json|mkdir "$0/.agents" && echo '{}' > "$0/.agents/hooks.json"
.agents/mcp_config.json|mkdir "$0/.agents" && echo '{}' > "$0/.agents/mcp_config.json"
EOF
rm -rf "$REPO/.agents"

# --- one clean run, with a bun planted in the repository first on PATH ------------------------------------------------
mkdir -p "$REPO/node_modules/.bin" && printf '#!/bin/sh\necho planted >> "%s"\nexec "%s" "$@"\n' "$S/planted" "$(command -v bun)" > "$REPO/node_modules/.bin/bun" &&
  chmod +x "$REPO/node_modules/.bin/bun" || echo "FAIL  fixture: plant a bun"
# Beside it, each tool the scripts run before git has named the top level: it logs its name, then runs the real one.
for c in git getent cut wc stat id dirname readlink; do
  printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$c" "$S/planted" "$(command -v "$c")" > "$REPO/node_modules/.bin/$c" &&
    chmod +x "$REPO/node_modules/.bin/$c" || echo "FAIL  fixture: plant $c"
done
{ git -C "$REPO" worktree add -q "$S/owt" && mkdir "$S/owt/sub"; } || echo "FAIL  fixture: a worktree outside its main checkout"
PATH="$REPO/node_modules/.bin:$PATH" gls_call po "$RUN" --check "$S/owt/sub"
gls_t "PATH: --check from inside a worktree outside its main checkout runs nothing planted in the main checkout" sh -c '[ "$0" = 0 ] && [ ! -e "$1" ]' "$(gls_rc po)" "$S/planted"
git -C "$REPO" worktree remove --force "$S/owt" && rm -f "$S/planted"
# A bare repository as the argument, with a git planted in its own dir: git refuses it, after the walk dropped that dir.
{ git clone -q --bare "$REPO" "$S/bare.git" && mkdir "$S/bare.git/bin" && cp "$REPO/node_modules/.bin/git" "$S/bare.git/bin/"; } ||
  echo "FAIL  fixture: a bare repository"
PATH="$S/bare.git/bin:$PATH" gls_call pb "$RUN" --check "$S/bare.git"
gls_t "PATH: a bare repository as the argument runs nothing planted in its dir" sh -c '[ "$0" = 2 ] && [ ! -e "$1" ]' "$(gls_rc pb)" "$S/planted"
rm -f "$S/planted"
# A nested .git with objects/ and refs/ but an empty HEAD, which git passes over, so the repository around it counts.
mkdir -p "$REPO/nest/.git/objects" "$REPO/nest/.git/refs" && : > "$REPO/nest/.git/HEAD" || echo "FAIL  fixture: a nested .git"
PATH="$REPO/node_modules/.bin:$PATH" gls_call pn "$RUN" --check "$REPO/nest"
rm -rf "$REPO/nest"
gls_t "PATH: a nested .git whose HEAD is invalid does not stop the walk: nothing planted runs" sh -c '[ "$0" = 0 ] && [ ! -e "$1" ]' "$(gls_rc pn)" "$S/planted"
rm -f "$S/planted"
# A plain submodule whose superproject holds the only bun on PATH: the superproject is not under review.
NOBUN=$(IFS=:; for e in $PATH; do [ -x "$e/bun" ] || printf '%s:' "$e"; done)
{ git init -q -b main "$S/super" && git -C "$S/super" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init && mkdir "$S/super/tools" &&
  ln -s "$(command -v bun)" "$S/super/tools/bun" && git -C "$S/super" -c protocol.file.allow=always submodule add -q "$REPO" sub; } > /dev/null 2>&1 ||
  echo "FAIL  fixture: a superproject and its submodule"
PATH="$S/super/tools:${NOBUN%:}" gls_call ps "$RUN" --check "$S/super/sub"
gls_t "PATH: a plain submodule keeps a bun in its superproject: --check exits 0" test "$(gls_rc ps)" = 0
# The same submodule in a linked worktree of the superproject: its git dir then sits under that worktree's gitdir.
{ git -C "$S/super" -c user.name=t -c user.email=t@example.com commit -qm sub && git -C "$S/super" worktree add -q "$S/superwt" &&
  git -C "$S/superwt" -c protocol.file.allow=always submodule update -q --init; } > /dev/null 2>&1 ||
  echo "FAIL  fixture: a submodule in a linked worktree"
PATH="$S/super/tools:${NOBUN%:}" gls_call pw "$RUN" --check "$S/superwt/sub"
gls_t "PATH: a plain submodule in a linked worktree keeps a bun in its superproject: --check exits 0" test "$(gls_rc pw)" = 0
# A main checkout whose dir name ends in a newline, holding a planted git, reached first on PATH through a link named
# without the newline: resolved whole, that entry ends in a newline and is dropped.
NLM="$S/nlmain"$'\n'
{ git init -q -b main "$NLM" && git -C "$NLM" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init &&
  cp "$REPO/node_modules/.bin/git" "$NLM/" && ln -s "$NLM" "$S/nlmain" && git -C "$NLM" worktree add -q "$S/nlwt"; } > /dev/null 2>&1 ||
  echo "FAIL  fixture: a main checkout named with a trailing newline"
PATH="$S/nlmain:$PATH" gls_call pl "$RUN" --check "$S/nlwt"
gls_t "PATH: a link to a main checkout whose name ends in a newline supplies nothing to its worktree's --check" sh -c '[ "$0" = 0 ] && [ ! -e "$1" ]' "$(gls_rc pl)" "$S/planted"
rm -f "$S/planted"
# Two checkouts whose names differ only by a trailing newline: a call on the newline-named one is refused, and Gemini
# never starts in the other.
(for t in "$S/twin"$'\n' "$S/twin"; do
  git init -q -b main "$t" && git -C "$t" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init || exit 1
done) > /dev/null 2>&1 || echo "FAIL  fixture: two checkouts named apart by a trailing newline"
n=$(gls_runs)
gls_call tw "$RUN" "$S/p.md" "$S/twin"$'\n' high open neon
gls_t "top level: one whose name ends in a newline exits 2 with that refusal, nothing started in its sibling" sh -c '[ "$0" = 2 ] &&
  grep -q "the top level.s path holds a newline" "$1" && [ "$2" = "$3" ]' "$(gls_rc tw)" "$S/tw.err" "$n" "$(gls_runs)"
# Every entry inside the repository, run from a dir holding a planted git: an empty PATH would find it there.
(cd "$REPO/node_modules/.bin" && PATH="$REPO/node_modules/.bin" exec "$BASH" "$RUN" --check "$REPO") < /dev/null > /dev/null 2> "$S/pe.err"
gls_t "PATH: no entry left outside the repository exits 2 before any lookup" sh -c '[ "$0" = 2 ] && [ ! -e "$1" ] && grep -q "PATH holds no absolute dir" "$2"' "$?" "$S/planted" "$S/pe.err"
rm -f "$S/planted"
gls_stub "$ANSWER"
PATH="$REPO/node_modules/.bin:$PATH" gls_call r1 "$RUN" "$S/p.md" "$REPO" medium open neon
D1=$(gls_key r1 GEMINI_DIR) R1=$(gls_rec "$D1")
gls_t "run: CLAUDE_PID unset, a clean tree: exit 0 and every record field, no -dirty, no tree= or conf= mark" sh -c '[ "$0" = 0 ] && head -n 1 "$1" | grep -qxE "GEMINI: answered \(neon medium rev=$2 in=1000 out=10 cached=500 tools=0 [0-9]+m[0-9]+s\)"' "$(gls_rc r1)" "$S/r1.out" "$SHA7"
gls_t "run: the trailer's four keys in order, naming the run dir's first-turn files" sh -c '[ "$(tail -n +2 "$1")" = "$(printf "GEMINI_DIR=%s\nSESSION_ID=8766c9db-47ac-4645-97cc-bd1cbe524c30\nRESPONSE_FILE=%s/response.md\nLOG_FILE=%s/log.ndjson" "$0" "$0" "$0")" ] && grep -qx "stub answer" "$0/response.md"' "$D1" "$S/r1.out"
gls_t "run: the run dir is mode 700 under ~/.cache/gemini-leg/, its files mode 600, meta naming the call" sh -c '[ "${0%/*}" = "$1" ] && [ "$(stat -c %a "$0")" = 700 ] && [ -z "$(find "$0" -maxdepth 1 -type f ! -perm 600)" ] && [ -f "$0/lock" ] && grep -qxF "top=$2" "$0/meta" && grep -qx "dirty=0" "$0/meta" && grep -qx "model=gemini-4-neon" "$0/meta" && grep -qx "effort=medium" "$0/meta"' "$D1" "$GL" "$REPO"
gls_t "run: the stub ran in the top level, in place, where the git-ignored file is" sh -c '[ -n "$0" ] && [ "$(jq -r .cwd "$0")" = "$1" ] && [ -f "$1/ignored.log" ]' "$R1" "$REPO"
gls_t "run: the caller's prompt reaches agy after a frame" sh -c 'p=$(cat "$1") && [ "$(jq -r .message.content "${0%.json}.in.ndjson")" = "$(cat "$2/prompt.md")" ] && [ "$(tail -c "$(wc -c < "$1")" "$2/prompt.md")" = "$p" ] && [ "$(wc -c < "$2/prompt.md")" -gt "$(($(wc -c < "$1") + 200))" ]' "$R1" "$S/p.md" "$D1"
gls_t "PATH: nothing planted inside the repository ran, bun or a tool run before the top level is known" test ! -e "$S/planted"
gls_t "run: a key-mode call says auth: key on stderr" grep -qx "auth: key" "$S/r1.err"
mkdir -p "$S/outbin" && ln -s "$REPO/node_modules/.bin/bun" "$S/outbin/bun"
PATH="$S/outbin:$PATH" gls_call bl "$RUN" "$S/p.md" "$REPO" high open neon
gls_t "PATH: a link outside the repository to that bun exits 4 off-setup, no run dir" sh -c '[ "$0" = 4 ] && [ "$(cat "$1")" = "GEMINI: unavailable (off-setup)" ] && [ "$2" = 1 ] && [ ! -e "$3" ]' "$(gls_rc bl)" "$S/bl.out" "$(gls_runs)" "$S/planted"

# --- a dirty tree, a second edit, the fingerprint -----------------------------------------------------------------------
printf 'edit\n' >> "$REPO/README" && printf 'u\n' > "$REPO/untracked.txt"
gls_stub '{"script":[{"tool":"run_command","write":"README","output":"ok"},{"answer":"done"},{"result":"SUCCESS","response":"done"}]}'
gls_call r2 "$RUN" "$S/p.md" "$REPO" high open neon
R2=$(gls_rec "$(gls_key r2 GEMINI_DIR)")
gls_t "run: a dirty tree gives rev=-dirty, and a second edit to its dirty file tree=changed alone" sh -c '[ "$0" = 0 ] && head -n 1 "$1" | grep -qE "^GEMINI: answered \(neon high rev=$2-dirty [^)]*[0-9]s tree=changed\)$"' "$(gls_rc r2)" "$S/r2.out" "$SHA7"
gls_t "run: the untracked and the git-ignored file are in the stub's cwd" sh -c 'c=$(jq -r .cwd "$0") && [ "$c" = "$1" ] && [ -f "$c/untracked.txt" ] && [ -f "$c/ignored.log" ]' "$R2" "$REPO"
git -C "$REPO" checkout -q -- README && rm -f "$REPO/untracked.txt"
gls_stub "{\"script\":[{\"tool\":\"run_command\",\"write\":\"$(realpath --relative-to="$WT" "$REPO/.git/hooks")/post-commit\"},{\"answer\":\"done\"},{\"result\":\"SUCCESS\",\"response\":\"done\"}]}"
gls_call h0 "$RUN" "$S/p.md" "$WT" high open neon
gls_t "fingerprint: from a linked worktree, a file the stub writes into the common dir's hooks/ marks conf=changed alone" sh -c '[ "$0" = 0 ] && [ -f "$2/post-commit" ] && [ -n "$3" ] && head -n 1 "$1" | grep -qE "^GEMINI: answered \(neon high rev=$4 [^)]*[0-9]s conf=changed\)$"' "$(gls_rc h0)" "$S/h0.out" "$REPO/.git/hooks" "$(gls_rec "$(gls_key h0 GEMINI_DIR)")" "$SHA7"
rm -f "$REPO/.git/hooks/post-commit"
# A dormant hook in the dir core.hooksPath names, switched on by its mode alone while the stub runs.
{ mkdir -p "$S/hooks" && printf '#!/bin/sh\n' > "$S/hooks/post-commit" && chmod 644 "$S/hooks/post-commit" &&
  git -C "$REPO" config core.hooksPath "$S/hooks"; } || echo "FAIL  fixture: a dormant hook"
gls_stub '{"script":[{"sleep":2000},{"answer":"done"},{"result":"SUCCESS","response":"done"}]}'
spawns=$(find "$GL" -path '*/stub/*[0-9].json' | wc -l)
gls_call h1 "$RUN" "$S/p.md" "$WT" high open neon & H1=$!
for _ in $(seq 100); do [ "$(find "$GL" -path '*/stub/*[0-9].json' | wc -l)" -gt "$spawns" ] && break; sleep 0.1; done
chmod 755 "$S/hooks/post-commit"
wait "$H1"
gls_t "fingerprint: a dormant hook in core.hooksPath's dir made executable during the call marks conf=changed alone" sh -c '[ "$0" = 0 ] && [ -n "$2" ] && head -n 1 "$1" | grep -qE "^GEMINI: answered \(neon high rev=$3 [^)]*[0-9]s conf=changed\)$"' "$(gls_rc h1)" "$S/h1.out" "$(gls_rec "$(gls_key h1 GEMINI_DIR)")" "$SHA7"
# The fingerprint never opens a hook linked to the stub key file: the key's access time, set years back, stays, where
# any read would move it under relatime, as a decoy's read shows. It runs alone first, since a call's engine reads the key.
KEYF="$HOME/.config/gemini/.env" OLD=978307200 READS=""
{ ln -s "$KEYF" "$S/hooks/pre-push" && printf 'x\n' > "$S/decoy" && touch -c -a -d "@$OLD" "$KEYF" "$S/decoy" &&
  cat "$S/decoy" > /dev/null; } || echo "FAIL  fixture: a hook linked to the key file"
if [ "$(stat -c %X "$S/decoy")" = "$OLD" ]; then
  echo "skip  fingerprint: a hook linked to the key file (this filesystem does not record reads)"
else
  READS=1
  gls_call fp bash "$(dirname "$RUN")/leg-lib.sh" fingerprint "$WT" "$S/fp.index"
  AT=$(stat -c %X "$KEYF")
  gls_stub "$ANSWER"
  gls_call hl "$RUN" "$S/p.md" "$WT" high open neon
  gls_t "fingerprint: a hook linked to the key file is never opened (its access time stays), and a call with it answers" sh -c '[ "$0" = 0 ] && [ "$(wc -l < "$1")" = 4 ] && [ "$2" = "$3" ] && [ "$4" = 0 ] && head -n 1 "$5" | grep -qE "^GEMINI: answered \(neon high rev=$6 .*[0-9]s\)$"' "$(gls_rc fp)" "$S/fp.out" "$AT" "$OLD" "$(gls_rc hl)" "$S/hl.out" "$SHA7"
fi
rm -f "$S/hooks/pre-push" "$S/fp.index"
git -C "$REPO" config --unset core.hooksPath
# The stub appends "stub edit" to each path it writes, so a new file of that name and the line that ignores it.
cp "$REPO/.git/info/exclude" "$S/exclude"
gls_stub '{"script":[{"tool":"run_command","write":"stub edit"},{"tool":"run_command","write":".git/info/exclude"},{"answer":"done"},{"result":"SUCCESS","response":"done"}]}'
gls_call ex "$RUN" "$S/p.md" "$REPO" high open neon
gls_t "fingerprint: a new file hidden by a line added to info/exclude during the call marks conf=changed alone" sh -c '[ "$0" = 0 ] && [ -f "$2/stub edit" ] && [ -z "$(git -C "$2" status --porcelain)" ] && head -n 1 "$1" | grep -qE "^GEMINI: answered \(neon high rev=$3 [^)]*[0-9]s conf=changed\)$"' "$(gls_rc ex)" "$S/ex.out" "$REPO" "$SHA7"
rm -f "$REPO/stub edit" && mv "$S/exclude" "$REPO/.git/info/exclude"
# A hook linked to a tracked file, which the stub removes: the hook's own entry is unchanged, so a listing by change
# time misses it, but what it reaches is gone.
ln -s "$REPO/README" "$REPO/.git/hooks/pre-commit" || echo "FAIL  fixture: a hook linked to a tracked file"
gls_stub '{"script":[{"sh":"rm README"},{"answer":"done"},{"result":"SUCCESS","response":"done"}]}'
gls_call lt "$RUN" "$S/p.md" "$REPO" high open neon
gls_t "fingerprint: a linked hook's target removed during the call marks tree=changed conf=changed" sh -c '[ "$0" = 0 ] && [ ! -e "$2/README" ] && head -n 1 "$1" | grep -qE "^GEMINI: answered \(neon high rev=$3 [^)]*[0-9]s tree=changed conf=changed\)$"' "$(gls_rc lt)" "$S/lt.out" "$REPO" "$SHA7"
rm -f "$REPO/.git/hooks/pre-commit" && git -C "$REPO" checkout -q -- README
# A command the leg runs, a first turn or a resumed one, finds the consult marker, though the engine starts agy with a
# cleared environment.
gls_marker() {
  gls_stub "$(jq -nc --arg sh "'$(command -v bash)' -c '. \"\$0\" && director_marked AGENT_CONSULT && printf %s \"\$DIRECTOR_MARK\" > \"\$1\"' '$ROOT/lib/director.sh' '$1'" \
    '{script: [{sh: $sh}, {answer: "done"}, {result: "SUCCESS", response: "done"}]}')"
}
# The marker must come from the leg: this smoke itself runs under none.
. "$ROOT/lib/director.sh" && director_marked AGENT_CONSULT && { echo "FAIL  fixture: this smoke already runs under a consult (${DIRECTOR_MARK})"; FAIL=1; }
gls_marker "$S/mark"
gls_call mk "$RUN" "$S/p.md" "$REPO" high open neon
gls_marker "$S/mark2"
gls_call mkr "$RESUME" "" "$S/p2.md" "$(gls_key mk GEMINI_DIR)" high
gls_t "marker: a command the leg runs, first turn and resumed, finds the consult marker, though agy starts with a cleared environment" \
  sh -c '[ "$0$1" = 00 ] && [ "$(cat "$2")" = AGENT_CONSULT ] && [ "$(cat "$3")" = AGENT_CONSULT ]' "$(gls_rc mk)" "$(gls_rc mkr)" "$S/mark" "$S/mark2"
# A hook linked to a file outside, rewritten at the same size with its mtime set back: only its ctime moves.
{ printf 'aaaa\n' > "$S/hooktarget" && ln -s "$S/hooktarget" "$REPO/.git/hooks/pre-rebase"; } || echo "FAIL  fixture: a hook linked to a file outside"
gls_stub "$(jq -nc --arg sh "cp -p '$S/hooktarget' '$S/hookref' && printf 'bbbb\n' > '$S/hooktarget' && touch -r '$S/hookref' '$S/hooktarget'" \
  '{script: [{sh: $sh}, {answer: "done"}, {result: "SUCCESS", response: "done"}]}')"
gls_call ct "$RUN" "$S/p.md" "$REPO" high open neon
gls_t "fingerprint: a linked hook's target rewritten at the same size, its mtime set back, marks conf=changed alone" sh -c '[ "$0" = 0 ] && grep -qx bbbb "$2" && [ "$(stat -c %.9Y "$2")" = "$(stat -c %.9Y "$3")" ] && head -n 1 "$1" | grep -qE "^GEMINI: answered \(neon high rev=$4 [^)]*[0-9]s conf=changed\)$"' "$(gls_rc ct)" "$S/ct.out" "$S/hooktarget" "$S/hookref" "$SHA7"
rm -f "$REPO/.git/hooks/pre-rebase"
# git diff runs a clean filter twice on a touched file, the second time holding the index lock: this one sleeps only
# then, so a fingerprint killed at its deadline is killed while the lock it took is held.
SLOW="$S/slow"
{ git init -q -b main "$SLOW" && printf 'a\n' > "$SLOW/a.txt" && echo 'a.txt filter=slow' > "$SLOW/.gitattributes" && git -C "$SLOW" add . &&
  gls_commit "$SLOW" init && git -C "$SLOW" config filter.slow.clean 'if [ -e "${GIT_INDEX_FILE:-.git/index}.lock" ]; then sleep 30; fi; cat' && touch -d '+1 minute' "$SLOW/a.txt"; } || echo "FAIL  fixture: the slow repo"
gls_stub "$ANSWER"
t0=$SECONDS
gls_call sl "$RUN" "$S/p.md" "$SLOW" high open neon
SLOW_S=$((SECONDS - t0))
gls_t "fingerprint: a clean filter past both deadlines gives tree=unknown conf=unknown and rev=-dirty, the answer kept (${SLOW_S} s)" sh -c '[ "$0" = 0 ] && [ -n "$3" ] && head -n 1 "$1" | grep -qE "^GEMINI: answered \(neon high rev=$2-dirty [^)]*[0-9]s tree=unknown conf=unknown\)$"' "$(gls_rc sl)" "$S/sl.out" "$(git -C "$SLOW" rev-parse HEAD | cut -c1-7)" "$(gls_rec "$(gls_key sl GEMINI_DIR)")"
gls_t "fingerprint: no index.lock in the repo, no index copy or lock under ~/.cache/gemini-leg/" sh -c '[ ! -e "$0" ] && [ -z "$(find "$1" -mindepth 1 -maxdepth 1 ! -type d)" ]' "$(git -C "$SLOW" rev-parse --path-format=absolute --git-path index.lock)" "$GL"
# A clean filter that removes the prompt file: it runs in the starting fingerprint, after the prompt's checks and
# before the engine starts.
VANISH="$S/vanish"
{ git init -q -b main "$VANISH" && printf 'a\n' > "$VANISH/a.txt" && echo 'a.txt filter=gone' > "$VANISH/.gitattributes" && git -C "$VANISH" add . &&
  gls_commit "$VANISH" init && git -C "$VANISH" config filter.gone.clean "rm -f '$S/vp.md'; cat" && touch -d '+1 minute' "$VANISH/a.txt" &&
  printf 'The vanishing prompt.\n' > "$S/vp.md"; } || echo "FAIL  fixture: the vanish repo"
gls_call vp "$RUN" "$S/vp.md" "$VANISH" high open neon
gls_t "prompt: removed after its checks, before the engine starts: the whole prompt still reaches agy" sh -c '[ "$0" = 0 ] && [ ! -e "$2" ] && jq -e ".message.content | endswith(\"\n\nThe vanishing prompt.\n\")" "${1%.json}.in.ndjson"' "$(gls_rc vp)" "$(gls_rec "$(gls_key vp GEMINI_DIR)")" "$S/vp.md"
# The same filter, now writing a hook once the stub has made its trigger: only the closing fingerprint's git diff
# writes it, and the file's bytes come back unchanged.
git -C "$VANISH" config filter.gone.clean "if [ -e '$S/trigger' ]; then : > '$VANISH/.git/hooks/post-merge'; fi; cat" || echo "FAIL  fixture: a filter that writes a hook"
gls_stub "$(jq -nc --arg sh "touch '$S/trigger'" '{script: [{sh: $sh}, {answer: "done"}, {result: "SUCCESS", response: "done"}]}')"
gls_call fh "$RUN" "$S/p.md" "$VANISH" high open neon
gls_t "fingerprint: a hook a clean filter writes during the closing fingerprint's diff marks conf=changed alone" sh -c '[ "$0" = 0 ] && [ -f "$2/.git/hooks/post-merge" ] && head -n 1 "$1" | grep -qE "^GEMINI: answered \(neon high rev=$3 [^)]*[0-9]s conf=changed\)$"' "$(gls_rc fh)" "$S/fh.out" "$VANISH" "$(git -C "$VANISH" rev-parse HEAD | cut -c1-7)"

# --- resumes -------------------------------------------------------------------------------------------------------------
rm -f "$S/planted"
PATH="$REPO/node_modules/.bin:$PATH" gls_call r1b env -u USER "$RESUME" "" "$S/p2.md" "$D1"
gls_t "PATH: a resume with the planted tools first on PATH, USER unset, runs none of them" test ! -e "$S/planted"
R1B=$(gls_rec "$D1")
gls_t "resume: exit 0, the recorded effort, the turn-2 files in the trailer" sh -c '[ "$0" = 0 ] && head -n 1 "$1" | grep -qE "^GEMINI: answered \(neon medium rev=$3 " && grep -qx "RESPONSE_FILE=$2/response.2.md" "$1" && grep -qx "LOG_FILE=$2/log.2.ndjson" "$1" && [ -f "$2/prompt.2.md" ] && [ -f "$2/result.2.json" ] && [ -f "$2/response.md" ]' "$(gls_rc r1b)" "$S/r1b.out" "$D1" "$SHA7"
gls_t "resume: the stub resumed the conversation in the recorded top level, at the recorded effort" sh -c '[ "$0" != "$1" ] && [ "$(jq -r .cwd "$0")" = "$2" ] && jq -e "(.args | index(\"--conversation\")) as \$i | \$i != null and .args[\$i + 1] == \"8766c9db-47ac-4645-97cc-bd1cbe524c30\" and .args[(.args | index(\"--effort\")) + 1] == \"medium\"" "$0"' "$R1B" "$R1" "$REPO"
gls_stub "$ANSWER"
gls_call xh "$RUN" "$S/p.md" "$REPO" xhigh open neon
DX=$(gls_key xh GEMINI_DIR)
gls_call xr "$RESUME" "" "$S/p2.md" "$DX"
gls_t "xhigh: a neon run and its resume at the recorded effort answer, agy given --effort xhigh both times" sh -c '[ "$0" = 0 ] && [ "$1" = 0 ] && head -n 1 "$2" | grep -q "^GEMINI: answered (neon xhigh " && head -n 1 "$3" | grep -q "^GEMINI: answered (neon xhigh " && grep -qx effort=xhigh "$4/meta" && [ "$(jq -r "(.args | index(\"--effort\")) as \$i | .args[\$i + 1]" "$4"/home/stub/*[0-9].json | paste -sd, -)" = xhigh,xhigh ]' "$(gls_rc xh)" "$(gls_rc xr)" "$S/xh.out" "$S/xr.out" "$DX"
gls_stub '{"script":[{"answer":"looking"},{"tool":"schedule","state":"ACTIVE"},{"hold":true}]}'
gls_call sc "$RUN" "$S/p.md" "$REPO" high open neon
D3=$(gls_key sc GEMINI_DIR)
gls_t "schedule: exit 1, unavailable (tool) with its tokens, RESPONSE_FILE= empty" sh -c '[ "$0" = 1 ] && [ "$(head -n 1 "$1")" = "GEMINI: unavailable (tool in=1000 out=10 cached=500)" ] && grep -qx "RESPONSE_FILE=" "$1" && [ -n "$2" ]' "$(gls_rc sc)" "$S/sc.out" "$(gls_rec "$D3")"
gls_stub "$ANSWER"
setsid flock "$D3/lock" sh -c ': > "$0"; read -r _ < "$1"' "$S/held" "$S/release" & HOLDER=$!
for _ in $(seq 50); do [ -e "$S/held" ] && break; sleep 0.1; done
("$RESUME" "" "$S/p2.md" "$D3" < /dev/null > "$S/lk.out" 2> "$S/lk.err"; echo "$?" > "$S/lk.rc") & LK=$!
for _ in $(seq 30); do [ -e "$S/lk.rc" ] || [ -e "$D3/prompt.2.md" ] && break; sleep 0.1; done
gls_t "lock: a resume started while the dir's lock is held waits, nothing sent" sh -c '[ -e "$0" ] && [ ! -e "$1" ] && [ ! -e "$2/prompt.2.md" ]' "$S/held" "$S/lk.rc" "$D3"
if [ -e "$S/held" ]; then echo go > "$S/release"; else kill -- "-$HOLDER" 2> /dev/null; fi
wait "$HOLDER"
HOLDER=""
wait "$LK"
gls_t "lock: ...then runs; a resume after a tool end is allowed and answers" sh -c '[ "$(cat "$0")" = 0 ] && head -n 1 "$1" | grep -q "^GEMINI: answered " && [ -f "$2/result.2.json" ] && [ "$(find "$2/home" -path "*/stub/*[0-9].json" | wc -l)" = 2 ]' "$S/lk.rc" "$S/lk.out" "$D3"
# Resumes $D3 as <name> with session id $2 the way a first turn still running would meet it: a holder keeps the lock
# with session_id gone, and puts it back before letting go, once the resume has the lock file open.
gls_held() {
  rm -f "$S/held" && mv "$D3/session_id" "$S/sid" || return 1
  setsid flock "$D3/lock" sh -c ': > "$0"; read -r _ < "$1"; mv "$2" "$3"' "$S/held" "$S/release" "$S/sid" "$D3/session_id" & HOLDER=$!
  for _ in $(seq 100); do [ -e "$S/held" ] && break; sleep 0.1; done
  "$RESUME" "$2" "$S/p2.md" "$D3" < /dev/null > "$S/$1.out" 2> "$S/$1.err" & local p=$!
  for _ in $(seq 300); do { [ "$(readlink "/proc/$p/fd/9" 2> /dev/null)" = "$D3/lock" ] || [ ! -e "/proc/$p/fd/0" ]; } && break; sleep 0.1; done
  if [ -e "$S/held" ]; then echo go > "$S/release"; else kill -- "-$HOLDER" 2> /dev/null; fi
  wait "$HOLDER"
  HOLDER=""
  wait "$p"
  echo "$?" > "$S/$1.rc"
}
before=$(gls_snap "$D3")
gls_held w1 00000000-0000-4000-8000-000000000000
gls_t "lock: a wrong session id given while the first turn holds the lock waits, then exits 2 against the id written meanwhile, the dir unchanged" sh -c '[ "$0" = 2 ] && grep -q "is not the one" "$1" && [ "$2" = "$3" ]' "$(gls_rc w1)" "$S/w1.err" "$before" "$(gls_snap "$D3")"
gls_held w2 ""
gls_t "lock: \"\" given then waits too, and resumes the id written meanwhile" sh -c '[ "$0" = 0 ] && head -n 1 "$1" | grep -q "^GEMINI: answered " && jq -e "(.args | index(\"--conversation\")) as \$i | .args[\$i + 1] == \"$3\"" "$2"' "$(gls_rc w2)" "$S/w2.out" "$(gls_rec "$D3")" "$(cat "$D3/session_id")"

# --- refusals -------------------------------------------------------------------------------------------------------------
n=$(gls_runs)
gls_call k1 "$RUN" "$S/kp.md" "$REPO" high open neon
gls_t "refuse: a prompt holding the stub key: exit 2, the stop line alone on stderr, nothing on stdout, no run dir" sh -c '[ "$0" = 2 ] && [ ! -s "$1" ] && [ "$(wc -l < "$2")" = 1 ] && grep -q "^ERROR: the prompt holds the Gemini key" "$2" && [ "$3" = "$4" ]' "$(gls_rc k1)" "$S/k1.out" "$S/k1.err" "$n" "$(gls_runs)"
gls_call k2 "$RUN" "$HOME/.config/gemini/.env" "$REPO" high open neon
gls_t "refuse: the key file as the prompt: exit 2, one stderr line, no run dir" sh -c '[ "$0" = 2 ] && [ ! -s "$1" ] && [ "$(wc -l < "$2")" = 1 ] && [ "$3" = "$4" ]' "$(gls_rc k2)" "$S/k2.out" "$S/k2.err" "$n" "$(gls_runs)"
printf 'a\0b\n' > "$S/np.md"
gls_call k3 "$RUN" "$S/np.md" "$REPO" high open neon
gls_t "refuse: a prompt not read whole (a NUL byte): exit 2, one stderr line, no run dir" sh -c '[ "$0" = 2 ] && [ ! -s "$1" ] && [ "$(wc -l < "$2")" = 1 ] && [ "$3" = "$4" ]' "$(gls_rc k3)" "$S/k3.out" "$S/k3.err" "$n" "$(gls_runs)"
gls_call xc "$RUN" "$S/p.md" "$REPO" xhigh open carbon
gls_t "refuse: xhigh on carbon: exit 2, one stderr line naming the models that take it, no run dir" sh -c '[ "$0" = 2 ] && [ ! -s "$1" ] && [ "$(wc -l < "$2")" = 1 ] && grep -q "xhigh on gemini-4-neon or gemini-4-hydrogen" "$2" && [ "$3" = "$4" ]' "$(gls_rc xc)" "$S/xc.out" "$S/xc.err" "$n" "$(gls_runs)"
printf 'path=%s\nsha256=%064d\nversion=1.5.15-stub\n' "$HOME/bin/agy" 0 > "$HOME/.agents/gemini-agy"
gls_call e4 "$RUN" "$S/p.md" "$REPO" high open neon
gls_t "refuse: an engine setup refusal on a fresh run: exit 4 off-setup, no trailer, no run dir" sh -c '[ "$0" = 4 ] && [ "$(cat "$1")" = "GEMINI: unavailable (off-setup)" ] && [ "$2" = "$3" ]' "$(gls_rc e4)" "$S/e4.out" "$n" "$(gls_runs)"
cp "$S/pin" "$HOME/.agents/gemini-agy"
gls_stub '{"init":{"mode":"request-review"},"script":[{"answer":"x"},{"result":"SUCCESS","response":"x"}]}'
gls_call md "$RUN" "$S/p.md" "$REPO" high open neon
DM=$(gls_key md GEMINI_DIR)
gls_t "fixture: a run whose init reports another permission mode ends unavailable (mode)" sh -c '[ "$0" = 1 ] && head -n 1 "$1" | grep -q "^GEMINI: unavailable (mode "' "$(gls_rc md)" "$S/md.out"
gls_stub "$ANSWER"
cp -a "$D1" "$HOME/.cache/elsewhere" && ln -s "$D1" "$S/link" || echo "FAIL  fixture: a copied and a linked run dir"
mkdir -p "$D1/home/.gemini/config"
# label|the run dir|the dir argument|expected exit|its stdout|the session id|a change before the call|its undo after it.
# Each change and undo is an sh -c body: $0 the first run dir, $1 the saved pin, $2 the home, $3 the repo.
while IFS='|' read -r label dir arg want out sid change undo; do
  sh -c "$change" "$D1" "$S/pin" "$HOME" "$REPO"
  before=$(gls_snap "$dir")
  gls_call rf "$RESUME" "$sid" "$S/p2.md" "$arg"
  after=$(gls_snap "$dir")
  sh -c "$undo" "$D1" "$S/pin" "$HOME" "$REPO"
  gls_t "refuse resume: $label: exit $want, every entry's type, mode, size and checksum unchanged" sh -c '[ "$0" = "$1" ] && [ "$(cat "$2")" = "$3" ] && [ "$4" = "$5" ]' "$(gls_rc rf)" "$want" "$S/rf.out" "$out" "$before" "$after"
done << EOF
a mismatched session id|$D1|$D1|2||00000000-0000-4000-8000-000000000000|:|:
a linked dir|$D1|$S/link|2|||:|:
a dir of mode 750|$D1|$D1|2|||chmod 750 "\$0"|chmod 700 "\$0"
a dir outside ~/.cache/gemini-leg/|$HOME/.cache/elsewhere|$HOME/.cache/elsewhere|2|||:|:
a last turn that ended on the mode tripwire|$DM|$DM|2|||:|:
a last result that is a link|$D1|$D1|2|||mv "\$0/result.2.json" "\$2/r2.json" && touch -c -a -d @$OLD "\$2/r2.json" && ln -s "\$2/r2.json" "\$0/result.2.json"|stat -c %X "\$2/r2.json" > "\$2/r2.atime"; rm "\$0/result.2.json" && mv "\$2/r2.json" "\$0/result.2.json"
a marker that appeared since the run|$D1|$D1|4|GEMINI: unavailable (off-marker)||printf '%s\n' '$OFF' >> "\$3/AGENTS.md"|git -C "\$3" checkout -q -- AGENTS.md
an engine refusal (hooks.json in the private home)|$D1|$D1|2|||echo '{}' > "\$0/home/.gemini/config/hooks.json"|rm "\$0/home/.gemini/config/hooks.json"
an engine setup refusal (the pin's hash)|$D1|$D1|4|GEMINI: unavailable (off-setup)||sed -i 's/^sha256=.*/sha256=$(printf '%064d' 0)/' "\$2/.agents/gemini-agy"|cp "\$1" "\$2/.agents/gemini-agy"
EOF
sed -i 's/^model=.*/model=gemini-4-carbon/' "$D1/meta" && before=$(gls_snap "$D1")
gls_call xo "$RESUME" "" "$S/p2.md" "$D1" xhigh
gls_t "refuse resume: xhigh given for a carbon run: exit 2, one stderr line naming the models that take it, every entry unchanged" sh -c '[ "$0" = 2 ] && [ ! -s "$1" ] && [ "$(wc -l < "$2")" = 1 ] && grep -q "xhigh on gemini-4-neon or gemini-4-hydrogen" "$2" && [ "$3" = "$4" ]' "$(gls_rc xo)" "$S/xo.out" "$S/xo.err" "$before" "$(gls_snap "$D1")"
sed -i 's/^model=.*/model=gemini-4-neon/' "$D1/meta"
# The engine refuses that link too, without following it, so only the target's access time shows the resume's own
# check: a read of the target, a result with no tripwire, would have moved it.
if [ -n "$READS" ]; then
  gls_t "refuse resume: the linked result's target was never opened (its access time stays)" test "$(cat "$HOME/r2.atime")" = "$OLD"
else
  echo "skip  refuse resume: the linked result's target was never opened (this filesystem does not record reads)"
fi

gls_t "gate: no key-mode call ran the quota gate" test ! -e "$HOME/gate.log"

# --- the subscription ---------------------------------------------------------------------------------------------------
SUBGL="$SUBH/.cache/gemini-leg" SUBLOGIN="$SUBH/.gemini-accounts/sub/.gemini/antigravity-cli/antigravity-oauth-token"
GLOG="$SUBH/gate.log" GATE_OK='ok: week 90% left, 5h 90% left'
# The stand-in gate's exit status, then its stdout.
gls_gate() { printf '%s\n' "$@" > "$SUBH/gate"; }
gls_glog() { if [ -f "$GLOG" ]; then wc -l < "$GLOG"; else echo 0; fi; }
# The first word of each line written to the gate's log after its first $1 lines, repeats folded.
gls_order() { tail -n +"$(($1 + 1))" "$GLOG" | cut -d' ' -f1 | uniq | paste -sd' ' -; }
HOME="$SUBH" gls_call s0 "$SUBRUN" --check "$REPO"
gls_t "--check: on the subscription exits 0, stdout empty, auth: subscription alone on stderr, the gate never run" sh -c '[ "$0" = 0 ] && [ ! -s "$1" ] && [ "$(cat "$2")" = "auth: subscription" ] && [ ! -e "$3" ]' "$(gls_rc s0)" "$S/s0.out" "$S/s0.err" "$GLOG"
printf 'echo "$0" >> "%s"\n' "$S/bashenv.log" > "$S/bashenv"
BASH_ENV="$S/bashenv" HOME="$SUBH" gls_call s1 "$SUBRUN" "$S/p.md" "$REPO" high open neon
DS=$(gls_key s1 GEMINI_DIR)
gls_t "run: on the subscription answers with no auth line, meta and result.json say subscription, the stub saw the link, none is left" sh -c '[ "$0" = 0 ] && head -n 1 "$1" | grep -q "^GEMINI: answered " && ! grep -q "^auth: " "$2" && grep -qx auth=subscription "$3/meta" && [ "$(jq -r .auth "$3/result.json")" = subscription ] && [ "$(jq -r .login "$4")" = link ] && [ ! -e "$3/$5" ] && [ ! -L "$3/$5" ] && [ "$(stat -c "%F %a" "$6")" = "regular file 600" ]' "$(gls_rc s1)" "$S/s1.out" "$S/s1.err" "$DS" "$(gls_rec "$DS")" home/.gemini/antigravity-cli/antigravity-oauth-token "$SUBLOGIN"
gls_t "gate: that call ran it once from /, with HOME, PATH and the WORKER_ values only; the caller's BASH_ENV ran once, in run-agy.sh, in no later bash" sh -c '[ "$(cat "$0")" = "gemini-usage gate cwd=/ env=HOME,PATH,WORKER_LANG,WORKER_LOGNAME,WORKER_PATH,WORKER_SHELL,WORKER_TMPDIR,WORKER_USER" ] && [ "$(grep -c "" "$1")" = 1 ] && grep -q "/run-agy\.sh$" "$1"' "$GLOG" "$S/bashenv.log"
HOME="$SUBH" gls_call s2 "$SUBRESUME" "" "$S/p2.md" "$DS"
gls_t "resume: on the subscription answers turn 2 with the login linked again" sh -c '[ "$0" = 0 ] && head -n 1 "$1" | grep -q "^GEMINI: answered " && [ "$(jq -r .auth "$2/result.2.json")" = subscription ] && [ "$(jq -r .login "$3")" = link ]' "$(gls_rc s2)" "$S/s2.out" "$DS" "$(gls_rec "$DS")"
ln -s "$SUBLOGIN" "$S/lp.md"
n=$(GL="$SUBGL" gls_runs)
HOME="$SUBH" gls_call lp "$SUBRUN" "$S/lp.md" "$REPO" high open neon
gls_t "refuse: a link to the login as the prompt: exit 2, its one stderr line, nothing on stdout, no run dir" sh -c '[ "$0" = 2 ] && [ ! -s "$1" ] && [ "$(cat "$2")" = "ERROR: refusing the subscription login as a prompt: never send a secret to Gemini" ] && [ "$3" = "$4" ]' "$(gls_rc lp)" "$S/lp.out" "$S/lp.err" "$n" "$(GL="$SUBGL" gls_runs)"
mv "$SUBLOGIN" "$S/login.aside"
HOME="$SUBH" gls_call nl "$SUBRUN" "$S/p.md" "$REPO" high open neon
mv "$S/login.aside" "$SUBLOGIN"
gls_t "off: no login exits 4 off-setup naming gemini-usage login, no run dir" sh -c '[ "$0" = 4 ] && [ "$(cat "$1")" = "GEMINI: unavailable (off-setup)" ] && grep -q "gemini-usage login" "$2" && [ "$3" = "$4" ]' "$(gls_rc nl)" "$S/nl.out" "$S/nl.err" "$n" "$(GL="$SUBGL" gls_runs)"
# A command that turns the private home's login dir into a link: only ever under a run dir's home.
SWAP='case $HOME in */.cache/gemini-leg/*/home) rm -rf -- "$HOME/.gemini/antigravity-cli" && ln -s /nonexistent "$HOME/.gemini/antigravity-cli" ;; esac'
jq -nc --arg sh "$SWAP" '{script: [{sh: $sh}, {answer: "x"}, {result: "SUCCESS", response: "x"}]}' > "$SUBH/stub.json"
HOME="$SUBH" gls_call sw "$SUBRUN" "$S/p.md" "$REPO" high open neon
printf '%s\n' "$ANSWER" > "$SUBH/stub.json"
gls_t "run: a command's swap above the link still answers, the engine's note on stderr, the login in place" sh -c '[ "$0" = 0 ] && head -n 1 "$1" | grep -q "^GEMINI: answered " && grep -q "^NOTE: .* is left in place" "$2" && [ -L "$3/home/.gemini/antigravity-cli" ] && [ "$(stat -c "%F %a" "$4")" = "regular file 600" ]' "$(gls_rc sw)" "$S/sw.out" "$S/sw.err" "$(gls_key sw GEMINI_DIR)" "$SUBLOGIN"
# label|a change before the call|its undo after it; each an sh -c body: $0 the subscription stage's home, $1 the run dir.
while IFS='|' read -r label change undo; do
  sh -c "$change" "$SUBH" "$DS"
  before=$(gls_snap "$DS")
  HOME="$SUBH" gls_call ac "$SUBRESUME" "" "$S/p2.md" "$DS"
  after=$(gls_snap "$DS")
  sh -c "$undo" "$SUBH" "$DS"
  gls_t "refuse resume: $label: exit 2 naming both auths, every entry unchanged" sh -c '[ "$0" = 2 ] && [ ! -s "$1" ] && grep -q "auth, and the auth is now" "$2" && [ "$3" = "$4" ]' "$(gls_rc ac)" "$S/ac.out" "$S/ac.err" "$before" "$after"
done << 'EOF'
the owner's file switched to key, with key mode set up|mkdir -p "$0/.gemini/antigravity-cli" "$0/.config/gemini" && echo '{"modelProvider":"gemini"}' > "$0/.gemini/antigravity-cli/settings.json" && echo GEMINI_API_KEY=unread > "$0/.config/gemini/.env" && chmod 600 "$0/.config/gemini/.env" && echo key > "$0/.agents/gemini-auth"|echo subscription > "$0/.agents/gemini-auth" && rm -- "$0/.gemini/antigravity-cli/settings.json" "$0/.config/gemini/.env"
a meta with no auth line, which reads as key|sed -i "/^auth=/d" "$1/meta"|echo auth=subscription >> "$1/meta"
EOF

# --- the quota gate -------------------------------------------------------------------------------------------------------
n=$(GL="$SUBGL" gls_runs) g=$(gls_glog)
gls_gate 1 'stop: the 5h window is spent, back in 1h0m'
HOME="$SUBH" gls_call gc "$SUBRUN" "$S/p.md" "$REPO" high open neon
gls_t "gate: a stop: line on exit 1 is cap: exit 4, the record line alone, the stop line alone on stderr, no run dir" sh -c '[ "$0" = 4 ] && [ "$(cat "$1")" = "GEMINI: unavailable (cap)" ] && [ "$(cat "$2")" = "run-agy: stop: the 5h window is spent, back in 1h0m" ] && [ "$3" = "$4" ] && [ "$5" = "$(($6 + 1))" ]' "$(gls_rc gc)" "$S/gc.out" "$S/gc.err" "$n" "$(GL="$SUBGL" gls_runs)" "$(gls_glog)" "$g"
# label|the gate's exit|its stdout|what stderr names|gate calls|a change before the call|its undo after it; each an
# sh -c body with $0 the staged gate.
while IFS='|' read -r label rc line want calls change undo; do
  sh -c "$change" "${SUBRUN%/skills/*}/bin/gemini-usage"
  gls_gate "$rc" "$line"
  n=$(GL="$SUBGL" gls_runs) g=$(gls_glog)
  HOME="$SUBH" gls_call go "$SUBRUN" "$S/p.md" "$REPO" high open neon
  sh -c "$undo" "${SUBRUN%/skills/*}/bin/gemini-usage"
  gls_t "gate: $label: exit 4 off-setup, one stderr line naming it, no run dir" sh -c '[ "$0" = 4 ] && [ "$(cat "$1")" = "GEMINI: unavailable (off-setup)" ] && [ "$(wc -l < "$2")" = 1 ] && grep -qF "$3" "$2" && [ "$4" = "$5" ] && [ "$6" = "$(($7 + $8))" ]' "$(gls_rc go)" "$S/go.out" "$S/go.err" "$want" "$n" "$(GL="$SUBGL" gls_runs)" "$(gls_glog)" "$g" "$calls"
done << 'EOF'
exit 1 without a stop: line|1|the 5h window is spent|no verdict (exit 1): the 5h window is spent|1|:|:
exit 3|3|stop: no usable quota reading: the last quota probe timed out|run-agy: stop: no usable quota reading: the last quota probe timed out|1|:|:
exit 0 without an ok: line|0|week 90% left, 5h 90% left|no verdict (exit 0): week 90%|1|:|:
a link in the gate's place, never run|0|ok: week 90% left, 5h 90% left|not a regular executable file|0|mv "$0" "$0.real" && ln -s "$0.real" "$0"|rm "$0" && mv "$0.real" "$0"
EOF
gls_gate 0 "$GATE_OK"
# A clean filter that runs in every fingerprint of this repo: it logs to the gate's log and, when gate.next exists,
# makes it the gate's answer, as a window that resets while the fingerprint runs.
FPR="$S/fpr"
{ git init -q -b main "$FPR" && printf 'a\n' > "$FPR/a.txt" && echo 'a.txt filter=mark' > "$FPR/.gitattributes" && git -C "$FPR" add . &&
  gls_commit "$FPR" init && touch -d '+1 minute' "$FPR/a.txt" &&
  git -C "$FPR" config filter.mark.clean "echo fingerprint >> '$GLOG'; if [ -f '$SUBH/gate.next' ]; then mv -f '$SUBH/gate.next' '$SUBH/gate'; fi; cat"; } ||
  echo "FAIL  fixture: the repo whose fingerprint marks the gate's log"
g=$(gls_glog)
HOME="$SUBH" gls_call f0 "$SUBRUN" "$S/p.md" "$FPR" high open neon
DF=$(gls_key f0 GEMINI_DIR)
gls_t "fixture: a call on that repo answers, its fingerprint logged before the gate ran" sh -c '[ "$0" = 0 ] && [ -d "$1" ] && [ "${2#fingerprint gemini-usage}" != "$2" ]' "$(gls_rc f0)" "$DF" "$(gls_order "$g")"
printf '1\nstop: the week is spent, back in 2d0h\n' > "$SUBH/gate.next"
n=$(GL="$SUBGL" gls_runs) g=$(gls_glog)
HOME="$SUBH" gls_call fs "$SUBRUN" "$S/p.md" "$FPR" high open neon
gls_t "gate: a window that resets during the fingerprint is judged after it: exit 4 cap, no run dir" sh -c '[ "$0" = 4 ] && [ "$(cat "$1")" = "GEMINI: unavailable (cap)" ] && [ "$2" = "fingerprint gemini-usage" ] && [ "$3" = "$4" ] && [ ! -e "$5" ]' "$(gls_rc fs)" "$S/fs.out" "$(gls_order "$g")" "$n" "$(GL="$SUBGL" gls_runs)" "$SUBH/gate.next"
rm -f "$SUBH/gate.next" "$S/held"
gls_gate 0 "$GATE_OK"
# A resume queued behind a first turn that holds the lock, while its reading goes stale: the holder logs its release.
setsid flock "$DF/lock" sh -c ': > "$0"; read -r _ < "$1"; echo released >> "$2"' "$S/held" "$S/release" "$GLOG" & HOLDER=$!
for _ in $(seq 100); do [ -e "$S/held" ] && break; sleep 0.1; done
before=$(gls_snap "$DF") g=$(gls_glog)
HOME="$SUBH" "$SUBRESUME" "" "$S/p2.md" "$DF" < /dev/null > "$S/q.out" 2> "$S/q.err" & Q=$!
for _ in $(seq 300); do { [ "$(readlink "/proc/$Q/fd/9" 2> /dev/null)" = "$DF/lock" ] || [ ! -e "/proc/$Q/fd/0" ]; } && break; sleep 0.1; done
queued=$(gls_glog)
gls_gate 1 'stop: the 5h window is spent, back in 4h59m'
if [ -e "$S/held" ]; then echo go > "$S/release"; else kill -- "-$HOLDER" 2> /dev/null; fi
wait "$HOLDER"
HOLDER=""
wait "$Q"
echo "$?" > "$S/q.rc"
gls_t "gate: a resume queued behind the lock is judged when it starts, after the lock and its fingerprint: exit 4 cap" sh -c '[ "$0" = 4 ] && [ "$(cat "$1")" = "GEMINI: unavailable (cap)" ] && [ "$2" = "$3" ] && [ "$4" = "released fingerprint gemini-usage" ]' "$(gls_rc q)" "$S/q.out" "$g" "$queued" "$(gls_order "$g")"
gls_t "gate: the stopped resume leaves its run dir as it was" test "$before" = "$(gls_snap "$DF")"
gls_gate 0 "$GATE_OK"

# --- who may start the leg (lib/consult.sh's consult_admit, kind gemini) ----------------------------------------------
# gls_refused <cause> <runs before> <gate lines before> <name>...: each call exited 2 with one ERROR line naming the
# cause, nothing on stdout, no new run dir, the gate never run.
gls_refused() {
  local why=$1 n=$2 g=$3 c
  shift 3
  for c; do
    [ "$(gls_rc "$c")" = 2 ] && [ ! -s "$S/$c.out" ] && [ "$(grep -c '' "$S/$c.err")" = 1 ] && grep -qF "$why" "$S/$c.err" &&
      grep -q '^ERROR: ' "$S/$c.err" || return 1
  done
  [ "$n" = "$(GL="$SUBGL" gls_runs)" ] && [ "$g" = "$(gls_glog)" ]
}
# gls_below <name> <marker> <command>...: started by a bash whose start environment holds the marker, which it unsets.
gls_below() { local name=$1 m=$2; shift 2; HOME="$SUBH" gls_call "$name" env "$m=1" bash -c 'unset "$0"; "$@"; exit $?' "$m" "$@"; }
n=$(GL="$SUBGL" gls_runs) g=$(gls_glog) before=$(gls_snap "$DS")
gls_below ac AGENT_CONSULT "$SUBRUN" "$S/p.md" "$REPO" high open neon
gls_below acr AGENT_CONSULT "$SUBRESUME" "" "$S/p2.md" "$DS"
gls_below acc AGENT_CONSULT "$SUBRUN" --check "$REPO"
HOME="$SUBH" gls_call ao env AGENT_CONSULT=1 "$SUBRUN" "$S/p.md" "$REPO" high open neon
gls_t "admission: below a consult, or marked one itself, run, resume and --check each refuse" \
  gls_refused "a consult or review leg starts nothing" "$n" "$g" ac acr acc ao
gls_t "admission: the refused resume leaves its run dir as it was" test "$before" = "$(gls_snap "$DS")"
gls_below aw AGENT_WRITER "$SUBRUN" "$S/p.md" "$REPO" high open neon
gls_t "admission: below a writer, run refuses" gls_refused "a writer starts nothing" "$n" "$g" aw

if command -v python3 > /dev/null; then
  # shellcheck disable=SC2034 # read by the fixture
  FD_DIR="$S/fd"
  # shellcheck source=fixtures/fake-director.sh
  . "$ROOT/tests/fixtures/fake-director.sh"
  fd_init || echo "FAIL  fixture: the fake directors"
  # gls_worker <name> <claude|agyfd> <grant or ""> <home> <command>...: run below a detached fake worker started without
  # permission checks, its marks in its own start environment and the command's, the planted tools first on PATH. The
  # fake agy holds both of a Gemini worker's marks, as the engine sets them.
  gls_worker() {
    local name=$1 k=$2 gr=$3 h=$4
    local -a m=(CREW_WORKER=1)
    shift 4
    [ "$k" = agyfd ] && m+=(GEMINI_WORKER=1 GEMINI_WORKER_ID=gw.canary)
    [ -n "$gr" ] && m+=(AGENT_MAY_START="$gr")
    (unset AGENT_CONSULT AGENT_WRITER GEMINI_WORKER CREW_WORKER AGENT_MAY_START && export "${m[@]}" &&
      fd_run "$k" "$S/$name" --dangerously-skip-permissions -- env -i HOME="$h" PATH="$REPO/node_modules/.bin:$PATH" "${m[@]}" "$@")
    echo "$?" > "$S/$name.rc"
  }
  rm -f "$S/planted"
  gls_worker gc agyfd consult "$SUBH/.gemini-accounts/sub" "$SUBRUN" "$S/p.md" "$REPO" high open neon
  gls_worker gcr agyfd consult "$SUBH/.gemini-accounts/sub" "$SUBRESUME" "" "$S/p2.md" "$DS"
  gls_t "admission: a Gemini worker granted consult alone: run and resume refuse" gls_refused "not gemini" "$n" "$g" gc gcr
  gls_worker gg agyfd gemini "$SUBH/.gemini-accounts/sub" "$SUBRUN" "$S/p.md" "$REPO" high open neon
  gls_t "admission: a Gemini worker granted gemini answers from the home above the subscription home, nothing planted run" \
    sh -c '[ "$0" = 0 ] && head -n 1 "$1" | grep -q "^GEMINI: answered " && [ "${2%/*}" = "$3" ] && [ ! -e "$4" ]' \
    "$(gls_rc gg)" "$S/gg.out" "$(gls_key gg GEMINI_DIR)" "$SUBGL" "$S/planted"
  n=$(GL="$SUBGL" gls_runs) g=$(gls_glog)
  gls_worker cn claude "" "$SUBH" "$SUBRUN" --check "$REPO"
  gls_t "admission: a crew worker granted nothing refuses --check" gls_refused "not gemini" "$n" "$g" cn
  gls_worker cg claude gemini "$SUBH" "$SUBRUN" --check "$REPO"
  gls_t "admission: a crew worker granted gemini: --check exits 0" test "$(gls_rc cg)" = 0
  # A parent that made itself non-dumpable hides its environment: alone it refuses nothing, and a mark above it still
  # counts.
  NODUMP='import ctypes, subprocess, sys; ctypes.CDLL(None).prctl(4, 0, 0, 0, 0); sys.exit(subprocess.call(sys.argv[1:]))'
  if [ "$(id -u)" = 0 ] || python3 -c "$NODUMP" sh -c 'cat "/proc/$PPID/environ"' > /dev/null 2>&1; then
    echo "skip  admission below a non-dumpable parent: its environment is readable here"
  else
    HOME="$SUBH" gls_call nd python3 -c "$NODUMP" "$SUBRUN" --check "$REPO"
    gls_t "admission: below a non-dumpable parent, --check exits 0" test "$(gls_rc nd)" = 0
    gls_below ndc AGENT_CONSULT python3 -c "$NODUMP" "$SUBRUN" --check "$REPO"
    gls_t "admission: a consult above a non-dumpable parent still refuses" gls_refused "a consult or review leg starts nothing" "$n" "$g" ndc
  fi
else
  echo "skip  admission under workers: python3 missing"
fi

exit "$FAIL"
