#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
tmp="$(mktemp -d "$PWD/.build/FylSync-compat-XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
ulimit -c 0
Engine/build.sh "$tmp/libFylSync.a"
swiftc -swift-version 5 -D FYLSYNC_TESTS -import-objc-header Engine/FylSyncEngine.h Core/*.swift Drive/*.swift \
    Engine/Tree.swift App/FilterPatterns.swift Tests/CompatibilityTests.swift "$tmp/libFylSync.a" -lc++ -o "$tmp/check"
FYLSYNC_TEST_HOME="$tmp/State" "$tmp/check"
