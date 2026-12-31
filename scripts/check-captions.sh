#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ModuleCache dist
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/ModuleCache" -parse-as-library \
    Sources/Translator/{Core,Terminology,Engine,LiveTranslation,Audio}.swift Tests/{Fixtures,SpeechClip,CaptionLatency}.swift -o .build/caption-latency
report=dist/caption-latency.md
if [[ "${1:-}" == "--short-gap" ]]; then report=dist/caption-short-gap.md; fi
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
