#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ModuleCache
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/ModuleCache" -parse-as-library \
    Sources/Translator/{Core,Terminology,Engine,LiveTranslation,CaptionRecognition,OfflineASR,MicrophoneProcessor,Audio,TextCapture,BrowserBridge,Diagnostics,Model}.swift Tests/{Fixtures,IntegrationTests,TerminologyChecks}.swift -o .build/integration-tests
# Individually bounded to separate service unavailability from a genuine assertion failure.
python3 - <<'PY'
import subprocess,sys
failed=False
for mode, extra, timeout in [("--engine",[],20),("--terms",[],25),("--model",[],20),("--pcm",[],20),("--bridge",[],25),("--ocr",[".build/ocr-fixture.png"],30)]:
    print("\n== Integration test",mode,"==",flush=True)
    try:
        r=subprocess.run([".build/integration-tests",mode,*extra],timeout=timeout)
        if r.returncode: print("FAILED",mode,"exit",r.returncode,flush=True); failed=True
    except subprocess.TimeoutExpired:
        print("TIMEOUT",mode,"(unverified, not a pass)",flush=True); failed=True
sys.exit(1 if failed else 0)
PY
