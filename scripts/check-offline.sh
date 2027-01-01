#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ModuleCache
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/ModuleCache" -parse-as-library \
    Sources/Translator/{Core,Terminology,Engine,LiveTranslation,CaptionRecognition,OfflineASR,MicrophoneProcessor,Audio,TextCapture,Diagnostics}.swift Tests/PlatformProbe.swift -o .build/platform-probe
python3 - <<'PY'
import subprocess, sys
try:
    sys.exit(subprocess.run([".build/platform-probe", "--translation-only"], timeout=65).returncode)
except subprocess.TimeoutExpired:
    sys.exit("Apple offline translation timed out. The two directions were not both verified.")
PY
