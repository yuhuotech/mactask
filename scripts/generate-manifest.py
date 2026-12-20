#!/usr/bin/env python3
"""Generate latest.json update manifest for the built release ZIP."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import sys

from release_lib import DEFAULT_REPO, ReleaseError, build_latest_manifest


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path, help="Path to notarized release ZIP")
    parser.add_argument("output", type=Path, help="Output path for latest.json")
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent.parent)
    default_tag = (
        os.environ.get("GITHUB_REF_NAME")
        if os.environ.get("GITHUB_REF_TYPE") == "tag"
        else None
    )
    parser.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY") or DEFAULT_REPO)
    parser.add_argument("--tag", default=default_tag or None)
    args = parser.parse_args(argv)

    try:
        manifest = build_latest_manifest(args.root, args.archive, repo=args.repo, tag=args.tag)
    except ReleaseError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(args.output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
