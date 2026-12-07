#!/bin/bash
# Builds Tiny Dictation.app: tinyasr Rust library + Swift wrapper + model.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if ! command -v cargo >/dev/null 2>&1; then
    echo "cargo not found. Install Rust: https://rustup.rs" >&2
    exit 1
fi
if ! command -v swiftc >/dev/null 2>&1; then
    echo "swiftc not found. Install Command Line Tools: xcode-select --install" >&2
    exit 1
fi

LIB="native/tinyasr/target/release/libtinyasr.a"
if [ ! -f "$LIB" ]; then
    echo "==> Building tinyasr (Rust, release)"
    (cd native/tinyasr && cargo build --release --features c-api)
fi
mkdir -p native/lib
cp "$LIB" native/lib/libtinyasr.a

echo "==> Preparing models"
./scripts/fetch-models.sh

echo "==> Compiling the app (Swift, release)"
mkdir -p build
swiftc -O -parse-as-library \
    -target "$(uname -m)-apple-macos13.0" \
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

echo "==> Signing"
IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development:.*\)"/\1/p' | head -1)"
fi
if [ -n "$IDENTITY" ]; then
    codesign --force --sign "$IDENTITY" "$APP"
else
    codesign --force --sign - "$APP"
fi

echo "Done: $APP"
