#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build="${BUILD_DIR:-$PWD/.build}"
mkdir -p "$build"
tmp="$(mktemp -d "$build/FylSync-layout-XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
Engine/build.sh "$tmp/libFylSync.a"
swiftc -swift-version 5 -D FYLSYNC_TESTS -D FYLSYNC_LAYOUT_TESTS -import-objc-header Engine/FylSyncEngine.h \
    Core/*.swift Drive/*.swift Engine/Tree.swift App/*.swift App/Tests/LayoutTests.swift \
    "$tmp/libFylSync.a" -lc++ -o "$tmp/LayoutTests"
export FYLSYNC_LAYOUT_DIR="${FYLSYNC_LAYOUT_DIR:-$tmp/rendered}"
mkdir -p "$FYLSYNC_LAYOUT_DIR" "$tmp/home"
HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" FYLSYNC_TEST_HOME="$tmp/State" "$tmp/LayoutTests"
