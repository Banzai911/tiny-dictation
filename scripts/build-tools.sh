#!/bin/bash
# Сборка служебных утилит из tools/ в build/.
# Приложению они не нужны: это отладочные прогоны распознавания, HUD, правки текста.
#
#   ./scripts/build-tools.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [ ! -f native/lib/libtinyasr.a ]; then
    echo "Нет native/lib/libtinyasr.a — сначала соберите приложение: ./scripts/build.sh" >&2
    exit 1
fi

mkdir -p build

BRIDGING=(-import-objc-header Sources/TinyDictation/Bridging.h -L native/lib -ltinyasr)
SCRIPT=(swiftc -O)                    # файлы с кодом верхнего уровня
APP=(swiftc -O -parse-as-library)     # файлы с @main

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

echo "Готово: build/"
