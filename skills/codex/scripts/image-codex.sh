#!/usr/bin/env bash
# Generate (or edit) raster images through the Codex CLI's built-in image_gen
# tool (gpt-image-2 on the ChatGPT account — no OPENAI_API_KEY involved) and
# print a structured trailer for the caller.
#
# Usage: image-codex.sh <prompt-file> <out-dir> [effort] [model] [ref-image ...]
#   prompt-file  Required. The image spec: subject, style, size/aspect, exact
#                text (verbatim), avoid-list, and the filename(s) to save as.
#                One paragraph per asset when asking for several.
#   out-dir      Required. Directory the images land in (created if missing).
#                Codex's shell commands run there read-only; image_gen saves
#                each image itself, outside the sandbox, under
#                $CODEX_HOME/generated_images/<session id>/, and this script
#                copies the ones the reply names. A copy never replaces an
#                entry: a taken name gets a -v2 ... -v9 sibling.
#   effort       Optional. Defaults to codex.image.effort in lib/models.json:
#                the reasoning model only drives the image tool, so effort buys nothing.
#   model        Optional. Defaults to $CODEX_IMAGE_MODEL, else codex.image.model
#                in lib/models.json (a fast tier that reaches image_gen).
#   ref-image    Optional, repeatable. Local images attached to the prompt:
#                style references, or the edit target of an "edit" request.
#
# Env: CODEX_HOME  Optional. Codex's home, else ~/.codex; resolved and exported,
#                  so the copy step reads the generated_images Codex wrote.
#
# Output: progress on stderr, codex log redirected to a file. The last 6 lines
# of stdout are guaranteed to be:
#
#   CODEX_DIR=<absolute path>
#   SESSION_ID=<uuid or empty>
#   RESPONSE_FILE=<absolute path>
#   LOG_FILE=<absolute path>
#   OUT_DIR=<absolute path>
#   IMAGE_FILES=<';'-separated absolute paths of the copies; empty on failure>
#
# Exit codes: 0 at least one image saved (a refused reply line is a WARNING on
# stderr, so compare IMAGE_FILES with the request); 3 codex reported image
# generation unavailable; 4 no complete copy; anything else is codex's own exit status.
# Once codex has run every exit ends with the trailer; the script's own checks
# refuse with exit 2 and none, and a failure before codex runs prints none either.

set -euo pipefail
unset CDPATH   # `cd x && pwd -P` must print one path
# install.sh links the skill dir, so the repository's lib/ is reached through this file's physical dir. A skill dir
# copied out of the clone would reach whatever sits three levels up, so only a regular file of this user's is sourced.
CONSULT_LIB="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/../../../lib" 2> /dev/null && pwd -P)" || CONSULT_LIB=""
if [[ ! -O "$CONSULT_LIB" || ! -f "$CONSULT_LIB/consult.sh" || -L "$CONSULT_LIB/consult.sh" || ! -r "$CONSULT_LIB/consult.sh" ||
  ! -O "$CONSULT_LIB/consult.sh" ]]; then
  echo "ERROR: lib/consult.sh is missing, unreadable, a symlink or not yours: these scripts run from a clone of the repository" >&2
  exit 2
fi
# shellcheck source=SCRIPTDIR/../../../lib/consult.sh
. "$CONSULT_LIB/consult.sh"
consult_admit || exit 2
# A granted Gemini worker may start reviews, which only read; an image run writes files.
if ((CONSULT_GEMINI)); then
  echo "ERROR: under a Gemini worker no image run starts" >&2
  exit 2
fi
consult_mark

# Prints dir $1's physical path, or fails when it is no dir or that path holds a newline, which $( ) would strip.
img_phys() {
  local p
  p=$(cd -P -- "$1" 2> /dev/null && pwd -P && echo .) || return 1
  p=${p%.} && p=${p%$'\n'}
  [[ $p != *$'\n'* ]] && printf '%s' "$p"
}

# Strips ASCII controls but LF from reply diagnostics.
img_msg() {
  if (($#)); then printf '%s\n' "$1"; else cat; fi | LC_ALL=C tr -d '\000-\011\013-\037\177' >&2
}

# The 62 letters and digits written out, since a range or class can widen with the locale. IMG_B holds a real space
# and tab: inside brackets "\t" is a literal t.
IMG_N=ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 IMG_B=$' \t'
IMG_NAME="^[$IMG_N][$IMG_N._-]{0,99}\\.([pP][nN][gG]|[jJ][pP][eE]?[gG]|[wW][eE][bB][pP])\$"
IMG_LINE="^IMAGE=([^$IMG_B]+)[$IMG_B]+AS=([^$IMG_B]+)[$IMG_B]*\$"
img_kind() { case $1 in [pP][nN][gG]) echo png ;; [wW][eE][bB][pP]) echo webp ;; *) echo jpeg ;; esac; }

# Trusted: the session dir holds only this session's image tool output.
image_copy() {
  local home="${CODEX_HOME:-$HOME/.codex}" gen line src as stem ext dst v f rc msg names=" " copied=" " nn=0 nc=0
  if [[ ! $SID =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
    img_msg "WARNING: no session id in $LOG_FILE, so nothing is copied; image_gen saves under $home/generated_images"
    return 0
  fi
  gen=$home/generated_images/$SID
  if [[ -L $home/generated_images || -L $gen ]] || ! gen=$(img_phys "$gen"); then
    img_msg "WARNING: $home/generated_images/$SID is missing or a link, so nothing is copied"
    return 0
  fi
  # Listed rather than tested by name: a case-folding volume finds exec-1.png as EXEC-1.PNG, a second source.
  for f in "$gen"/*; do
    if [[ ${f##*/} =~ $IMG_NAME && -f $f && ! -L $f && -O $f ]]; then names="$names${f##*/} " nn=$((nn + 1)); fi
  done
  # Codex ends its reply with no newline: grep ends the last line for read. The loop runs in this shell, so IMAGE_FILES
  # reaches the trailer.
  while IFS= read -r line; do
    line=${line%$'\r'}
    [[ $line =~ $IMG_LINE ]] || { img_msg "WARNING: not an IMAGE=<file> AS=<name> line: $line"; continue; }
    src=${BASH_REMATCH[1]} as=${BASH_REMATCH[2]}
    # A path is compared as text, never entered: a dir the reply names could be a hung mount.
    if [[ $src == */* ]]; then
      case ${src%/*} in
        "$gen" | "${home%/}/generated_images/$SID") src=${src##*/} ;;
        *) img_msg "WARNING: not in this session's image dir: $line"; continue ;;
      esac
    fi
    # Quoted, " $src " matches literally, and the padding keeps an empty name out.
    [[ $names == *" $src "* ]] || { img_msg "WARNING: not an image this session saved: $line"; continue; }
    [[ $copied != *" $src "* ]] || { img_msg "WARNING: already copied: $line"; continue; }
    [[ $as =~ $IMG_NAME ]] || { img_msg "WARNING: not a plain image file name: $line (the image: $gen/$src)"; continue; }
    ext=${src##*.} stem=${as%.*}
    if [[ $(img_kind "${as##*.}") != $(img_kind "$ext") ]]; then
      img_msg "WARNING: $as is saved as $stem.$ext, the format image_gen wrote"
      as=$stem.$ext
    fi
    # noclobber still opens an existing FIFO or device (a link to /dev/null is claimed with 0, a FIFO blocks the open),
    # so a slot with any entry is skipped before the claim. One descriptor claims and fills, never reopening the entry
    # by name; without `command`, a failed claim ends the subshell with 1 in POSIX mode, and the cleanup below would
    # remove an entry that is not ours. A name taken meanwhile moves on to the next slot.
    dst=""
    for v in "" 2 3 4 5 6 7 8 9; do
      f=$OUT_DIR/$stem${v:+-v$v}.${as##*.}
      [[ -e $f || -L $f ]] && continue
      rc=0
      (set -C; command exec 3> "$f" || exit 9; cat -- "$gen/$src" >&3) 2> /dev/null || rc=$?
      ((rc == 9)) && [[ -e $f || -L $f ]] && continue
      dst=$f
      break
    done
    [[ -n $dst ]] || { img_msg "WARNING: $as and its -v2 to -v9 siblings all exist: not copied (the image: $gen/$src)"; continue; }
    case $rc in
      0) copied="$copied$src " nc=$((nc + 1)) IMAGE_FILES="${IMAGE_FILES:+$IMAGE_FILES;}$dst" ;;
      9) img_msg "WARNING: could not create $dst: not copied (the image: $gen/$src)" ;;
      *)
        msg="WARNING: copying $gen/$src to $dst failed"
        if rm -f -- "$dst" 2> /dev/null; then
          img_msg "$msg: removed it"
        else
          img_msg "$msg, and the partial copy could not be removed: $dst"
        fi
        ;;
    esac
  done < <(grep -E '^IMAGE=' "$RESPONSE_FILE" || true)
  ((nn == nc)) || img_msg "NOTE: $((nn - nc)) image(s) in $gen were not copied"
}

PROMPT_FILE="${1:-}" OUT_DIR="${2:-}"
[[ -n "$PROMPT_FILE" && -n "$OUT_DIR" ]] ||
  { echo "usage: image-codex.sh <prompt-file> <out-dir> [effort] [model] [ref-image ...]" >&2; exit 2; }
EFFORT="${3:-$(consult_model codex.image.effort)}" || exit 2
MODEL="${4:-${CODEX_IMAGE_MODEL:-$(consult_model codex.image.model)}}" || exit 2
shift 4 2>/dev/null || shift $#
REF_IMAGES=("$@")

if [[ ! -f "$PROMPT_FILE" ]]; then
  echo "ERROR: prompt file not found: $PROMPT_FILE" >&2
  exit 2
fi
for ref in ${REF_IMAGES[@]+"${REF_IMAGES[@]}"}; do
  if [[ ! -f "$ref" ]]; then
    echo "ERROR: reference image not found: $ref" >&2
    exit 2
  fi
done

# Checked before any dir is made.
if [[ -n ${CODEX_HOME:-} ]]; then
  consult_no_newline "$CODEX_HOME"
  CODEX_HOME=$(img_phys "$CODEX_HOME/") ||
    { echo "ERROR: CODEX_HOME is not a directory, or resolves to a path holding a newline: $CODEX_HOME" >&2; exit 2; }
  export CODEX_HOME
else
  unset CODEX_HOME
fi

# cd -P resolves only what exists, so the missing rest is appended to the resolved prefix: the tree checks and the launch
# use that one physical path.
while [[ $OUT_DIR == ?*/ ]]; do OUT_DIR=${OUT_DIR%/}; done
case /$OUT_DIR/ in */../*) echo "ERROR: $OUT_DIR holds a .. component: name the output dir without one" >&2; exit 2 ;; esac
consult_no_newline "$OUT_DIR"
TYPED=$OUT_DIR EXISTING=$OUT_DIR REST=""
while [[ ! -d $EXISTING ]]; do
  case ${EXISTING##*/} in . | "") ;; *) REST=${EXISTING##*/}${REST:+/$REST} ;; esac
  EXISTING=$(dirname -- "$EXISTING")
done
consult_codex_tree "$EXISTING"
OUT_DIR=${CODEX_TREE%/}${REST:+/$REST}
OUT_DIR=${OUT_DIR:-/}
# As typed and as resolved, in any letter case, since a filesystem may fold it.
case /$TYPED/$OUT_DIR/ in */.[cC][oO][dD][eE][xX]/*) echo "ERROR: $OUT_DIR runs through a .codex entry, which would configure Codex from the repository: refusing" >&2; exit 2 ;; esac
mkdir -p -- "$OUT_DIR"
consult_codex_tree "$OUT_DIR"
[[ $CODEX_TREE == "$OUT_DIR" ]] || { echo "ERROR: $OUT_DIR changed while it was made: refusing" >&2; exit 2; }

CODEX_DIR=$(consult_dir codex-img)
RESPONSE_FILE="$CODEX_DIR/response.md"
LOG_FILE="$CODEX_DIR/log.jsonl"
SESSION_ID_FILE="$CODEX_DIR/session_id"
FULL_PROMPT="$CODEX_DIR/prompt.md"

{
  echo "$CONSULT_MEMO"
  cat <<'EOF'
You are producing raster image assets. Use ONLY your built-in image generation tool (the `image_gen` capability, i.e. the $imagegen skill's default built-in mode). Never draw with code (no SVG, HTML/CSS, canvas, PIL, ImageMagick), never call an external API, and never use the CLI fallback script.

Rules:
- Run no shell command, and create, copy, move or delete no file: the caller copies each image you name out of the folder image_gen saves it in.
- One image_gen call per requested asset or variant. Inspect each result against the spec before you name it; regenerate at most once if it misses.
- Keep any quoted text verbatim. Respect every avoid-list item.
- Final reply, nothing else: one line per final image, in request order, `IMAGE=<file name image_gen saved it as, such as exec-....png> AS=<file name the request names>`. If the request names none, use `image-1.png`, `image-2.png`, ... A file name starts with a letter or digit, holds only letters, digits, `.`, `_` and `-`, and ends in .png, .jpg, .jpeg or .webp. If image generation is unavailable or refused, reply with the single line `IMAGEGEN_UNAVAILABLE=<one-sentence reason>`.

Request:
EOF
  cat "$PROMPT_FILE"
} > "$FULL_PROMPT"

IMAGE_ARGS=()
for ref in ${REF_IMAGES[@]+"${REF_IMAGES[@]}"}; do
  IMAGE_ARGS+=(-i "$ref")
done

echo "Running codex image generation (model=$MODEL, effort=$EFFORT, out=$OUT_DIR, refs=${#REF_IMAGES[@]})..." >&2
echo "Output dir: $CODEX_DIR" >&2

set +e
codex exec \
  --json \
  --sandbox read-only \
  -c 'approval_policy="never"' \
  -c 'approvals_reviewer="user"' \
  --ignore-rules \
  --skip-git-repo-check \
  -m "$MODEL" \
  -c "model_reasoning_effort=$EFFORT" \
  -C "$OUT_DIR" \
  ${IMAGE_ARGS[@]+"${IMAGE_ARGS[@]}"} \
  -o "$RESPONSE_FILE" \
  - < "$FULL_PROMPT" \
  > "$LOG_FILE" 2>&1
EXIT=$?
set -e

# The `thread.started` event carries the session id; stderr shares the log and can come first.
SID=$(grep -m 1 -oE '^\{"type":"thread\.started","thread_id":"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"' \
  "$LOG_FILE" 2> /dev/null | grep -oE '[0-9a-f-]{36}' || true)
printf '%s' "$SID" > "$SESSION_ID_FILE"

if [[ $EXIT -ne 0 ]]; then
  echo "ERROR: codex exec exited with status $EXIT" >&2
  echo "--- log tail ---" >&2
  tail -30 "$LOG_FILE" >&2
fi

IMAGE_FILES=""
if [[ -f "$RESPONSE_FILE" ]] && grep -qE '^IMAGEGEN_UNAVAILABLE=' "$RESPONSE_FILE"; then
  grep -E '^IMAGEGEN_UNAVAILABLE=' "$RESPONSE_FILE" | img_msg
  [[ $EXIT -eq 0 ]] && EXIT=3
fi
[[ $EXIT -eq 0 && -f "$RESPONSE_FILE" ]] && image_copy
if [[ $EXIT -eq 0 && -z "$IMAGE_FILES" ]]; then
  echo "ERROR: codex finished without saving any image (see $RESPONSE_FILE)" >&2
  EXIT=4
fi

consult_trailer CODEX "$CODEX_DIR" "$SID" "$RESPONSE_FILE" "$LOG_FILE"
echo "OUT_DIR=$OUT_DIR"
echo "IMAGE_FILES=$IMAGE_FILES"

exit $EXIT
