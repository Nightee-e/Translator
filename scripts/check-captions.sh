#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode=""
suffix=""
for opt in "$@"; do
    case "$opt" in
        --short-gap) suffix="-short-gap" ;;
        --auto|--reverse|--mixed)
            if [[ -n "$mode" ]]; then echo "Choose one of --auto, --reverse or --mixed" >&2; exit 2; fi
            mode="-${opt#--}" ;;
        *) echo "Unknown option: $opt" >&2; exit 2 ;;
    esac
done
report="dist/caption$mode$suffix.md"
if [[ -z "$mode$suffix" ]]; then report=dist/caption-latency.md; fi
mkdir -p .build/ModuleCache dist
xcrun swiftc -D CAPTION_BENCH -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/ModuleCache" -parse-as-library \
    Sources/Translator/{Core,Terminology,Engine,LiveTranslation,CaptionRecognition,OfflineASR,MicrophoneProcessor,Audio}.swift Tests/{Fixtures,SpeechClip,CaptionLatency}.swift -o .build/caption-latency
python3 -u - "$@" <<'PY' | tee "$report"
import subprocess, sys, tempfile, os
with tempfile.TemporaryDirectory() as tmp:
    try:
        proc = subprocess.run(["/usr/bin/sandbox-exec","-p","(version 1)(allow default)(deny network*)",".build/caption-latency",*sys.argv[1:]],
                              env=dict(os.environ, TMPDIR=tmp),timeout=125)
        sys.exit(proc.returncode)
    except subprocess.TimeoutExpired:
        sys.exit("Caption benchmark timed out")
PY
