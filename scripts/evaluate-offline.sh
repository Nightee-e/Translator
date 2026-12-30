#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ModuleCache dist
xcrun swiftc -swift-version 5 -target arm64-apple-macos26.0 -module-cache-path "$PWD/.build/ModuleCache" -parse-as-library \
    Sources/Translator/{Core,Terminology,Engine,TextCapture}.swift Tests/{Fixtures,OfflineCorpus,OfflineEvaluation}.swift -o .build/offline-evaluation
# Fail closed if sandbox-exec is unavailable. Never fall back to an unrestricted run.
python3 - <<'PY'
from pathlib import Path
import subprocess, sys
report = Path("dist/offline-evaluation.md")
cmd = ["/usr/bin/sandbox-exec", "-p", "(version 1)(allow default)(deny network*)", ".build/offline-evaluation"]
with report.open("w", encoding="utf-8") as output:
    output.write("> 评测进程使用 sandbox-exec 禁止网络。未更改整机网络设置。\n\n")
    output.flush()
    try:
        code = subprocess.run(cmd, stdout=output, timeout=240).returncode
    except subprocess.TimeoutExpired:
        code = 124
    if code:
        output.write(f"\n**本轮未通过，请检查失败项或运行环境。退出码 {code}。**\n")
print(report)
print("\n".join(line for line in report.read_text().splitlines() if line.startswith(
    ("## 专业词", "- 系统词典", "- Apple", "- 失败", "- 首个", "- 通过 · 云", "**本轮"))))
sys.exit(code)
PY
