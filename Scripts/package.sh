#!/bin/bash
set -euo pipefail

# Полная сборка и проверка поставки выполняются только в CI
cd "$(dirname "${BASH_SOURCE[0]}")/.."
[[ "$(uname -m)" == "arm64" ]]

swift build -c release --arch arm64
bin_dir="$(swift build -c release --arch arm64 --show-bin-path)"
workspace="$(mktemp -d "${TMPDIR:-/tmp}/RecordingPath.XXXXXX")"
trap 'rm -rf "$workspace"' EXIT
app="$workspace/RecordingPath.app"
mkdir -p "$app/Contents/MacOS" dist

ditto "$bin_dir/RecordingPath" "$app/Contents/MacOS/RecordingPath"
ditto Resources/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"

verify_app() {
    local bundle="$1"
    local executable="$bundle/Contents/MacOS/RecordingPath"
    plutil -lint "$bundle/Contents/Info.plist"
    cmp Resources/Info.plist "$bundle/Contents/Info.plist"
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Contents/Info.plist")" == "com.yarikmix.RecordingPath" ]]
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$bundle/Contents/Info.plist")" == "RecordingPath" ]]
    test -x "$executable"
    test -f "$bundle/Contents/_CodeSignature/CodeResources"
    [[ "$(lipo -archs "$executable")" == "arm64" ]]
    codesign --verify --deep --strict --verbose=2 "$bundle"
    codesign --display --verbose=4 "$bundle" 2>&1 | grep -Fx 'Signature=adhoc'
}

verify_app "$app"
rm -f dist/RecordingPath.zip
ditto -c -k --sequesterRsrc --keepParent "$app" dist/RecordingPath.zip
mkdir "$workspace/unpacked"
ditto -x -k dist/RecordingPath.zip "$workspace/unpacked"
verify_app "$workspace/unpacked/RecordingPath.app"
