#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# No account access. This runs only the in-memory fixture.
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD/Tests/Live"
tmp="$(mktemp -d "$root/.probe-XXXXXX")"
cleanup() {
    if [[ "$tmp" == "$root"/.probe-?????? && -d "$tmp" ]]; then
        find "$tmp" -depth -delete
    fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
ulimit -c 0
Engine/build.sh "$tmp/libFylSync.a"
xcrun swiftc -swift-version 5 -D FYLSYNC_TESTS -import-objc-header Engine/FylSyncEngine.h \
    Core/*.swift Drive/*.swift Engine/Tree.swift Tests/Live/ProbeTests.swift "$tmp/libFylSync.a" -lc++ -o "$tmp/probe"
FYLSYNC_TEST_HOME="$tmp/State" TMPDIR="$tmp/" "$tmp/probe"
