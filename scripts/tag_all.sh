#!/usr/bin/env bash
# Run tag.py on every image in INPUT_DIR and save each JSON response to
# OUTPUT_DIR as <image>.ann.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAG_PY="$SCRIPT_DIR/tag.py"

usage() {
    cat <<EOF
Usage: $(basename "$0") [-f|--force] [-h|--help] [INPUT_DIR] [OUTPUT_DIR]

Run tag.py on every image in INPUT_DIR (default: cropped_tags) and save each
JSON response to OUTPUT_DIR (default: same as INPUT_DIR) as <image>.ann.

Options:
  -f, --force    Overwrite existing .ann files instead of skipping them.
  -h, --help     Show this help.

Environment:
  URL            API endpoint (default: http://localhost:3001/api/tag).
EOF
}

force=0
INPUT_DIR=""
OUTPUT_DIR=""
positional=0

while [ $# -gt 0 ]; do
    case "$1" in
        -f|--force) force=1; shift ;;
        -h|--help)  usage; exit 0 ;;
        --) shift; break ;;
        -*) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
        *)
            case "$positional" in
                0) INPUT_DIR="$1" ;;
                1) OUTPUT_DIR="$1" ;;
                *) echo "Unexpected argument: $1" >&2; usage >&2; exit 2 ;;
            esac
            positional=$((positional + 1))
            shift ;;
    esac
done

INPUT_DIR="${INPUT_DIR:-cropped_tags}"
OUTPUT_DIR="${OUTPUT_DIR:-$INPUT_DIR}"
URL="${URL:-http://localhost:3001/api/tag}"

if [ ! -d "$INPUT_DIR" ]; then
    echo "Input directory not found: $INPUT_DIR" >&2
    exit 1
fi

mkdir -p "$OUTPUT_DIR" || { echo "Cannot create output directory: $OUTPUT_DIR" >&2; exit 1; }

shopt -s nullglob nocaseglob
images=( "$INPUT_DIR"/*.jpg "$INPUT_DIR"/*.jpeg "$INPUT_DIR"/*.png "$INPUT_DIR"/*.webp )
shopt -u nocaseglob

if [ ${#images[@]} -eq 0 ]; then
    echo "No images found in $INPUT_DIR" >&2
    exit 1
fi

errors=0
skipped=0
done=0

for img in "${images[@]}"; do
    out="$OUTPUT_DIR/$(basename "$img").ann"
    if [ -s "$out" ] && [ "$force" -eq 0 ]; then
        echo "[skip] $out exists (use -f to overwrite)"
        skipped=$((skipped + 1))
        continue
    fi

    echo -n "[run]  $img ... "
    # tag.py --json writes "<path> ... ok" then the JSON to stdout.
    # Capture all output, then extract from the first '{' or '[' onward.
    if raw="$(python3 "$TAG_PY" "$img" --url "$URL" --json 2>&1)"; then
        json="$(printf '%s\n' "$raw" | sed -n '/^[{[]/,$p')"
        if [ -z "$json" ]; then
            echo "no JSON in output"
            printf '%s\n' "$raw" >&2
            errors=$((errors + 1))
            continue
        fi
        printf '%s\n' "$json" > "$out"
        echo "ok -> $out"
        done=$((done + 1))
    else
        echo "failed"
        printf '%s\n' "$raw" >&2
        errors=$((errors + 1))
    fi
done

echo "done: $done, skipped: $skipped, errors: $errors"
exit $(( errors > 0 ? 1 : 0 ))
