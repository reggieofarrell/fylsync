#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/../.."
build="${BUILD_DIR:-$PWD/.build}"
mkdir -p "$build"
tmp="$(mktemp -d "$build/FylSync-folders-XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
Engine/build.sh "$tmp/libFylSync.a"
swiftc -swift-version 5 -D FYLSYNC_TESTS -import-objc-header Engine/FylSyncEngine.h \
  Core/*.swift Drive/*.swift Engine/Tree.swift App/Review.swift App/FileUse.swift App/FylSyncModel.swift App/FolderBrowser.swift \
  App/Tests/FolderTests.swift "$tmp/libFylSync.a" -lc++ -o "$tmp/Folders"
FYLSYNC_TEST_HOME="$tmp/State" "$tmp/Folders"
