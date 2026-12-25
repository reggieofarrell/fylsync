#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-only
# Synthetic loopback fixture only. No Drive account or OAuth source is linked.
set -eu
arch="$(uname -m)"
cd "$(dirname "$0")"
here=$PWD
testdir=$(mktemp -d "$here/.transport-XXXXXX")
cleanup() {
    case "$testdir" in
        "$here"/.transport-??????) if [ -d "$testdir" ]; then find "$testdir" -depth -delete; fi ;;
    esac
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
export NO_PROXY=127.0.0.1 no_proxy=127.0.0.1
xcrun swiftc -target "${arch}-apple-macosx15.0" -O \
    "$here/../../Core/Endpoint.swift" "$here/../../Core/StagedFile.swift" "$here/../../Drive/DriveHTTP.swift" "$here/TransportTests.swift" \
    -o "$testdir/transport-tests"
cd "$testdir"
/usr/bin/python3 -I -B "$here/fixture.py" "$testdir/transport-tests"
