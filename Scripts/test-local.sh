#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
build="${BUILD_DIR:-$PWD/.build}"
mkdir -p "$build"
tmp="$(mktemp -d "$build/FylSync-testing-XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
Engine/build.sh "$tmp/libFylSync.a"
swiftc -swift-version 5 -D FYLSYNC_TESTS -import-objc-header Engine/FylSyncEngine.h Core/*.swift Drive/*.swift Engine/Tree.swift Tests/LocalTests.swift "$tmp/libFylSync.a" -lc++ -o "$tmp/LocalTests"
FYLSYNC_TEST_HOME="$tmp/State" "$tmp/LocalTests"
swiftc -swift-version 5 -D FYLSYNC_TESTS -import-objc-header Engine/FylSyncEngine.h Core/*.swift Drive/*.swift Engine/Tree.swift Tests/Crash.swift "$tmp/libFylSync.a" -lc++ -o "$tmp/CrashCheck"
FYLSYNC_TEST_HOME="$tmp/CrashState" "$tmp/CrashCheck"
