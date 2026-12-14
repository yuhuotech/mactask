#!/usr/bin/env python3
"""Validate release versions and output consistent distribution metadata."""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import sys

from release_lib import ReleaseError, load_release_metadata


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--github-output", type=Path, help="Append release outputs to GITHUB_OUTPUT")
    parser.add_argument("--require-tag", action="store_true", help="Require matching GITHUB_REF_NAME tag")
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent.parent)
    args = parser.parse_args(argv)

    try:
        meta = load_release_metadata(args.root, env=os.environ, require_tag=args.require_tag)
    except ReleaseError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    if args.github_output:
        with args.github_output.open("a", encoding="utf-8") as output:
            output.write(f"version={meta.version}\nbuild={meta.build}\nname={meta.release_name}\n")
    print(meta.release_name)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
