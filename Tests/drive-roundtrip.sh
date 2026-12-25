#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d "$PWD/Tests/Drive-roundtrip-XXXXXX")"
cleanup() {
    if [[ "$tmp" == "$PWD"/Tests/Drive-roundtrip-?????? && -d "$tmp" ]]; then
        find "$tmp" -depth -delete
    fi
}
trap cleanup EXIT
Engine/build.sh "$tmp/libFylSync.a"
extra=(-swift-version 5)
if [[ "${FYLSYNC_TEST_KEYCHAIN:-0}" == 1 ]]; then extra+=(-D FYLSYNC_TEST_KEYCHAIN Tests/Keychain.swift); fi
swiftc "${extra[@]}" -import-objc-header Engine/FylSyncEngine.h Core/*.swift Drive/*.swift Engine/Tree.swift Tests/DriveTests.swift Tests/OAuthTests.swift "$tmp/libFylSync.a" -lc++ -o "$tmp/DriveTests"
"$tmp/DriveTests"
swiftc -swift-version 5 -D FYLSYNC_TESTS -D DRIVE_ROUND_TRIP \
    -import-objc-header Engine/FylSyncEngine.h Core/*.swift Drive/*.swift Engine/Tree.swift \
    Tests/DriveTests.swift Tests/ResumeFaults.swift Tests/DriveRoundTrip.swift "$tmp/libFylSync.a" -lc++ -o "$tmp/DriveRoundTrip"
FYLSYNC_TEST_HOME="$tmp/State" "$tmp/DriveRoundTrip"
