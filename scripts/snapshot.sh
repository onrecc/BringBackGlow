#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 \
    Sources/LogoLight.swift Sources/Panel.swift scripts/snapshot.swift -o build/snapshot
exec build/snapshot "$@"
