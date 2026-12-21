"""Writes latest.json, the file the app reads first, and answers questions about one.

    python scripts/pointer.py write --manifest out/manifest.json --commit SHA --host github|gitlab \
        --repo OWNER/NAME [--pages-url URL] --out latest.json
    python scripts/pointer.py fresh latest.json --days 6.5
    python scripts/pointer.py commit latest.json|URL
    python scripts/pointer.py reachable URL
    python scripts/pointer.py anime-fresh latest.json|URL [...] --days 6.5

`fresh` exits 0 when the build that latest.json points at is younger than --days, and 1 when it is
older or cannot be read. `anime-fresh` does the same for the newest anime files any of the given
copies holds. `commit` prints the commit a latest.json (a file or an address) names, and
exits 1 if it cannot be read. `reachable` exits 0 when the address serves a latest.json.

On GitLab the files are served by GitLab Pages, under a folder named after the commit. GitLab's raw
file addresses allow only 60 requests an hour from one IP address, which a few phones sharing one
connection would use up; Pages allows 1,000 every 50 seconds.
"""
from __future__ import annotations

import argparse
import json
import sys
import urllib.request
from datetime import datetime, timedelta, timezone

PAGES_URL = "https://incogone.gitlab.io/anicaribe-meta"


def addresses(host: str, repo: str, commit: str, pages_url: str) -> tuple[str, str | None]:
    """Where a commit's files are served from on each host: the main address and a fallback."""
    if host == "github":
        return f"https://cdn.jsdelivr.net/gh/{repo}@{commit}/", f"https://raw.githubusercontent.com/{repo}/{commit}/"
    if host == "gitlab":
        return f"{pages_url.rstrip('/')}/{commit}/", None
    raise SystemExit(f"Unknown host {host!r}")


def read(source: str) -> dict:
    if source.startswith("https://"):
        request = urllib.request.Request(source, headers={"User-Agent": "anicaribe-meta-ci"})
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.load(response)
    with open(source, encoding="utf-8") as handle:
        return json.load(handle)


def commit(args) -> int:
    try:
        print(read(args.source)["commit"])
        return 0
    except Exception as error:  # an address that is down or missing is an answer, not a crash
        print(f"{args.source}: {error}", file=sys.stderr)
        return 1


def reachable(args) -> int:
    try:
        return 0 if read(args.url).get("commit") else 1
    except Exception as error:
        print(f"{args.url}: {error}", file=sys.stderr)
        return 1


def write(args) -> int:
    with open(args.manifest, encoding="utf-8") as handle:
        manifest = json.load(handle)
    base, fallback = addresses(args.host, args.repo, args.commit, args.pages_url)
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
    # Only builds made with the anime stage hold the anime files (anime-*/); the app reads those
    # from the newest copy that says it has them, which may be older than the newest copy.
    anime = manifest.get("anime")
    if anime:
        latest["anime"] = {"built": anime.get("built"), "titles": anime.get("titles")}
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


def anime_fresh(args) -> int:
    """Exits 0 when any of the sources says it has anime files built less than --days ago."""
    newest = None
    for source in args.sources:
        try:
            built = (read(source).get("anime") or {}).get("built")
            if built:
                when = datetime.fromisoformat(built.replace("Z", "+00:00"))
                newest = when if newest is None else max(newest, when)
        except Exception as error:  # a copy that cannot be read has no anime files to offer
            print(f"{source}: {error}", file=sys.stderr)
    if newest is None:
        print("No copy here has anime files; treating them as old")
        return 1
    age = datetime.now(timezone.utc) - newest
    print(f"The newest anime files here were built {age.total_seconds() / 86400:.1f} days ago")
    return 0 if age < timedelta(days=args.days) else 1


def main() -> int:
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    w = commands.add_parser("write")
    w.add_argument("--manifest", required=True)
    w.add_argument("--commit", required=True)
    w.add_argument("--host", required=True, choices=["github", "gitlab"])
    w.add_argument("--repo", required=True, help="owner/name on that host")
    w.add_argument("--pages-url", default=PAGES_URL, help="the GitLab Pages site, for --host gitlab")
    w.add_argument("--out", required=True)
    f = commands.add_parser("fresh")
    f.add_argument("latest")
    f.add_argument("--days", type=float, required=True)
    c = commands.add_parser("commit")
    c.add_argument("source")
    r = commands.add_parser("reachable")
    r.add_argument("url")
    a = commands.add_parser("anime-fresh")
    a.add_argument("sources", nargs="+", help="latest.json files or addresses")
    a.add_argument("--days", type=float, required=True)
    args = parser.parse_args()
    handlers = {"write": write, "fresh": fresh, "commit": commit, "reachable": reachable, "anime-fresh": anime_fresh}
    return handlers[args.command](args)


if __name__ == "__main__":
    sys.exit(main())
