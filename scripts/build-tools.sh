#!/bin/bash
# Builds the helper tools from tools/ into build/.
# The app does not need them: debug runs of recognition, HUD and text cleanup.
#
#   ./scripts/build-tools.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [ ! -f native/lib/libtinyasr.a ]; then
    echo "native/lib/libtinyasr.a is missing — build the app first: ./scripts/build.sh" >&2
    exit 1
fi

mkdir -p build

BRIDGING=(-import-objc-header Sources/TinyDictation/Bridging.h -L native/lib -ltinyasr)
SCRIPT=(swiftc -O)                    # files with top-level code
APP=(swiftc -O -parse-as-library)     # files with @main

echo "==> build/transcribe"
"${SCRIPT[@]}" "${BRIDGING[@]}" tools/transcribe.swift -o build/transcribe

echo "==> build/filetest"
"${SCRIPT[@]}" "${BRIDGING[@]}" tools/filetest.swift -o build/filetest

echo "==> build/enginetest"
"${APP[@]}" "${BRIDGING[@]}" \
    tools/enginetest.swift Sources/TinyDictation/SpeechEngine.swift -o build/enginetest

echo "==> build/holdtest"
"${APP[@]}" tools/holdtest.swift Sources/TinyDictation/HoldToTalk.swift -o build/holdtest

echo "==> build/hudtest"
"${APP[@]}" tools/hudtest.swift Sources/TinyDictation/HUD.swift -o build/hudtest

echo "==> build/cliptest"
"${APP[@]}" tools/cliptest.swift Sources/TinyDictation/TextInserter.swift -o build/cliptest

echo "==> build/polishtest"
"${APP[@]}" tools/polishtest.swift Sources/TinyDictation/TextPolisher.swift -o build/polishtest

echo "Done: build/"
