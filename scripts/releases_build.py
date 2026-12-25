"""Makes the manga release dates: which chapters came out in the last weeks, and when the next one of
a steady series is expected.

    python scripts/releases_build.py --out out-releases [--previous DIR] [--full]

The dates come from MangaUpdates' release list (https://www.mangaupdates.com/releases), which has no
future ones: nobody publishes those. It says who released a chapter, on which day, and when that was
entered, which is the time shown when it agrees with the day. The app keeps the list on the device
and picks out the titles on the reader's own lists there, so nobody is told what they read.

Only titles AniList has are kept, since only those can be on a reader's list, and only the last
DAYS days. MangaUpdates does not allow its database to be copied in bulk, so this must stay a list
of recent releases. Between full reads, a run reads only the newest days again.

releases.json.gz:

    {"schema": 1, "built": "…Z", "read": "…Z", "from": "2026-10-26", "source": "MangaUpdates",
     "titles": {"<AniList id>": [[when, chapter, [group…]], …newest first], …},
     "next":   {"<AniList id>": [[when, chapter, group, days between chapters], …soonest first], …}}

`when` is a Unix time in seconds, or a "YYYY-MM-DD" text when only the day is known. `chapter` is
MangaUpdates' text ("12", "12-13", "Oneshot"), "v3" for a whole volume, or null.
"""
from __future__ import annotations

import argparse
import gzip
import json
import os
import re
import statistics
import sys
import time
from collections import defaultdict
from datetime import date, datetime, timedelta, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from net import fetch, log  # noqa: E402

DAYS_API = "https://api.mangaupdates.com/v1/releases/days"
LATEST = "https://raw.githubusercontent.com/incogone/anicaribe-meta/main/latest.json"
NAME = "releases.json.gz"
SCHEMA = 1

DAYS = 60            # how far back releases are kept
AGAIN = 6            # the newest days, read again on every run: entries are added late and corrected
FULL_AFTER = 7       # days between full reads, which also pick up titles matched since
PAUSE = 0.6          # seconds between requests; MangaUpdates allows about 2 a second
FEWEST_TITLES = 1500  # fewer than this means the read went wrong (there were 3,300 in December 2026)

# When the next chapter can be estimated. Tried on four months of releases (December 2026): with
# these, 87% of the estimates were within a day of the chapter and 69% within three hours. Series
# that come out monthly were within a day less than half the time, so they get none.
GAPS_NEEDED = 3
GAPS_USED = 8
STEADY = 0.75
LONGEST_GAP = 20
SAME_BATCH = 0.5     # chapters released within this many days of each other are one release
LATE_FOR = 2         # days an estimate stays after its time passed without the chapter

DAY = 86400


def read_releases(since):
    """MangaUpdates' releases dated `since` or later: {release id: [series, day, time, chapter, groups]}."""
    found, page = {}, 1
    while True:
        data, _ = fetch(f"{DAYS_API}?page={page}&include_metadata=true")
        results = data.get("results") or []
        for result in results:
            record = result.get("record") or {}
            series = ((result.get("metadata") or {}).get("series") or {}).get("series_id")
            day = record.get("release_date") or ""
            if not series or not re.fullmatch(r"\d{4}-\d\d-\d\d", day) or day < since:
                continue
            found[record["id"]] = [
                series, day, (record.get("time_added") or {}).get("timestamp"),
                chapter_text(record.get("volume"), record.get("chapter")),
                [g["name"] for g in record.get("groups") or [] if g.get("name")],
            ]
        # A page holds two whole days, newest first.
        oldest = min((r["record"]["release_date"] for r in results), default="")
        if not results or oldest < since or page > DAYS:
            return found
        page += 1
        time.sleep(PAUSE)


def chapter_text(volume, chapter):
    chapter = " ".join(str(chapter or "").split())
    if chapter:
        return chapter
    volume = " ".join(str(volume or "").split())
    return f"v{volume}" if volume else None


def moment(day, added):
    """The time a release was entered, when that was on the day it is dated; otherwise the day.

    The day is the one where the person entering it lives, so it can be a day off in UTC."""
    if added and abs((datetime.fromtimestamp(added, timezone.utc).date() - date.fromisoformat(day)).days) <= 1:
        return added
    return day


def seconds(when):
    if isinstance(when, int):
        return when
    return int(datetime.fromisoformat(when + "T12:00:00+00:00").timestamp())


def next_chapter(text):
    """"12" → "13", "12-13" → "14"; None when the chapters are not simply counted."""
    match = re.fullmatch(r"(?:\d+-)?(\d+)", text or "")
    return str(int(match.group(1)) + 1) if match else None


def expected(rows, now):
    """When each group's next chapter is due, for the groups that keep a steady pace."""
    by_group = defaultdict(list)
    for when, chapter, groups in rows:
        for group in groups:
            by_group[group].append((seconds(when), chapter))
    found = {}
    for group, releases in by_group.items():
        releases.sort(key=lambda r: r[0])
        times = [releases[0][0]]
        for at, _ in releases[1:]:
            if at - times[-1] > SAME_BATCH * DAY:
                times.append(at)
        gaps = [b - a for a, b in zip(times, times[1:])][-GAPS_USED:]
        if len(gaps) < GAPS_NEEDED:
            continue
        usual = statistics.median(gaps)
        steady = sum(abs(g - usual) <= max(DAY, 0.1 * usual) for g in gaps) / len(gaps)
        due = int(times[-1] + usual)
        last = [c for at, c in releases if at >= times[-1]]
        if steady < STEADY or usual > LONGEST_GAP * DAY or due < now - LATE_FOR * DAY:
            continue
        if any("end" in (c or "").lower() for c in last):  # "120 (end)", "85 (end s2)"
            continue
        numbers = [int(n) for n in map(next_chapter, last) if n]
        chapter = str(max(numbers)) if numbers else None
        # Two groups on the same chapter are one entry, the one that is due first.
        key = chapter or group
        if key not in found or due < found[key][0]:
            found[key] = [due, chapter, group, round(usual / DAY, 1)]
    return sorted(found.values(), key=lambda e: e[0])


def merge(rows):
    """One row for a chapter that is listed once for each group on the same day, newest first."""
    merged = {}
    for day, when, chapter, groups in sorted(rows, key=lambda r: (seconds(r[1]), r[2] or "")):
        key = (day, chapter)
        if chapter and key in merged:
            merged[key][2].extend(g for g in groups if g not in merged[key][2])
        else:
            merged[key if chapter else (day, chapter, len(merged))] = [when, chapter, list(groups)]
    return sorted(merged.values(), key=lambda r: seconds(r[0]), reverse=True)


def day_of(when):
    return when if isinstance(when, str) else datetime.fromtimestamp(when, timezone.utc).date().isoformat()


def shift(day, days):
    return (date.fromisoformat(day) + timedelta(days=days)).isoformat()


def same(row, other):
    return row[1] == other[1] and abs(seconds(row[0]) - seconds(other[0])) <= DAY


def load(folder):
    if not folder or not os.path.exists(os.path.join(folder, NAME)):
        return None
    try:
        with gzip.open(os.path.join(folder, NAME), "rt", encoding="utf-8") as handle:
            data = json.load(handle)
        return data if data.get("schema") == SCHEMA and data.get("titles") else None
    except (OSError, ValueError) as error:
        log(f"The last copy cannot be read ({error}); reading everything")
        return None


def read_map():
    """MangaUpdates series id → the AniList ids of that work, from the index published last."""
    latest, _ = fetch(LATEST)
    text = gzip_json(latest["fallback"] + "maps/mangaupdates.json.gz")
    ids = defaultdict(list)
    for entry, series in text.items():
        if entry.isdigit():
            ids[int(series, 36)].append(entry)
    return ids


def gzip_json(url):
    import urllib.request

    from net import USER_AGENT
    for attempt in range(5):
        try:
            request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
            with urllib.request.urlopen(request, timeout=90) as response:
                return json.loads(gzip.decompress(response.read()))
        except OSError as error:
            if attempt == 4:
                raise
            log(f"  {error} from {url[:70]}; trying again")
            time.sleep(5 * (attempt + 1))


def build(previous, ids, now, full):
    today = datetime.fromtimestamp(now, timezone.utc).date()
    first = (today - timedelta(days=DAYS)).isoformat()
    again = first if full else (today - timedelta(days=AGAIN)).isoformat()
    fresh = read_releases(again)
    log(f"MangaUpdates: {len(fresh)} releases since {again}")
    if not fresh:
        raise RuntimeError("MangaUpdates listed no releases at all")
    titles = defaultdict(list)
    for series, day, added, chapter, groups in fresh.values():
        for entry in ids.get(series, ()):
            titles[entry].append([day, moment(day, added), chapter, groups])
    rows = {entry: merge(found) for entry, found in titles.items()}
    if not full:
        # The file keeps the time a release was entered, which can be a day off the day it is dated.
        # So around `again` it is not known which releases were read again: those are kept unless
        # the same chapter is among them.
        low, high = shift(again, -1), shift(again, 1)
        for entry, old in previous["titles"].items():
            have = rows.get(entry, [])
            kept = [r for r in old if shift(first, -1) <= day_of(r[0]) <= high
                    and (day_of(r[0]) < low or not any(same(r, other) for other in have))]
            if kept:
                rows[entry] = sorted(have + kept, key=lambda r: seconds(r[0]), reverse=True)
    due = {entry: found for entry, found in ((e, expected(r, now)) for e, r in rows.items()) if found}
    stamp = datetime.fromtimestamp(now, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    order = sorted(rows, key=int)
    return {
        "schema": SCHEMA, "built": stamp, "read": stamp if full else previous["read"], "from": first,
        "source": "MangaUpdates",
        "titles": {entry: rows[entry] for entry in order},
        "next": {entry: due[entry] for entry in order if entry in due},
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", required=True)
    parser.add_argument("--previous", help="folder with the last copy, which a run adds the newest days to")
    parser.add_argument("--full", action="store_true", help="read every day again")
    args = parser.parse_args()

    now = int(time.time())
    previous = load(args.previous)
    full = args.full or previous is None
    if not full:
        read = datetime.fromisoformat(previous["read"].replace("Z", "+00:00")).timestamp()
        built = datetime.fromisoformat(previous["built"].replace("Z", "+00:00")).timestamp()
        # After a pause longer than the days read again, the days in between would be missing.
        full = now - read > FULL_AFTER * DAY or now - built > (AGAIN - 2) * DAY
    data = build(previous, read_map(), now, full)
    if len(data["titles"]) < FEWEST_TITLES:
        raise SystemExit(f"Only {len(data['titles'])} titles have releases; keeping the last copy")
    os.makedirs(args.out, exist_ok=True)
    path = os.path.join(args.out, NAME)
    with open(path, "wb") as raw, gzip.GzipFile(fileobj=raw, mode="wb", mtime=0, filename="") as handle:
        handle.write(json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode())
    log(f"{'Full read' if full else 'Update'}: {len(data['titles'])} titles, "
        f"{sum(map(len, data['titles'].values()))} releases, {len(data['next'])} with a next chapter, "
        f"{os.path.getsize(path) // 1024} KB")


if __name__ == "__main__":
    main()
