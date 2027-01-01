#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ModuleCache dist
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/ModuleCache" -parse-as-library \
    Sources/Translator/{Core,Terminology,Engine,LiveTranslation,CaptionRecognition,OfflineASR,MicrophoneProcessor,Audio,TextCapture,BrowserBridge,Diagnostics,Model}.swift Tests/{Fixtures,OfflineCorpus,ProfessionalEvaluation}.swift -o .build/professional-evaluation
python3 -u - <<'PY' | tee dist/professional-evaluation.md
import subprocess, sys
try:
    sys.exit(subprocess.run(["/usr/bin/sandbox-exec","-p","(version 1)(allow default)(deny network*)",
                             ".build/professional-evaluation"], timeout=180).returncode)
except subprocess.TimeoutExpired:
    sys.exit("Professional evaluation timed out")
PY
