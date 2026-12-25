#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
tmp="$(mktemp -d "$PWD/.build/FylSync-rules-XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
Engine/build.sh "$tmp/libFylSync.a"
swiftc -swift-version 5 -D FYLSYNC_TESTS -import-objc-header Engine/FylSyncEngine.h Core/*.swift Drive/*.swift Engine/Tree.swift App/FilterPatterns.swift Tests/Rules.swift "$tmp/libFylSync.a" -lc++ -o "$tmp/Rules"
FYLSYNC_TEST_HOME="$tmp/State" "$tmp/Rules"
