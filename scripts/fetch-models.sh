#!/bin/bash
# Загрузка моделей tinyasr для Tiny Dictation.
#
# Модели весят ~36 МБ, поэтому в репозитории их нет: скрипт скачивает их из
# официального репозитория tinyasr по закреплённому коммиту и сверяет SHA-256.
# Запускается сам из scripts/build.sh, но можно и вручную:
#
#   ./scripts/fetch-models.sh            # скачать недостающее в resources/
#   ./scripts/fetch-models.sh --force    # перекачать даже то, что уже есть
#   MODEL_DIR=/tmp/models ./scripts/fetch-models.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# Коммит tinyasr, с которым собран native/tinyasr (см. native/tinyasr/UPSTREAM.md).
# Файлы по такому адресу не меняются, а SHA-256 страхует от подмены.
UPSTREAM_COMMIT="074a32767c4e9a1088355399156372b38ee09354"
UPSTREAM_RAW="https://raw.githubusercontent.com/dkaraush/tinyasr/${UPSTREAM_COMMIT}/models"

OUT="${MODEL_DIR:-$ROOT/resources}"
FORCE=0
for arg in "$@"; do
    case "$arg" in
        -f|--force) FORCE=1 ;;
        -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Неизвестный аргумент: $arg" >&2; exit 2 ;;
    esac
done

# Имя в репозитории tinyasr — имя готового файла — SHA-256 архива.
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
        echo "Ошибка: SHA-256 не совпал для $file" >&2
        echo "  ожидался $expected" >&2
        echo "  получен  $actual" >&2
        return 1
    fi
}

# Скачанный архив кладём во временный файл рядом с целью: недокачанный файл
# не должен выглядеть как готовый.
TMP="$(mktemp -d "${TMPDIR:-/tmp}/tinyasr-models.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$OUT"

for entry in "${MODELS[@]}"; do
    IFS='|' read -r archive target checksum <<< "$entry"
    dest="$OUT/$target"

    if [ -f "$dest" ] && [ "$FORCE" -eq 0 ]; then
        echo "==> $target уже на месте ($(du -h "$dest" | cut -f1))"
        continue
    fi

    gz="$TMP/$archive"
    if [ -f "native/tinyasr/models/$archive" ] && verify "native/tinyasr/models/$archive" "$checksum"; then
        # Локальная копия из клона tinyasr — сеть не нужна.
        cp "native/tinyasr/models/$archive" "$gz"
        echo "==> $archive: беру локальную копию"
    else
        echo "==> $archive: скачиваю"
        curl -fL --retry 3 --connect-timeout 20 --progress-bar \
            -o "$gz" "$UPSTREAM_RAW/$archive"
        verify "$gz" "$checksum"
    fi

    echo "==> $target: распаковываю"
    gzip -dc "$gz" > "$TMP/$target"
    mv -f "$TMP/$target" "$dest"
    echo "    готово: $dest ($(du -h "$dest" | cut -f1))"
done

echo "Модели в $OUT"
