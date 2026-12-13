#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
bin_dir="$(swift build -c release --show-bin-path)"
app="build/MacTask.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin_dir/MacTask" "$app/Contents/MacOS/MacTask"
cp scripts/Info.plist "$app/Contents/Info.plist"
cp MacTask/AppIcon.icns "$app/Contents/Resources/"
codesign --force --sign - --options runtime "$app"
codesign --verify --strict "$app"
printf '%s\n' "$PWD/$app"
