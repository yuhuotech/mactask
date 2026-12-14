#!/usr/bin/env python3
"""Verify MacTask.app bundle layout, architectures, and signature."""

from __future__ import annotations

import argparse
from pathlib import Path
import subprocess
import sys

from release_lib import ReleaseError, verify_bundle


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", nargs="?", type=Path, default=Path("build/MacTask.app"))
    parser.add_argument("--mode", choices=("local", "release"), default="release")
    args = parser.parse_args(argv)

    try:
        verify_bundle(args.app, mode=args.mode)
    except (ReleaseError, subprocess.CalledProcessError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    print(f"PASS: verified {args.app} ({args.mode})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
