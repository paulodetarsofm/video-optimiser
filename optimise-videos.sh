#!/usr/bin/env bash
# optimise-videos.sh
#
# macOS-friendly, resumable batch video optimiser (screen share / course recordings).
# Compatible with the default macOS Bash 3.2 (no associative arrays, no mapfile).
#
# Features:
# - Mirrors folder structure into "<INPUT_DIR> (optimised)"
# - Resumable via a state file stored in the output root
# - Does NOT modify originals
#
# Encoding defaults (tuned for screen share / slides):
# - Video: H.265 (libx265), CRF=21, preset=fast
# - Audio: AAC 128k
#
# Available x265 presets:
#   ultrafast, superfast, veryfast, faster, fast, medium, slow, slower, veryslow, placebo
#
# Notes:
# - Faster presets = faster encoding, usually a bit larger file for the same CRF
# - "placebo" is typically not worth it (very slow for tiny gains)

set -u
IFS=$'\n\t'

print_usage() {
  cat <<'USAGE'
Usage:
  npm run process -- "/ABSOLUTE/PATH/TO/INPUT_DIR"
  optimise-videos.sh "/ABSOLUTE/PATH/TO/INPUT_DIR"

Optional flags:
  --crf <number>         Default: 21
  --preset <name>        Default: fast
                         Available (x265): ultrafast, superfast, veryfast, faster,
                                          fast, medium, slow, slower, veryslow, placebo
  --audio-bitrate <rate> Default: 128k
  --max-width <px>       Default: 1920
  --max-height <px>      Default: 1080
  --dry-run              Print what would be done, without running ffmpeg
  --no-faststart         Do not add -movflags +faststart
  -h, --help             Show help

Examples:
  npm run process -- "/Volumes/SSD/Course/Videos"
  npm run process -- "/Volumes/SSD/Course/Videos" --preset medium
  npm run process -- "/Volumes/SSD/Course/Videos" --crf 22 --preset fast
  optimise-videos.sh "/Volumes/SSD/Course/Videos"
  optimise-videos.sh "/Volumes/SSD/Course/Videos" --preset medium
  optimise-videos.sh "/Volumes/SSD/Course/Videos" --crf 22 --preset fast
USAGE
}

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "Error: required command not found: $1" >&2
    exit 1
  fi
}

# ----------------------------
# Args
# ----------------------------
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" || "${1:-}" == "" ]]; then
  print_usage
  exit 0
fi

INPUT_DIR="$1"
shift

CRF="21"
PRESET="fast"
AUDIO_BITRATE="128k"
MAX_W="1920"
MAX_H="1080"
DRY_RUN="0"
FASTSTART="1"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --crf) CRF="${2:-}"; shift 2 ;;
    --preset) PRESET="${2:-}"; shift 2 ;;
    --audio-bitrate) AUDIO_BITRATE="${2:-}"; shift 2 ;;
    --max-width) MAX_W="${2:-}"; shift 2 ;;
    --max-height) MAX_H="${2:-}"; shift 2 ;;
    --dry-run) DRY_RUN="1"; shift 1 ;;
    --no-faststart) FASTSTART="0"; shift 1 ;;
    *) echo "Unknown option: $1" >&2; print_usage; exit 2 ;;
  esac
done

if [[ ! -d "$INPUT_DIR" ]]; then
  echo "Error: INPUT_DIR does not exist or is not a directory: $INPUT_DIR" >&2
  exit 1
fi

# Make absolute path
INPUT_DIR="$(cd "$INPUT_DIR" && pwd)"

OUTPUT_DIR="${INPUT_DIR} (optimised)"

require_cmd ffmpeg
require_cmd find
require_cmd sort
require_cmd mkdir
require_cmd dirname
require_cmd awk
require_cmd wc
require_cmd date
require_cmd mktemp
require_cmd tr
require_cmd grep

# State/log files live in the output root
mkdir -p "$OUTPUT_DIR"

STATE_FILE="${OUTPUT_DIR}/.optimise-state.tsv"
ERROR_LOG="${OUTPUT_DIR}/.optimise-errors.log"

touch "$STATE_FILE"
touch "$ERROR_LOG"

# Build a list of OK relative paths (for resume), one per line.
OK_LIST="$(mktemp -t optimise-oklist.XXXXXX)"
awk -F'\t' '$2=="OK"{print $1}' "$STATE_FILE" | sort -u > "$OK_LIST"

# Discover input videos (customise extensions here if needed)
LIST_FILE="$(mktemp -t optimise-filelist.XXXXXX)"
find "$INPUT_DIR" -type f \(   -iname "*.mp4" -o -iname "*.mov" -o -iname "*.mkv" -o -iname "*.m4v" \) -print0 | sort -z > "$LIST_FILE"

# Count NUL separators to get total
TOTAL="$(tr -cd '\0' < "$LIST_FILE" | wc -c | awk '{print $1}')"

if [[ "$TOTAL" -eq 0 ]]; then
  echo "No video files found in: $INPUT_DIR"
  rm -f "$OK_LIST" "$LIST_FILE" >/dev/null 2>&1 || true
  exit 0
fi

echo "Input : $INPUT_DIR"
echo "Output: $OUTPUT_DIR"
echo "Files : $TOTAL"
echo "CRF=$CRF preset=$PRESET audio=$AUDIO_BITRATE max=${MAX_W}x${MAX_H}"
echo

# Helper: compute relative path
relpath() {
  local target="$1"
  # Remove INPUT_DIR prefix + leading slash
  local rel="${target#$INPUT_DIR/}"
  echo "$rel"
}

# Helper: safe path for output (always mp4 container)
outpath_for_rel() {
  local rel="$1"
  local dir
  dir="$(dirname "$rel")"
  local base
  base="$(basename "$rel")"

  # strip extension
  local name="${base%.*}"

  if [[ "$dir" == "." ]]; then
    echo "${name}.mp4"
  else
    echo "${dir}/${name}.mp4"
  fi
}

# Helper: check if output exists and is non-empty
is_good_output() {
  local out_file="$1"
  if [[ -f "$out_file" ]]; then
    # Non-empty file size check
    local size
    size="$(wc -c < "$out_file" | awk '{print $1}')"
    if [[ "$size" -gt 1024 ]]; then
      return 0
    fi
  fi
  return 1
}

# Scale filter:
# - Only downscale if larger than MAX_W/MAX_H
# - Preserve aspect ratio
# - Lanczos for crisp text
SCALE_FILTER="scale=w='min(${MAX_W},iw)':h='min(${MAX_H},ih)':force_original_aspect_ratio=decrease:flags=lanczos"

FASTSTART_ARGS=()
if [[ "$FASTSTART" == "1" ]]; then
  FASTSTART_ARGS=(-movflags +faststart)
fi

# Process sequentially (predictable order; easy to resume)
SUCCESS=0
SKIPPED=0
FAILED=0
INDEX=0

# Read NUL-delimited list safely (handles spaces/unicode)
while IFS= read -r -d '' file; do
  INDEX=$((INDEX+1))

  rel="$(relpath "$file")"

  # If previously marked OK, skip
  if grep -Fxq "$rel" "$OK_LIST"; then
    echo "[$INDEX/$TOTAL] SKIP (state): $rel"
    SKIPPED=$((SKIPPED+1))
    continue
  fi

  out_rel="$(outpath_for_rel "$rel")"
  out_file="${OUTPUT_DIR}/${out_rel}"

  # If output already exists and looks good, mark OK and skip
  if is_good_output "$out_file"; then
    echo "[$INDEX/$TOTAL] SKIP (exists): $rel"
    printf "%s\tOK\t%s\t%s\n" "$rel" "$out_rel" "$(date -u +"%Y-%m-%dT%H:%M:%SZ")" >> "$STATE_FILE"
    echo "$rel" >> "$OK_LIST"
    SKIPPED=$((SKIPPED+1))
    continue
  fi

  mkdir -p "$(dirname "$out_file")"

  echo "[$INDEX/$TOTAL] ENCODE: $rel"

  if [[ "$DRY_RUN" == "1" ]]; then
    echo "  -> $out_rel"
    SUCCESS=$((SUCCESS+1))
    printf "%s\tOK\t%s\t%s\n" "$rel" "$out_rel" "$(date -u +"%Y-%m-%dT%H:%M:%SZ")" >> "$STATE_FILE"
    echo "$rel" >> "$OK_LIST"
    continue
  fi

  # Encode
  # - libx265 + CRF is ideal for screen recordings / slides
  # - -tag:v hvc1 improves macOS/QuickTime compatibility
  # - Tries to preserve thumbnail/cover art when present as a 2nd video stream (v:1)
  # - Audio is transcoded to AAC (reasonable bitrate)
  # - If ffmpeg fails, we log and keep going. Re-run resumes automatically.
  if ffmpeg -hide_banner -loglevel error -stats -nostdin \
    -i "$file" \
    -map 0:v:0 -map 0:a? -map 0:v:1? \
    -filter:v:0 "$SCALE_FILTER" \
    -c:v:0 libx265 -preset "$PRESET" -crf "$CRF" \
    -tag:v:0 hvc1 \
    -c:v:1 copy -disposition:v:1 attached_pic \
    -c:a aac -b:a "$AUDIO_BITRATE" \
    -map_metadata 0 -map_chapters 0 \
    "${FASTSTART_ARGS[@]}" \
    "$out_file"
  then
    if is_good_output "$out_file"; then
      SUCCESS=$((SUCCESS+1))
      printf "%s\tOK\t%s\t%s\n" "$rel" "$out_rel" "$(date -u +"%Y-%m-%dT%H:%M:%SZ")" >> "$STATE_FILE"
      echo "$rel" >> "$OK_LIST"
    else
      FAILED=$((FAILED+1))
      echo "$(date -u +"%Y-%m-%dT%H:%M:%SZ")\tEMPTY_OUTPUT\t$rel" >> "$ERROR_LOG"
      printf "%s\tFAIL\t%s\t%s\n" "$rel" "$out_rel" "$(date -u +"%Y-%m-%dT%H:%M:%SZ")" >> "$STATE_FILE"
      rm -f "$out_file" >/dev/null 2>&1 || true
    fi
  else
    FAILED=$((FAILED+1))
    echo "$(date -u +"%Y-%m-%dT%H:%M:%SZ")\tFFMPEG_ERROR\t$rel" >> "$ERROR_LOG"
    printf "%s\tFAIL\t%s\t%s\n" "$rel" "$out_rel" "$(date -u +"%Y-%m-%dT%H:%M:%SZ")" >> "$STATE_FILE"
    rm -f "$out_file" >/dev/null 2>&1 || true
  fi

  echo
done < "$LIST_FILE"

rm -f "$OK_LIST" "$LIST_FILE" >/dev/null 2>&1 || true

echo "Done."
echo "  Success : $SUCCESS"
echo "  Skipped : $SKIPPED"
echo "  Failed  : $FAILED"
echo
echo "State file : $STATE_FILE"
echo "Error log  : $ERROR_LOG"

if [[ "$FAILED" -gt 0 ]]; then
  exit 3
fi
