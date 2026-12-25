#!/bin/bash
# Synthetic volumes only. No access to saved pairs or credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
build="${BUILD_DIR:-$PWD/.build}"
mkdir -p "$build"
tmp="$(mktemp -d "$build/FylSync-roots-XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
ulimit -c 0
Engine/build.sh "$tmp/libFylSync.a"
swiftc -swift-version 5 -D FYLSYNC_TESTS -import-objc-header Engine/FylSyncEngine.h \
    Core/*.swift Drive/*.swift Engine/Tree.swift App/{Updates,Review,FileUse,FylSyncModel,FilterPatterns}.swift \
    Tests/DriveRoots.swift "$tmp/libFylSync.a" -lc++ -o "$tmp/DriveRoots"
FYLSYNC_TEST_HOME="$tmp/State" "$tmp/DriveRoots"
