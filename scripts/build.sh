#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mode="${1:-local}"
if [[ "$mode" != "local" && "$mode" != "release" ]]; then
    printf 'Usage: bash scripts/build.sh [local|release]\n' >&2
    exit 1
fi

build_args=(-c release)
if [[ "$mode" == "release" ]]; then
    build_args+=(--arch arm64 --arch x86_64)
fi

swift build "${build_args[@]}"
bin_dir="$(swift build "${build_args[@]}" --show-bin-path)"
app="build/MacTask.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin_dir/MacTask" "$app/Contents/MacOS/MacTask"
cp scripts/Info.plist "$app/Contents/Info.plist"
cp MacTask/AppIcon.icns "$app/Contents/Resources/"

if [[ "$mode" == "release" ]]; then
    sign_identity="$(python3 scripts/select-identity.py --format sha1)"
    sign_args=(--force --sign "$sign_identity" --options runtime --timestamp)
else
    sign_args=(--force --sign - --options runtime)
fi

sign_ok=0
for attempt in 1 2 3; do
    if codesign "${sign_args[@]}" "$app"; then
        sign_ok=1
        break
    fi
    if [[ "$attempt" -lt 3 ]]; then
        printf 'codesign failed; retrying (%s/3).\n' "$attempt" >&2
        sleep "$((attempt * 3))"
    fi
done
if [[ "$sign_ok" -ne 1 ]]; then
    exit 1
fi

python3 scripts/verify-bundle.py --mode "$mode" "$app"
printf '%s\n' "$PWD/$app"
