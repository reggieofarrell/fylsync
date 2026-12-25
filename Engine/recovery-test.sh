#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-only
set -eu
arch="$(uname -m)"
cd "$(dirname "$0")"
here=$PWD
testdir=$(mktemp -d "$here/.recovery-test-XXXXXX")
trap 'rm -rf "$testdir"' EXIT
./build.sh "$testdir/libFylSync.a"
cd "$testdir"
xcrun swiftc -D FYLSYNC_TESTS -target "${arch}-apple-macosx15.0" -import-objc-header "$here/FylSyncEngine.h" \
    "$here"/../Core/*.swift "$here"/../Drive/*.swift "$here/Tree.swift" "$here/Tests/Recovery.swift" \
    libFylSync.a -lc++ -framework CoreFoundation -o recovery-test
FYLSYNC_TEST_HOME="$testdir/home" ./recovery-test
