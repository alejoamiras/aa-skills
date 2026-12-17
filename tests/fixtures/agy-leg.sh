# shellcheck shell=bash
# Stages a stand-in for the Gemini review leg, for the smoke and for hand checks: no real agy, key or network.
# agy_stage <dir> <repo root> [sub] makes <dir> if missing, compiles tests/fixtures/agy-stub.ts and makes, under <dir>:
#   home  the stub pinned at bin/agy, the auth key, a stub key (AGY_CANARY), agy's settings file and stub.json, which
#         picks the stub's behaviour (by default one answer); every staged call runs with HOME set to it. With sub: the
#         auth subscription and a fake login (AGY_LOGIN) of mode 600 in its subscription home, and no key or settings;
#   tree  the leg's scripts, lib/agy-repo.sh, lib/models.*, lib/consult.sh, lib/director.sh and the launcher, beside
#         an engines/agy.ts that runs the repo's real run, consult, auth, usage and signin with that home. The real
#         engine takes its home from the passwd entry, never from HOME, so calling the repo's own scripts with a stub
#         HOME would still start the real agy with the real key.
#         Its bin/gemini-usage is a stand-in quota gate: home/gate holds its exit status on the first line and its stdout
#         after it (by default ok), and each call appends "gemini-usage <args> cwd=<dir> env=<names>" to home/gate.log.
# Sets AGY_HOME, AGY_RUN and AGY_RESUME; fails, with nothing set, if any step fails. The stub records each spawn as
# stub/<pid>.json in the run dir's private home, beside the message it read (<pid>.in.ndjson).
AGY_CANARY=AIzaQz1Rx2Sw3Tv4Uu5Vt6Ws7Xr8Yq9Zp0Ao1Bn2Cm3
# Two pieces for the engine to hide; letters, so no 5-character run of AGY_CANARY occurs in them.
AGY_LOGIN='{"access_token":"ya.LoginAccessPieceKiloLima","refresh_token":"1//LoginRefreshPieceMikeNovember"}'

agy_stage() {
  local dir root home tree sha sub
  mkdir -p -- "$1" && dir=$(cd -P -- "$1" && pwd -P) && root=$(cd -P -- "$2" && pwd -P) || return 1
  home="${dir}/home" tree="${dir}/tree/skills/gemini" sub="${dir}/home/.gemini-accounts/sub"
  mkdir -p -- "${home}/bin" "${home}/.agents" "${tree}/engines" "${tree}/scripts" "${dir}/tree/lib" || return 1
  bun build --compile --outfile "${home}/bin/agy" "${root}/tests/fixtures/agy-stub.ts" > /dev/null || return 1
  sha=$(sha256sum "${home}/bin/agy" | cut -d' ' -f1) || return 1
  { printf 'path=%s\nsha256=%s\nversion=1.5.15-stub\n' "${home}/bin/agy" "${sha}" > "${home}/.agents/gemini-agy" &&
    printf '%s\n' '{"script":[{"answer":"stub answer"},{"result":"SUCCESS","response":"stub answer"}]}' > "${home}/stub.json"; } || return 1
  if [[ ${3:-} == sub ]]; then
    { mkdir -p -- "${sub}/.gemini/antigravity-cli" && chmod 700 "${sub}" && printf 'subscription\n' > "${home}/.agents/gemini-auth" &&
      printf '%s\n' "${AGY_LOGIN}" > "${sub}/.gemini/antigravity-cli/antigravity-oauth-token" &&
      chmod 600 "${sub}/.gemini/antigravity-cli/antigravity-oauth-token"; } || return 1
  else
    { mkdir -p -- "${home}/.gemini/antigravity-cli" "${home}/.config/gemini" && printf 'key\n' > "${home}/.agents/gemini-auth" &&
      printf '{"modelProvider":"gemini"}\n' > "${home}/.gemini/antigravity-cli/settings.json" &&
      printf 'GEMINI_API_KEY=%s\n' "${AGY_CANARY}" > "${home}/.config/gemini/.env" && chmod 600 "${home}/.config/gemini/.env"; } || return 1
  fi
  chmod 600 "${home}/.agents/gemini-agy" "${home}/.agents/gemini-auth" || return 1
  cp -- "${root}/skills/gemini/engines/agy" "${tree}/engines/agy" &&
    cp -- "${root}/skills/gemini/scripts/run-agy.sh" "${root}/skills/gemini/scripts/resume-agy.sh" \
      "${root}/skills/gemini/scripts/leg-lib.sh" "${root}/skills/gemini/scripts/consult-lib.sh" "${tree}/scripts/" &&
    cp -- "${root}/lib/agy-repo.sh" "${root}/lib/models.sh" "${root}/lib/models.json" "${root}/lib/consult.sh" \
      "${root}/lib/director.sh" "${dir}/tree/lib/" || return 1
  mkdir -p -- "${dir}/tree/bin" && printf '0\nok: week 90%% left, 5h 90%% left\n' > "${home}/gate" || return 1
  # The names come from the exec-time environment, before bash adds its own.
  { printf '#!/usr/bin/env bash\nh=%q\n' "${home}" && cat << 'EOF'; } > "${dir}/tree/bin/gemini-usage" && chmod 755 "${dir}/tree/bin/gemini-usage" || return 1
printf 'gemini-usage %s cwd=%s env=%s\n' "$*" "$(pwd -P)" "$(tr '\0' '\n' < "/proc/$$/environ" | sed 's/=.*//' | sort | paste -sd, -)" >> "${h}/gate.log"
{ IFS= read -r rc; cat; } < "${h}/gate"
exit "${rc}"
EOF
  { printf 'const HOME = %s;\nimport { auth, consult, LIMITS, pump, type RunDeps, run, usage } from %s;\n' "$(jq -n --arg v "${home}" '$v')" \
    "$(jq -n --arg v "${root}/skills/gemini/engines/agy.ts" '$v')" && cat << 'EOF'; } > "${tree}/engines/agy.ts" || return 1
// The repo's real run, consult, auth, usage and signin with the staged home in place of the passwd home; every other
// dependency is the engine's own.
import { spawn } from "node:child_process";
import { writeSync } from "node:fs";

async function stdin(max: number): Promise<Buffer> {
  const parts: Buffer[] = [];
  let size = 0;
  for await (const chunk of process.stdin) {
    parts.push(chunk);
    size += chunk.length;
    if (size > max) break;
  }
  return Buffer.concat(parts);
}

const argv = process.argv.slice(2);
const deps: RunDeps = {
  home: HOME, uid: process.getuid?.() ?? -1, now: () => Date.now(),
  timers: { set: (fn, ms) => setTimeout(fn, ms), clear: (h) => clearTimeout(h as ReturnType<typeof setTimeout>) },
  limits: LIMITS, spawn: (file, args, opts) => spawn(file, args, opts),
  signals: (stop) => {
    for (const s of ["SIGINT", "SIGHUP", "SIGTERM"] as const) process.on(s, () => stop(s));
  },
  input: () => {},
  out: (line) => {
    try {
      writeSync(1, line + "\n");
    } catch {}
  },
  env: process.env, stdin, clock: () => performance.now(),
};
const once = argv[0] === "run" ? run : argv[0] === "consult" ? consult : argv[0] === "usage" ? usage : undefined;
process.exit(argv[0] === "auth" ? auth(argv.slice(1), deps) : argv[0] === "signin" ? await pump(argv, deps) : once ? await once(argv.slice(1), deps) : 2);
EOF
  # shellcheck disable=SC2034 # read by the sourcing script
  AGY_HOME="${home}" AGY_RUN="${tree}/scripts/run-agy.sh" AGY_RESUME="${tree}/scripts/resume-agy.sh"
}
