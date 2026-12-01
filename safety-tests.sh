#!/bin/bash
# 不启动 App、不读写真实 DNS；临时目录退出时自动清理。
set -euo pipefail
cd "$(dirname "$0")"
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
CLEAN=$(find Sources -name 'CleanCore.swift' -type f | head -1)
DNS=$(find Sources -name 'DNSCore.swift' -type f | head -1)
SAFETY=$(find Sources -name 'SafetyCoreTests.swift' -type f | head -1)
swiftc ${SWIFTFLAGS:-} -D SAFETY_CORE_TESTS -parse-as-library -swift-version 5 \
  "$CLEAN" "$DNS" "$SAFETY" -o "$OUT/safety-core"
"$OUT/safety-core"
python3 release-tests.py
