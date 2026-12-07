#!/bin/bash
# Downloads the tinyasr models for Tiny Dictation.
#
# The models are ~36 MB, so they are not in the repository: the script downloads them from
# the official tinyasr repository at a pinned commit and verifies SHA-256.
# scripts/build.sh runs it automatically, but it can also be run by hand:
#
#   ./scripts/fetch-models.sh            # download what is missing into resources/
#   ./scripts/fetch-models.sh --force    # re-download even what is already there
#   MODEL_DIR=/tmp/models ./scripts/fetch-models.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# The tinyasr commit native/tinyasr was taken from (see native/tinyasr/UPSTREAM.md).
# Files at such an address do not change, and SHA-256 guards against substitution.
UPSTREAM_COMMIT="074a32767c4e9a1088355399156372b38ee09354"
UPSTREAM_RAW="https://raw.githubusercontent.com/dkaraush/tinyasr/${UPSTREAM_COMMIT}/models"

OUT="${MODEL_DIR:-$ROOT/resources}"
FORCE=0
for arg in "$@"; do
    case "$arg" in
        -f|--force) FORCE=1 ;;
        -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown argument: $arg" >&2; exit 2 ;;
    esac
done

# Name in the tinyasr repository — name of the resulting file — SHA-256 of the archive.
MODELS=(
    "en-ru-uk.tzf.gz|en-ru-uk.tzf|5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53"
    "silero_vad.onnx.gz|silero_vad.onnx|4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13"
)

sha256() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        sha256sum "$1" | awk '{print $1}'
    fi
}

verify() {
    local file="$1" expected="$2" actual
    actual="$(sha256 "$file")"
    if [ "$actual" != "$expected" ]; then
        echo "Error: SHA-256 mismatch for $file" >&2
        echo "  expected $expected" >&2
        echo "  got      $actual" >&2
        return 1
    fi
}

# Download into a temporary file next to the target: a partial download
# must not look like a finished one.
TMP="$(mktemp -d "${TMPDIR:-/tmp}/tinyasr-models.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$OUT"

for entry in "${MODELS[@]}"; do
    IFS='|' read -r archive target checksum <<< "$entry"
    dest="$OUT/$target"

    if [ -f "$dest" ] && [ "$FORCE" -eq 0 ]; then
        echo "==> $target is already there ($(du -h "$dest" | cut -f1))"
        continue
    fi

    gz="$TMP/$archive"
    if [ -f "native/tinyasr/models/$archive" ] && verify "native/tinyasr/models/$archive" "$checksum"; then
        # Local copy from a tinyasr clone — no network needed.
        cp "native/tinyasr/models/$archive" "$gz"
        echo "==> $archive: using the local copy"
    else
        echo "==> $archive: downloading"
        curl -fL --retry 3 --connect-timeout 20 --progress-bar \
            -o "$gz" "$UPSTREAM_RAW/$archive"
        verify "$gz" "$checksum"
    fi

    echo "==> $target: unpacking"
    gzip -dc "$gz" > "$TMP/$target"
    mv -f "$TMP/$target" "$dest"
    echo "    done: $dest ($(du -h "$dest" | cut -f1))"
done

echo "Models are in $OUT"
