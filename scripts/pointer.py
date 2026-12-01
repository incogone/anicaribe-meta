"""Writes latest.json, the file the app reads first, and tells how old one is.

    python scripts/pointer.py write --manifest out/manifest.json --commit SHA --host github|gitlab \
        --repo OWNER/NAME --out latest.json
    python scripts/pointer.py fresh latest.json --days 6.5

`fresh` exits 0 when the build that latest.json points at is younger than --days, and 1 when it is
older or cannot be read.
"""
from __future__ import annotations

import argparse
import json
import sys
from datetime import datetime, timedelta, timezone


def addresses(host: str, repo: str, commit: str) -> tuple[str, str | None]:
    """Where a commit's files are served from on each host: the main address and a fallback."""
    if host == "github":
        return f"https://cdn.jsdelivr.net/gh/{repo}@{commit}/", f"https://raw.githubusercontent.com/{repo}/{commit}/"
    if host == "gitlab":
        return f"https://gitlab.com/{repo}/-/raw/{commit}/", None
    raise SystemExit(f"Unknown host {host!r}")


def write(args) -> int:
    with open(args.manifest, encoding="utf-8") as handle:
        manifest = json.load(handle)
    base, fallback = addresses(args.host, args.repo, args.commit)
    latest = {
        "schema": manifest["schema"],
        "built": manifest["built"],
        "commit": args.commit,
        "host": args.host,
        "base": base,
    }
    if fallback:
        latest["fallback"] = fallback
    latest["counts"] = manifest["counts"]
    latest["bytes"] = manifest.get("bytes")
    with open(args.out, "w", encoding="utf-8") as handle:
        json.dump(latest, handle, indent=2)
        handle.write("\n")
    return 0


def fresh(args) -> int:
    try:
        with open(args.latest, encoding="utf-8") as handle:
            built = json.load(handle)["built"]
        age = datetime.now(timezone.utc) - datetime.fromisoformat(built.replace("Z", "+00:00"))
    except (OSError, ValueError, KeyError) as error:
        print(f"{args.latest} could not be read ({error}); treating it as old")
        return 1
    print(f"{args.latest} points at a build from {age.total_seconds() / 86400:.1f} days ago")
    return 0 if age < timedelta(days=args.days) else 1


def main() -> int:
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    w = commands.add_parser("write")
    w.add_argument("--manifest", required=True)
    w.add_argument("--commit", required=True)
    w.add_argument("--host", required=True, choices=["github", "gitlab"])
    w.add_argument("--repo", required=True, help="owner/name on that host")
    w.add_argument("--out", required=True)
    f = commands.add_parser("fresh")
    f.add_argument("latest")
    f.add_argument("--days", type=float, required=True)
    args = parser.parse_args()
    return write(args) if args.command == "write" else fresh(args)


if __name__ == "__main__":
    sys.exit(main())
