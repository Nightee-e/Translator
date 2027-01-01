#!/bin/bash
set -euo pipefail
if [[ $# != 1 && ( $# != 2 || $2 != --text ) ]]; then echo "Usage: $0 corpus.json [--text]" >&2; exit 2; fi
folder="$(cd "$(dirname "$1")" && pwd)"
name="$(basename "$1")"
shift
cd "$(dirname "$0")/.."
mkdir -p .build/ModuleCache
xcrun swiftc -D CAPTION_BENCH -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/ModuleCache" -parse-as-library \
    Sources/Translator/{Core,Terminology,Engine,LiveTranslation,CaptionRecognition,OfflineASR,MicrophoneProcessor,Audio}.swift Tests/{Fixtures,Corpus}.swift -o .build/corpus
exe="$PWD/.build/corpus"
cd "$folder"
exec /usr/bin/sandbox-exec -p "(version 1)(allow default)(deny network*)" "$exe" "$name" "$@"
