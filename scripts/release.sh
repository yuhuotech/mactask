#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

notary_profile="${MACTASK_NOTARY_PROFILE:-mactask-notary}"
notary_credentials=(--keychain-profile "$notary_profile")
if [[ -n "${MACTASK_NOTARY_KEYCHAIN:-}" ]]; then
    notary_credentials+=(--keychain "$MACTASK_NOTARY_KEYCHAIN")
fi

release_name="$(python3 scripts/release-metadata.py)"
sign_identity="$(python3 scripts/select-identity.py --format sha1)"
export MACTASK_SIGN_IDENTITY="$sign_identity"

retry_apple_tool() {
    local attempt
    for attempt in 1 2 3 4; do
        if "$@"; then return 0; fi
        if [[ "$attempt" -lt 4 ]]; then
            printf 'Apple tool failed; retrying (%s/4).\n' "$attempt" >&2
            sleep "$((attempt * 5))"
        fi
    done
    return 1
}

notarize() {
    local package="$1" report="$2" submit_status=0 submission_id
    xcrun notarytool submit "$package" "${notary_credentials[@]}" --wait --output-format json > "$report.json" || submit_status=$?
    submission_id="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id", ""))' "$report.json" 2>/dev/null || true)"
    if [[ -n "$submission_id" ]]; then
        xcrun notarytool log "$submission_id" "${notary_credentials[@]}" "$report-log.json" || true
    fi
    if [[ "$submit_status" -ne 0 ]]; then return "$submit_status"; fi
    python3 -c 'import sys; from pathlib import Path; sys.path.insert(0, "scripts"); from release_lib import parse_notary_result; sid, st = parse_notary_result(Path(sys.argv[1]).read_text()); print(f"Notarization: {st} ({sid})")' "$report.json"
}

bash scripts/build.sh release

archive="$PWD/build/$release_name.zip"
disk_image="$PWD/build/$release_name.dmg"
rm -f "$archive" "$disk_image" "$archive.sha256" "$disk_image.sha256"

ditto -c -k --sequesterRsrc --keepParent build/MacTask.app "$archive"
notarize "$archive" build/notarization
retry_apple_tool xcrun stapler staple build/MacTask.app
retry_apple_tool xcrun stapler validate build/MacTask.app
retry_apple_tool spctl --assess --type execute --verbose=2 build/MacTask.app

rm -f "$archive"
ditto -c -k --sequesterRsrc --keepParent build/MacTask.app "$archive"

python3 scripts/create-dmg.py build/MacTask.app "$disk_image"
retry_apple_tool codesign --force --sign "$sign_identity" --timestamp "$disk_image"
notarize "$disk_image" build/notarization-dmg
retry_apple_tool xcrun stapler staple "$disk_image"
retry_apple_tool xcrun stapler validate "$disk_image"

for extension in zip dmg; do
    (cd build && shasum -a 256 "$release_name.$extension" > "$release_name.$extension.sha256")
done

python3 scripts/generate-manifest.py "$archive" "$PWD/build/latest.json"

python3 scripts/verify-release.py
printf 'Release: %s\nRelease: %s\nManifest: %s\n' "$archive" "$disk_image" "$PWD/build/latest.json"
