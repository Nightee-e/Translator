#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ModuleCache
xcrun swiftc -D CAPTION_BENCH -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/ModuleCache" -parse-as-library \
    Sources/Translator/{Core,Terminology,Engine,LiveTranslation,CaptionRecognition,OfflineASR,MicrophoneProcessor,Audio}.swift Tests/{Fixtures,SpeechClip,Lecture}.swift -o .build/lecture
python3 -u - "$@" <<'PY'
import os, subprocess, sys, tempfile
with tempfile.TemporaryDirectory() as tmp:
    p = subprocess.run(["/usr/bin/sandbox-exec", "-p", "(version 1)(allow default)(deny network*)",
                        ".build/lecture", *sys.argv[1:]], env=dict(os.environ, TMPDIR=tmp), timeout=100)
    sys.exit(p.returncode)
PY
