#!/bin/bash
# Optional. One HTTPS GET to Google's public Drive API definition.
set -euo pipefail
cd "$(dirname "$0")/.."
build="${BUILD_DIR:-$PWD/.build}"
mkdir -p "$build"
tmp="$(mktemp -d "$build/FylSync-discovery-XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
swiftc -swift-version 5 Core/Endpoint.swift Core/StagedFile.swift Drive/DriveHTTP.swift Tests/PublicSchema.swift -o "$tmp/PublicSchema"
"$tmp/PublicSchema"
