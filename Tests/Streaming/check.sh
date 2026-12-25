#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Synthetic data only. A Python process hosts and supervises one transient
# loopback server and independent, time-limited Swift client processes.
set -euo pipefail
cd "$(dirname "$0")/../.."
here="$PWD/Tests/Streaming"
tmp="$(mktemp -d "$here/.streaming-XXXXXX")"
cleanup() {
    if [[ "$tmp" == "$here"/.streaming-?????? && -d "$tmp" ]]; then
        find "$tmp" -depth -delete
    fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
ulimit -c 0
unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
export NO_PROXY=127.0.0.1 no_proxy=127.0.0.1
Engine/build.sh "$tmp/libFylSync.a"
xcrun swiftc -swift-version 5 -O -D FYLSYNC_TESTS -import-objc-header Engine/FylSyncEngine.h \
    Core/*.swift Drive/*.swift Engine/Tree.swift "$here/Streaming.swift" "$tmp/libFylSync.a" \
    -lc++ -o "$tmp/client"
cd "$tmp"
export FYLSYNC_TEST_HOME="$tmp/History"
mkdir -m 700 "$tmp/Spool"
export TMPDIR="$tmp/Spool/"
/usr/bin/python3 -I -B "$here/server.py" "$tmp/client"
