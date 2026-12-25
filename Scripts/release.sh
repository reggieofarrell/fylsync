#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Prepare the public files strictly from the committed tree. No network access.
set -euo pipefail
cd "$(dirname "$0")/.."
commit="$(git rev-parse --verify HEAD)"
mkdir -p .build
tmp="$(mktemp -d "$PWD/.build/release-XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/source" "$tmp/assets"
git archive --format=tar "$commit" | tar -xf - -C "$tmp/source"
version="$(plutil -extract CFBundleShortVersionString raw "$tmp/source/Resources/Info.plist")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
dest="$PWD/.build/releases/v$version"
if [[ -e "$dest" ]]; then
    echo "Already packaged at $dest. Move it aside before rebuilding." >&2
    exit 1
fi
echo "Packaging $commit as v$version"
BUILD_DIR="$tmp/kit" "$tmp/source/Scripts/package.sh"
cp "$tmp/kit/FylSync.dmg" "$tmp/assets/FylSync-$version.dmg"
cp "$tmp/kit/FylSync-Source.zip" "$tmp/assets/FylSync-$version-Source.zip"
(
    cd "$tmp/assets"
    unzip -tq "FylSync-$version-Source.zip"
    shasum -a 256 "FylSync-$version.dmg" "FylSync-$version-Source.zip" > SHA256SUMS
    shasum -a 256 -c SHA256SUMS
)
mkdir -p "$(dirname "$dest")"
mv "$tmp/assets" "$dest"
echo "Prepared $dest for GitHub Releases."
