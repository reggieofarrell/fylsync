#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build="${BUILD_DIR:-$PWD/.build}"
mkdir -p "$build"
tmp="$(mktemp -d "$build/FylSync-controller-XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
Engine/build.sh "$tmp/libFylSync.a"
swiftc -swift-version 5 -D FYLSYNC_TESTS -import-objc-header Engine/FylSyncEngine.h \
    Core/*.swift Drive/*.swift Engine/Tree.swift App/Updates.swift App/Review.swift App/FileUse.swift App/FylSyncModel.swift \
    App/Tests/FileUseTests.swift App/Tests/ModelTests.swift "$tmp/libFylSync.a" -lc++ -o "$tmp/ModelTests"
FYLSYNC_TEST_HOME="$tmp/State" "$tmp/ModelTests"
