"""Exits 0 if AniList will answer this machine now, and 1 if it is turning it away.

A build reads AniList about 560 times. GitLab's shared machines reach the internet through
addresses many other jobs use too, and when those have used up AniList's per-address limit, every
request is refused with 429 and the build would spend its whole time waiting. Asking a few times
first costs seconds instead.

    python scripts/anilist_probe.py
"""
from __future__ import annotations

import json
import sys
import time
import urllib.error
import urllib.request

ANILIST = "https://graphql.anilist.co"
QUERY = json.dumps({"query": "{Page(perPage:1){media(sort:ID_DESC){id}}}"}).encode()
TRIES = 4


def main() -> int:
    for attempt in range(1, TRIES + 1):
        request = urllib.request.Request(ANILIST, QUERY, {
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": "AniCaribe-meta/1.0 (+https://github.com/incogone/anicaribe-meta)",
        })
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                remaining = response.headers.get("X-RateLimit-Remaining")
                limit = response.headers.get("X-RateLimit-Limit")
                print(f"AniList answered (attempt {attempt}): {remaining} of {limit} requests left this minute")
                if remaining is not None and limit is not None and int(remaining) < int(limit) // 3:
                    print("Other jobs on this address are using up AniList's limit, so a build would crawl.")
                    return 1
        except urllib.error.HTTPError as error:
            print(f"AniList refused (attempt {attempt}): HTTP {error.code}, Retry-After {error.headers.get('Retry-After')}")
            return 1
        except OSError as error:
            print(f"AniList could not be reached (attempt {attempt}): {error}")
            return 1
        time.sleep(3)
    return 0


if __name__ == "__main__":
    sys.exit(main())
