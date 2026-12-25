#!/bin/bash
# Personal test build. No external signing, publishing or installation.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || ( $# -eq 1 && "${1:-}" != --preview ) ]]; then
    echo "Usage: $0 [--preview]" >&2
    exit 2
fi
out="${BUILD_DIR:-$PWD/.build}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
BUILD_DIR="$out" Scripts/build.sh "$@"
"$out/FylSync.app/Contents/MacOS/FylSync" --self-test
tmp="$(mktemp -d "$out/kit.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
kit="$tmp/kit"
src="$tmp/FylSync"
mkdir "$kit" "$src"
rsync -a --include='docs/.nojekyll' --exclude='.*' --exclude='*.[jJ][sS][oO][nN]' --exclude='*.p12' --exclude='*.keychain-db' --exclude='Drive-roundtrip-*' --exclude='DriveTestRunner' --exclude='__pycache__' App Core Drive Engine Tests Scripts Resources docs COPYING NOTICE.md README.md CHANGELOG.md "$src/"
( cd "$tmp" && COPYFILE_DISABLE=1 zip -q -r "$kit/FylSync-Source.zip" FylSync )
ditto --norsrc "$out/FylSync.app" "$kit/FylSync.app"
cp README.md "$kit/Read me.md"
cp Drive/SETUP.md "$kit/Google Drive.md"
cp NOTICE.md "$kit/NOTICE.md"
cp CHANGELOG.md "$kit/CHANGELOG.md"
cp COPYING "$kit/COPYING"
ln -s /Applications "$kit/Applications"
codesign --verify --strict --deep "$kit/FylSync.app"
version="$(plutil -extract CFBundleShortVersionString raw "$kit/FylSync.app/Contents/Info.plist")"
hdiutil create -quiet -srcfolder "$kit" -volname "FylSync $version Preview" -fs HFS+ -format UDZO "$tmp/FylSync.dmg"
hdiutil verify "$tmp/FylSync.dmg"
cp "$kit/FylSync-Source.zip" "$out/FylSync-Source.zip"
mv "$tmp/FylSync.dmg" "$out/FylSync.dmg"
echo "Packaged FylSync.app, FylSync.dmg and FylSync-Source.zip in $out"
