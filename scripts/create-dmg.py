#!/usr/bin/env python3
"""Create a compressed DMG containing MacTask.app and an /Applications shortcut."""

from __future__ import annotations

import argparse
from pathlib import Path
import sys

from release_lib import ReleaseError, create_dmg


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="Path to MacTask.app")
    parser.add_argument("image", type=Path, help="Output .dmg path")
    args = parser.parse_args(argv)

    try:
        create_dmg(args.app, args.image)
    except ReleaseError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
