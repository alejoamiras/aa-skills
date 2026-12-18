# codex

Second-opinion consults from a different model family via the [Codex CLI](https://github.com/openai/codex). Used as the cross-model audit leg by [`blueprint`](../blueprint/) and [`harden`](../harden/), or standalone ("ask codex", "have codex review X").

Ships four helper scripts: `scripts/run-codex.sh` (fresh session — prompt file in, response + session ID out), `scripts/resume-codex.sh` (continue a captured session for follow-ups and rebuttals), `scripts/image-codex.sh` (generate or edit raster images through Codex's built-in `image_gen` tool — gpt-image-2 on the ChatGPT plan, no API key; spec file + output dir in, verified image paths out) and `scripts/writer-codex.sh` (a Codex session that edits one linked worktree for the session that starts it, a turn at a time; Linux only, see `SKILL.md`). Prompt files go through `mktemp`, sessions are resumed by explicit ID — never `--last`, never fixed shared paths, so parallel agents can't cross wires.

Invocation and effort conventions live in [`SKILL.md`](SKILL.md).

**Why scripts and not raw `codex exec` calls?** The Bash tool runs each command in a fresh shell — environment variables and shell state do **not** persist between calls. A multi-step pattern like "mktemp a dir, run codex, grep the log, resume later" is impossible to do safely across separate Bash calls without a global file. Earlier versions of this skill tried, and the workaround (fixed-path files like `/tmp/codex-dir-current.txt`) caused cross-contamination between concurrent Claude sessions.

The scripts do the whole flow in a single shell process — the per-invocation temp dir lives only inside that process. They print a structured trailer to stdout that you (Claude) read into the conversation transcript, which is the only "memory" that survives across Bash calls.
