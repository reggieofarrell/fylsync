#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/.."
build="${BUILD_DIR:-$PWD/.build}"
mkdir -p "$build"
build=$(cd "$build" && pwd)
tmp="$(mktemp -d "$build/FylSync-restore-XXXXXX")"
cleanup() {
  if [[ "$tmp" == "$build"/FylSync-restore-?????? && -d "$tmp" ]]; then find "$tmp" -depth -delete; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
Engine/build.sh "$tmp/libFylSync.a"
cp Tests/Restore.swift "$tmp/RestoreTests.swift"
mkdir "$tmp/src"
cp Core/*.swift Drive/*.swift Engine/Tree.swift "$tmp/src/"
swiftc -swift-version 5 -D FYLSYNC_TESTS -import-objc-header Engine/FylSyncEngine.h \
    "$tmp"/src/*.swift "$tmp/RestoreTests.swift" "$tmp/libFylSync.a" -lc++ -o "$tmp/probes"
FYLSYNC_TEST_HOME="$tmp/State" "$tmp/probes" "$@"
