#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
default="$PWD/.build"
if [[ ${1:-} == --private-client ]]; then default="$default/private"; fi
out="${BUILD_DIR:-$default}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
dir="$(mktemp -d "$out/build.XXXXXX")"
trap 'rm -rf "$dir"' EXIT
flags=(-O -whole-module-optimization)
if [[ ${1:-} == --preview ]]; then flags=(-D FYLSYNC_SCREENSHOTS); fi
app="$dir/FylSync.app"
mkdir -p "$app/Contents/"{MacOS,Resources} "$dir/FylSync.iconset"
if [[ ${1:-} == --private-client ]]; then
    if [[ $# != 2 || $2 != /* ]]; then
        echo "Supply the absolute path to the private Desktop app JSON." >&2
        exit 2
    fi
    echo "Private build. Anyone with the app can extract the desktop client. Keep it out of public releases." >&2
    python3 -I - "$2" "$app/Contents/Resources/GoogleDesktop.json" <<'CLIENT'
import json, pathlib, sys
source, target = map(pathlib.Path, sys.argv[1:])
try:
    if not source.is_file() or source.stat().st_size >= 65536:
        raise ValueError()
    client = json.loads(source.read_bytes())["installed"]
    cid, secret = client["client_id"], client["client_secret"]
    if not isinstance(cid, str) or not cid.endswith(".apps.googleusercontent.com") or not isinstance(secret, str) or not secret:
        raise ValueError()
except (OSError, KeyError, TypeError, ValueError):
    sys.exit("Invalid Desktop app JSON.")
target.write_text(json.dumps({"installed": {"client_id": cid, "client_secret": secret}}))
CLIENT
fi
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
