#!/bin/bash
# Сборка Tiny Dictation.app: Rust-библиотека tinyasr + Swift-обёртка + модель.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if ! command -v cargo >/dev/null 2>&1; then
    echo "Не найден cargo. Поставьте Rust: https://rustup.rs" >&2
    exit 1
fi
if ! command -v swiftc >/dev/null 2>&1; then
    echo "Не найден swiftc. Поставьте Command Line Tools: xcode-select --install" >&2
    exit 1
fi

LIB="native/tinyasr/target/release/libtinyasr.a"
if [ ! -f "$LIB" ]; then
    echo "==> Собираю tinyasr (Rust, release)"
    (cd native/tinyasr && cargo build --release --features c-api)
fi
mkdir -p native/lib
cp "$LIB" native/lib/libtinyasr.a

echo "==> Готовлю модели"
./scripts/fetch-models.sh

echo "==> Компилирую приложение (Swift, release)"
mkdir -p build
swiftc -O -parse-as-library \
    -import-objc-header Sources/TinyDictation/Bridging.h \
    -L native/lib -ltinyasr \
    Sources/TinyDictation/*.swift \
    -o build/TinyDictation

APP="build/Tiny Dictation.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp build/TinyDictation "$APP/Contents/MacOS/TinyDictation"
cp resources/en-ru-uk.tzf resources/silero_vad.onnx "$APP/Contents/Resources/"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Info.plist "$APP/Contents/Info.plist"

echo "==> Подписываю"
IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development:.*\)"/\1/p' | head -1)"
fi
if [ -n "$IDENTITY" ]; then
    codesign --force --sign "$IDENTITY" "$APP"
else
    codesign --force --sign - "$APP"
fi

echo "Готово: $APP"
