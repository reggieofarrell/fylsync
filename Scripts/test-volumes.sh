#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
build="${BUILD_DIR:-$PWD/.build}"
mkdir -p "$build"
tmp="$(mktemp -d "$build/FylSync-volume-XXXXXX")"
mountpoint="$tmp/Volume"
mkdir "$mountpoint"
cleanup() {
    if [[ "$(stat -f %d "$mountpoint")" != "$(stat -f %d "$tmp")" ]]; then
        hdiutil detach -quiet "$mountpoint" || return 1
    fi
    if [[ "$tmp" = "$build"/FylSync-volume-?????? && "$(stat -f %d "$mountpoint")" == "$(stat -f %d "$tmp")" ]]; then
        rm -rf "$tmp"
    fi
}
trap cleanup EXIT
Engine/build.sh "$tmp/libFylSync.a"
swiftc -swift-version 5 -D FYLSYNC_TESTS -import-objc-header Engine/FylSyncEngine.h Core/*.swift Drive/*.swift Engine/Tree.swift Tests/Volumes.swift "$tmp/libFylSync.a" -lc++ -o "$tmp/VolumeTests"
hdiutil create -quiet -size 128m -fs APFS -volname FylSyncFixture -type SPARSE "$tmp/test.sparseimage"
export FYLSYNC_TEST_HOME="$tmp/State"
attach() { hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$mountpoint" "$tmp/test.sparseimage"; }
attach
"$tmp/VolumeTests" mount
hdiutil detach -quiet "$mountpoint"
mkdir -p "$mountpoint"
"$tmp/VolumeTests" absent
attach
"$tmp/VolumeTests" remount
