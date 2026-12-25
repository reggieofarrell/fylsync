#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
    --large) minimum=42 ;;
    --large-file) minimum=15 ;;
    "") minimum=1 ;;
    *) echo "Usage: $0 [--large|--large-file]" >&2; exit 2 ;;
esac
build="${BUILD_DIR:-$PWD/.build}"
mkdir -p "$build"
build=$(cd "$build" && pwd)
tmp="$(mktemp -d "$build/FylSync-scale-XXXXXX")"
cleanup() {
  if [[ "$tmp" == "$build"/FylSync-scale-?????? && -d "$tmp" ]]; then find "$tmp" -depth -delete; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
if (( $(df -k "$tmp" | tail -1 | awk '{print $4}') < minimum*1024*1024 )); then
  echo "$minimum GiB of free space needed for this test." >&2; exit 1
fi
Engine/build.sh "$tmp/libFylSync.a"
swiftc -swift-version 5 -O -whole-module-optimization -D FYLSYNC_TESTS -import-objc-header Engine/FylSyncEngine.h \
  Core/*.swift Drive/*.swift Engine/Tree.swift Tests/Scale.swift Tests/StreamIntegrity.swift \
  "$tmp/libFylSync.a" -lc++ -o "$tmp/scale"
FYLSYNC_TEST_HOME="$tmp/State" "$tmp/scale" "$@"
