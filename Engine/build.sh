#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-only
set -eu
if [ "$#" -ne 1 ]; then echo "Usage: $0 path/to/output.a" >&2; exit 2; fi
arch="${FYLSYNC_ARCH:-$(uname -m)}"
case "$arch" in arm64|x86_64) ;; *) echo "Unsupported macOS platform" >&2; exit 2;; esac
here=$(cd "$(dirname "$0")" && pwd)
dest=$(dirname "$1")
mkdir -p "$dest"
dest=$(cd "$dest" && pwd)
build=$(mktemp -d "$dest/.fylsync-engine.XXXXXX")
trap 'rm -rf "$build"' EXIT
sh "$here/extract.sh" "$build"
xcrun clang++ -std=c++20 -arch "$arch" -mmacosx-version-min=15.0 -Wall -Wextra -Werror \
    -O2 -I "$build" -c "$here/FylSyncEngine.cpp" -o "$build/FylSyncEngine.o"
xcrun ar rcs "$build/libFylSync.a" "$build/FylSyncEngine.o"
mv "$build/libFylSync.a" "$1"
