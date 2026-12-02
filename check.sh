#!/bin/bash
# Builds the benchmark and fails if the optics regress.
set -euo pipefail
cd "$(dirname "$0")"
xcodegen generate -q
xcodebuild -project WideOpen.xcodeproj -scheme lensbench -configuration Release -derivedDataPath build build -quiet
B=build/Build/Products/Release/lensbench
$B coc && $B flat && $B truth "${1:-$(mktemp -d)}"
