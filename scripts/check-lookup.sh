#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ModuleCache
sources=()
for f in Sources/Translator/*.swift; do
    [[ "$f" == "Sources/Translator/App.swift" ]] || sources+=("$f")
done
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/ModuleCache" -parse-as-library \
    "${sources[@]}" Tests/{Fixtures,LookupTests}.swift -o .build/lookup-tests
python3 - <<'PY'
import subprocess, sys
sys.exit(subprocess.run(["/usr/bin/sandbox-exec", "-p", "(version 1)(allow default)(deny network*)", ".build/lookup-tests"], timeout=65).returncode)
PY
