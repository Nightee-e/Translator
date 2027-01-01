#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ModuleCache dist
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/ModuleCache" -parse-as-library \
    Sources/Translator/{Core,Terminology,Engine,LiveTranslation,CaptionRecognition,OfflineASR,MicrophoneProcessor,Audio,TextCapture,BrowserBridge,Diagnostics,Model}.swift \
    Tests/{Fixtures,SpeechClip,LiveInput}.swift -o .build/live-input
python3 -u - <<'PY' | tee dist/live-input.md
import os, subprocess, sys, tempfile
with tempfile.TemporaryDirectory() as folder:
    try:
        result = subprocess.run(["/usr/bin/sandbox-exec","-p","(version 1)(allow default)(deny network*)",".build/live-input"],
                                env=dict(os.environ, TMPDIR=folder),timeout=90)
        sys.exit(result.returncode)
    except subprocess.TimeoutExpired:
        sys.exit("Live input test timed out")
PY
