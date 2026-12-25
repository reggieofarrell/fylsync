#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || ( $# -eq 1 && "${1:-}" != --preview ) ]]; then
    echo "Usage: $0 [--preview]" >&2
    exit 2
fi
out="${BUILD_DIR:-$PWD/.build}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
dir="$(mktemp -d "$out/build.XXXXXX")"
trap 'rm -rf "$dir"' EXIT
flags=(-O -whole-module-optimization)
if [[ ${1:-} == --preview ]]; then flags=(-D FYLSYNC_SCREENSHOTS); fi
app="$dir/FylSync.app"
mkdir -p "$app/Contents/"{MacOS,Resources} "$dir/FylSync.iconset"
cp Resources/Info.plist "$app/Contents/"
cp Engine/upstream/License.txt "$app/Contents/Resources/FreeFileSync.txt"
if [[ -e NOTICE.md ]]; then cp NOTICE.md "$app/Contents/Resources/"; fi
xcrun swift Scripts/Icon.swift "$dir/FylSync.iconset"
iconutil -c icns "$dir/FylSync.iconset" -o "$app/Contents/Resources/FylSync.icns"
build_arch() {
    local cpu="$1"
    FYLSYNC_ARCH="$cpu" Engine/build.sh "$dir/libFylSync-$cpu.a"
    xcrun swiftc -swift-version 5 -target "${cpu}-apple-macosx15.0" "${flags[@]}" -import-objc-header Engine/FylSyncEngine.h Core/*.swift Drive/*.swift Engine/Tree.swift App/*.swift "$dir/libFylSync-$cpu.a" -lc++ -framework CoreFoundation -o "$dir/FylSync-$cpu"
}
build_arch arm64 &
first=$!
status=0
build_arch x86_64 || status=$?
wait "$first" || status=$?
if (( status != 0 )); then exit "$status"; fi
xcrun lipo -create "$dir/FylSync-arm64" "$dir/FylSync-x86_64" -output "$app/Contents/MacOS/FylSync"
xcrun lipo "$app/Contents/MacOS/FylSync" -verify_arch arm64 x86_64
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
if [[ -e "$out/FylSync.app" ]]; then
  if [[ ! -f "$out/FylSync.app/Contents/Info.plist" || "$(plutil -extract CFBundleIdentifier raw "$out/FylSync.app/Contents/Info.plist")" != org.fylsync.FylSync ]]; then
    echo "An unrelated application named FylSync already exists in the build folder." >&2; exit 1
  fi
  mv "$out/FylSync.app" "$dir/old.app"
fi
mv "$app" "$out/FylSync.app"
echo "Built $out/FylSync.app"
