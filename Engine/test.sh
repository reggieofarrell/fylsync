#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-only
set -eu
arch="$(uname -m)"
cd "$(dirname "$0")"
here=$PWD
testdir=$(mktemp -d "$here/.engine-test.XXXXXX")
trap 'rm -rf "$testdir"' EXIT
./build.sh "$testdir/libFylSync.a"
xcrun clang -std=c17 -arch ${arch} -mmacosx-version-min=15.0 -Wall -Wextra -Werror -c Tests.c -o "$testdir/Tests.o"
cd "$testdir"
xcrun clang++ -arch ${arch} -mmacosx-version-min=15.0 Tests.o libFylSync.a -framework CoreFoundation -o tests
./tests
xcrun swiftc -target "${arch}-apple-macosx15.0" -import-objc-header "$here/FylSyncEngine.h" \
    "$here/../Core/Endpoint.swift" "$here/../Core/StagedFile.swift" "$here/Tree.swift" "$here/Tests/TreeTests.swift" "$here/Tests/ExecutionTests.swift" \
    libFylSync.a -lc++ -framework CoreFoundation -o tree-tests
./tree-tests
xcrun clang -std=c17 -arch ${arch} -mmacosx-version-min=15.0 -Wall -Wextra -Werror \
    -c "$here/Tests/Boundaries.c" -o Boundaries.o
xcrun clang++ -arch ${arch} -mmacosx-version-min=15.0 Boundaries.o libFylSync.a -framework CoreFoundation -o boundaries
./boundaries
xcrun clang -std=c17 -arch ${arch} -mmacosx-version-min=15.0 -Wall -Wextra -Werror \
    -c "$here/Tests/Execution.c" -o Execution.o
xcrun clang++ -arch ${arch} -mmacosx-version-min=15.0 Execution.o libFylSync.a -framework CoreFoundation -o execution
./execution
if [ "${SANITIZE:-0}" = 1 ]; then
    sh "$here/extract.sh" "$testdir"
    flags="-arch ${arch} -mmacosx-version-min=15.0 -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer -O1 -g"
    xcrun clang++ -std=c++20 $flags -I "$testdir" -c "$here/FylSyncEngine.cpp" -o checked.o
    mkdir checked
    for source in "$here/Tests.c" "$here/Tests/Boundaries.c" "$here/Tests/Execution.c"; do
        xcrun clang -std=c17 $flags -c "$source" -o test.o
        xcrun clang++ $flags test.o checked.o -framework CoreFoundation -o checked/sanitized
        (cd checked && ./sanitized)
    done
fi
