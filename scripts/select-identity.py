#!/usr/bin/env python3
"""Resolve an unambiguous Developer ID Application SHA-1 from the macOS keychain."""

from __future__ import annotations

import argparse
import os
import sys

from release_lib import DEFAULT_TEAM_ID, ReleaseError, resolve_local_identity


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--identity", default=os.environ.get("MACTASK_SIGN_IDENTITY", ""))
    parser.add_argument("--team-id", default=os.environ.get("APPLE_TEAM_ID", DEFAULT_TEAM_ID))
    parser.add_argument("--keychain", default=os.environ.get("MACTASK_NOTARY_KEYCHAIN", ""))
    parser.add_argument("--format", choices=("sha1", "name", "summary"), default="sha1")
    args = parser.parse_args(argv)

    try:
        chosen = resolve_local_identity(
            requested=args.identity,
            team_id=args.team_id,
            keychain=args.keychain or None,
        )
    except ReleaseError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    if args.format == "sha1":
        print(chosen.sha1)
    elif args.format == "name":
        print(chosen.name)
    else:
        expiry = chosen.not_after.strftime("%Y-%m-%d") if chosen.not_after else "unknown"
        print(f"{chosen.sha1} | {chosen.name} | expires {expiry}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
