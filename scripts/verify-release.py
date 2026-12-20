#!/usr/bin/env python3
"""Verify the distributed ZIP and DMG, including stapled tickets and Gatekeeper assessment."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from release_lib import (
    APP_NAME,
    DEFAULT_REPO,
    ReleaseError,
    load_release_metadata,
    retry_command,
    validate_latest_manifest,
    verify_bundle,
)


def detach_dmg(mount: Path) -> None:
    """Detach a mounted DMG, retrying transient Spotlight Resource busy errors before forcing."""
    try:
        retry_command(["hdiutil", "detach", str(mount)], attempts=4, base_delay=2.0, runner=subprocess.run)
    except subprocess.CalledProcessError:
        subprocess.run(["hdiutil", "detach", "-force", str(mount)], check=True)


def verify_app(app: Path) -> None:
    verify_bundle(app, mode="release")
    retry_command(["xcrun", "stapler", "validate", str(app)])
    retry_command(["spctl", "--assess", "--type", "execute", "--verbose=2", str(app)])


def verify_release_artifacts(root: Path, build_dir: Path | None = None) -> None:
    meta = load_release_metadata(root)
    build = build_dir or (root / "build")
    name = meta.release_name

    for extension in ("zip", "dmg"):
        subprocess.run(["shasum", "-a", "256", "-c", f"{name}.{extension}.sha256"], cwd=build, check=True)

    manifest_path = build / "latest.json"
    if not manifest_path.is_file():
        raise ReleaseError(f"Missing update manifest: {manifest_path}")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    repo = os.environ.get("GITHUB_REPOSITORY") or DEFAULT_REPO
    validate_latest_manifest(manifest, meta, build / f"{name}.zip", repo=repo)

    image = build / f"{name}.dmg"
    subprocess.run(["hdiutil", "verify", str(image)], check=True)
    subprocess.run(["codesign", "--verify", "--strict", str(image)], check=True)
    retry_command(["xcrun", "stapler", "validate", str(image)])
    retry_command(
        ["spctl", "--assess", "--type", "open", "--context", "context:primary-signature", "--verbose=2", str(image)]
    )

    with tempfile.TemporaryDirectory(prefix="mactask-release-check-") as temp:
        unpacked = Path(temp) / "zip"
        subprocess.run(["ditto", "-x", "-k", str(build / f"{name}.zip"), str(unpacked)], check=True)
        zip_app = unpacked / f"{APP_NAME}.app"
        verify_app(zip_app)

        mount = Path(temp) / "dmg"
        mount.mkdir()
        subprocess.run(
            ["hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", str(mount), str(image)],
            check=True,
        )
        try:
            apps_link = mount / "Applications"
            if not apps_link.is_symlink() or apps_link.readlink() != Path("/Applications"):
                raise ReleaseError("DMG must contain an /Applications symlink")
            dmg_app = mount / f"{APP_NAME}.app"
            verify_app(dmg_app)
            for relative in ("Contents/Info.plist", f"Contents/MacOS/{APP_NAME}"):
                if (dmg_app / relative).read_bytes() != (zip_app / relative).read_bytes():
                    raise ReleaseError(f"Mismatch between ZIP and DMG artifact: {relative}")
        finally:
            detach_dmg(mount)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument("--build-dir", type=Path, default=None)
    args = parser.parse_args(argv)

    try:
        verify_release_artifacts(args.root, build_dir=args.build_dir)
    except (ReleaseError, subprocess.CalledProcessError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    print("PASS: ZIP and DMG signatures, notarization tickets, Universal app, and matching binaries")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
