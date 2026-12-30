#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ModuleCache
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/ModuleCache" Sources/Translator/Core.swift Tests/CoreTests.swift -o .build/core-tests
.build/core-tests
for f in BrowserExtension/*.js; do node --check "$f"; done
python3 -m json.tool BrowserExtension/manifest.json >/dev/null
echo "Chrome extension syntax checks passed."
node Tests/BrowserWorkerTests.cjs
