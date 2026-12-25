#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/../.."
build="${BUILD_DIR:-$PWD/.build}"
mkdir -p "$build"
tmp="$(mktemp -d "$build/FylSync-parallel-XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
ulimit -c 0
unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
export NO_PROXY=127.0.0.1 no_proxy=127.0.0.1
Engine/build.sh "$tmp/libFylSync.a"
xcrun swiftc -swift-version 5 -O -D FYLSYNC_TESTS -import-objc-header Engine/FylSyncEngine.h \
    Core/*.swift Drive/*.swift Engine/Tree.swift Tests/Parallel/Client.swift "$tmp/libFylSync.a" -lc++ -o "$tmp/client"
python3 -I -B Tests/Parallel/server.py "$tmp/client" "$@"
