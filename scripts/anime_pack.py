"""Pack the anime data for the index, and keep its work between runs on the cache branch.

The anime stage (scripts/anime_stage.sh) runs konoha_build.py, skip_index_build.py and recs_build.py
in a work directory. Those write one small file per title, which suits building but not serving:
tens of thousands of files per build is too many to publish every week. This turns them into the
published layout, grouped by AniList id (`id // 100`, about 10 KB compressed per file):

    anime-detail/{g}.json.gz     id -> title page record (AniList record, season chain, recommendations, logo)
    anime-episodes/{g}.json.gz   id -> episode list (TMDB titles and stills, ani.zip scores)
    anime-skip/{g}.json.gz       id -> AniSkip timings for every episode copied
    anime-mal/{m}.json.gz        MyAnimeList anime id -> AniList id, grouped by `mal // 1000`
    anime-schedule/{YYYY-MM}.json.gz   every airing in the month, a week either side
    anime-backdrops.json.gz      id -> a wide picture, for titles AniList has no banner for
    anime-recs/neighbours-v1.tsv.gz    the title-to-title graph the app recommends from
    anime-bundle/index.json.gz   the offline catalogue the app ships with
    anime-bundle/id-map.json.gz  AniList id -> MyAnimeList, TMDB, TVDB, Kitsu, AniDB, Simkl, Bangumi ids

and records what it wrote in anime-manifest.json, and under "anime" in manifest.json if OUT has one.

The anime files are published as a package of their own (scripts/anime_publish.sh): with the manga
index they would pass jsDelivr's 150 MB limit. GitLab Pages, which has no such limit, serves both in
one folder, which `carry` puts together.

Usage:
    python scripts/anime_pack.py publish WORK OUT        # WORK/data -> OUT/anime-*
    python scripts/anime_pack.py cache-pack WORK CACHE   # WORK -> CACHE/anime-*.json.gz
    python scripts/anime_pack.py cache-unpack CACHE WORK
    python scripts/anime_pack.py carry FROM OUT          # copy the anime files of another build into OUT
    python scripts/anime_pack.py check OUT LATEST        # is OUT fit to replace what LATEST points at?
"""
from __future__ import annotations

import gzip
import json
import os
import pathlib
import shutil
import sys
from datetime import datetime, timezone

GROUP = 100
MAL_GROUP = 1000
# Formats left out of the offline catalogue the app bundles: anime music videos are not something
# anyone opens an anime app to find, and they are an eighth of the catalogue.
BUNDLE_DROP_FORMATS = {"MUSIC"}
# Each cache file is kept under this, compressed, so that one can be committed through GitLab's
# web API when the cache has to be seeded from a PC.
CACHE_PART_BYTES = 14_000_000
# jsDelivr serves packages up to 150 MB and files up to 20 MB; stop a little before either.
MAX_PACKAGE_BYTES = 145_000_000
MAX_FILE_BYTES = 19_000_000
# A build that lost more than this share of the titles, or of those with episodes, is a fault.
MAX_LOSS = 0.10
SUMMARY = "anime-manifest.json"
PUBLISHED = ("anime-detail", "anime-episodes", "anime-skip", "anime-mal", "anime-schedule", "anime-recs", "anime-bundle")


def write_gz(path: pathlib.Path, value) -> int:
    path.parent.mkdir(parents=True, exist_ok=True)
    data = json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()
    # mtime=0, so a file whose contents did not change is byte for byte the same in git.
    with open(path, "wb") as raw, gzip.GzipFile(fileobj=raw, mode="wb", compresslevel=9, mtime=0) as gz:
        gz.write(data)
    return path.stat().st_size


def read_json(path: pathlib.Path):
    return json.loads(path.read_text(encoding="utf-8"))


def grouped(items: dict[int, object], size: int) -> dict[int, dict[str, object]]:
    groups: dict[int, dict[str, object]] = {}
    for key in sorted(items):
        groups.setdefault(key // size, {})[str(key)] = items[key]
    return groups


def publish(work: pathlib.Path, out: pathlib.Path) -> int:
    data = work / "data"
    if not (data / "index.json").exists():
        raise SystemExit(f"{data / 'index.json'} is missing: run konoha_build.py emit first")
    for name in PUBLISHED:
        shutil.rmtree(out / name, ignore_errors=True)
    (out / "anime-backdrops.json.gz").unlink(missing_ok=True)

    details: dict[int, object] = {}
    episodes: dict[int, object] = {}
    for shard in (data / "anime").iterdir():
        for title in shard.iterdir():
            if not title.name.isdigit():
                continue
            anilist_id = int(title.name)
            if (title / "index.json").exists():
                details[anilist_id] = read_json(title / "index.json")
            if (title / "episodes.json").exists():
                episodes[anilist_id] = read_json(title / "episodes.json")

    mal: dict[int, int] = {}
    mappings = data / "mappings" / "mal"
    if mappings.exists():
        for shard in mappings.iterdir():
            for path in shard.glob("*.json"):
                mal[int(path.stem)] = read_json(path)["anilist_id"]

    skip: dict[int, object] = {}
    if (work / "skip").exists():
        for path in (work / "skip").glob("*.json"):
            skip[int(path.stem)] = read_json(path)

    bytes_written = 0
    files = 0
    for folder, items, size in (
        ("anime-detail", details, GROUP),
        ("anime-episodes", episodes, GROUP),
        ("anime-skip", skip, GROUP),
        ("anime-mal", mal, MAL_GROUP),
    ):
        for group, members in grouped(items, size).items():
            bytes_written += write_gz(out / folder / f"{group}.json.gz", members)
            files += 1

    months = []
    for path in sorted((data / "schedule").glob("*.json")) if (data / "schedule").exists() else []:
        bytes_written += write_gz(out / "anime-schedule" / f"{path.stem}.json.gz", read_json(path))
        months.append(path.stem)
        files += 1

    if (data / "backdrops.json").exists():
        bytes_written += write_gz(out / "anime-backdrops.json.gz", read_json(data / "backdrops.json"))
        files += 1

    recs = data / "recs" / "neighbours-v1.tsv.gz"
    if recs.exists():
        (out / "anime-recs").mkdir(parents=True, exist_ok=True)
        shutil.copyfile(recs, out / "anime-recs" / recs.name)
        bytes_written += recs.stat().st_size
        files += 1

    catalogue = [row for row in read_json(data / "index.json") if row.get("format") not in BUNDLE_DROP_FORMATS]
    bytes_written += write_gz(out / "anime-bundle" / "index.json.gz", catalogue)
    id_map = read_json(data / "id-map.json")
    bytes_written += write_gz(out / "anime-bundle" / "id-map.json.gz", id_map)
    files += 2

    summary = {
        "built": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "group": GROUP,
        "malGroup": MAL_GROUP,
        "titles": len(details),
        "withEpisodes": len(episodes),
        "withSkipTimes": len(skip),
        "malIds": len(mal),
        "scheduleMonths": months,
        "recommendations": recs.exists(),
        "bundleTitles": len(catalogue),
        "files": files,
        "bytes": bytes_written,
    }
    (out / SUMMARY).write_text(json.dumps(summary, indent=1) + "\n", encoding="utf-8")
    merge_manifest(out, summary)
    print(json.dumps(summary, indent=1))
    return 0


def merge_manifest(out: pathlib.Path, summary: dict | None) -> None:
    """Records the anime summary in OUT/manifest.json (written by build.py), and its bytes in the total."""
    path = out / "manifest.json"
    if not path.exists():
        return
    manifest = read_json(path)
    previous = (manifest.get("anime") or {}).get("bytes") or 0
    if summary is None:
        manifest.pop("anime", None)
    else:
        manifest["anime"] = summary
    if isinstance(manifest.get("bytes"), int):
        manifest["bytes"] += (summary or {}).get("bytes", 0) - previous
    path.write_text(json.dumps(manifest, ensure_ascii=False, indent=1), encoding="utf-8")


def carry(previous: pathlib.Path, out: pathlib.Path) -> int:
    """Copies another build's anime files into OUT: an anime package, or a build that holds both."""
    found = False
    for name in PUBLISHED:
        if (previous / name).exists():
            shutil.rmtree(out / name, ignore_errors=True)
            shutil.copytree(previous / name, out / name)
            found = True
    if (previous / "anime-backdrops.json.gz").exists():
        shutil.copyfile(previous / "anime-backdrops.json.gz", out / "anime-backdrops.json.gz")
    summary = None
    if found and (previous / SUMMARY).exists():
        summary = read_json(previous / SUMMARY)
        shutil.copyfile(previous / SUMMARY, out / SUMMARY)
    elif found and (previous / "manifest.json").exists():
        summary = read_json(previous / "manifest.json").get("anime")
    merge_manifest(out, summary)
    print(f"carried the anime files of {previous}" if found else f"{previous} holds no anime files")
    return 0 if found else 1


def check(out: pathlib.Path, latest: pathlib.Path) -> int:
    """Exits 1 when OUT's anime files should not replace the ones LATEST points at."""
    summary = read_json(out / SUMMARY)
    problems = []
    sizes = {path: path.stat().st_size for path in out.rglob("*") if path.is_file() and ".git" not in path.parts}
    if sum(sizes.values()) > MAX_PACKAGE_BYTES:
        problems.append(f"the package is {sum(sizes.values()) / 1e6:.0f} MB, too close to jsDelivr's limit of 150")
    problems += [f"{path.relative_to(out)} is {size / 1e6:.0f} MB, too close to jsDelivr's limit of 20"
                 for path, size in sizes.items() if size > MAX_FILE_BYTES]
    previous = (read_json(latest).get("anime") or {}) if latest.exists() else {}
    for key in ("titles", "withEpisodes"):
        before, now = previous.get(key) or 0, summary.get(key) or 0
        if now == 0 or now < before * (1 - MAX_LOSS):
            problems.append(f"{key} went from {before} to {now}")
    for problem in problems:
        print(f"ERROR: not publishing: {problem}", file=sys.stderr)
    if not problems:
        print(f"fit to publish: {len(sizes)} files, {sum(sizes.values()) / 1e6:.1f} MB, {summary['titles']} titles")
    return 1 if problems else 0


# ---------------------------------------------------------------- the work cache

def cache_sources(work: pathlib.Path) -> dict[str, dict[str, object]]:
    """Everything worth keeping between runs, as named collections of JSON values."""
    def folder(path: pathlib.Path) -> dict[str, object]:
        if not path.exists():
            return {}
        values = {}
        for file in sorted(path.glob("*.json")):
            try:
                values[file.stem] = read_json(file)
            except (OSError, json.JSONDecodeError):
                continue
        return values

    sources = {
        "episodes": folder(work / "episodes"),
        "anizip": folder(work / "anizip"),
        "skip": folder(work / "skip"),
        "schedule": folder(work / "data" / "schedule"),
    }
    if (work / "catalog.json").exists():
        sources["catalog"] = {str(entry["id"]): entry for entry in read_json(work / "catalog.json")}
    for name, path in (("recs-deep", work / "recs-deep.json"), ("id-map", work / "data" / "id-map.json")):
        if path.exists():
            sources[name] = {"value": read_json(path)}
    return sources


def cache_pack(work: pathlib.Path, cache: pathlib.Path) -> int:
    cache.mkdir(parents=True, exist_ok=True)
    for old in cache.glob("anime-*.json.gz"):
        old.unlink()
    total = 0
    for name, values in cache_sources(work).items():
        part, parts, size = {}, 0, 0
        for key, value in values.items():
            text = json.dumps(value, ensure_ascii=False, separators=(",", ":"))
            # Compressed, the work data is about a sixth of its text; split before a part could
            # pass the limit.
            if part and size + len(text) > CACHE_PART_BYTES * 5:
                total += write_gz(cache / f"anime-{name}-{parts}.json.gz", part)
                part, parts, size = {}, parts + 1, 0
            part[key] = value
            size += len(text)
        if part or parts == 0:
            total += write_gz(cache / f"anime-{name}-{parts}.json.gz", part)
            parts += 1
        print(f"  {name}: {len(values)} in {parts} file(s)")
    print(f"cache: {total / 1e6:.1f} MB")
    return 0


def cache_unpack(cache: pathlib.Path, work: pathlib.Path) -> int:
    collections: dict[str, dict] = {}
    for path in sorted(cache.glob("anime-*.json.gz")):
        name = path.name[len("anime-"):].rsplit("-", 1)[0]
        with gzip.open(path, "rt", encoding="utf-8") as handle:
            collections.setdefault(name, {}).update(json.load(handle))
    if not collections:
        print("no anime work in the cache")
        return 0

    def write(path: pathlib.Path, value) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")

    for name, target in (("episodes", work / "episodes"), ("anizip", work / "anizip"),
                         ("skip", work / "skip"), ("schedule", work / "data" / "schedule")):
        for key, value in collections.get(name, {}).items():
            write(target / f"{key}.json", value)
    if "catalog" in collections:
        entries = sorted(collections["catalog"].values(), key=lambda entry: entry["id"])
        write(work / "catalog.json", entries)
    if "recs-deep" in collections:
        write(work / "recs-deep.json", collections["recs-deep"]["value"])
    if "id-map" in collections:
        write(work / "data" / "id-map.json", collections["id-map"]["value"])
    print("unpacked " + ", ".join(f"{name} {len(values)}" for name, values in collections.items()))
    return 0


def main(argv: list[str]) -> int:
    if len(argv) != 3 or argv[0] not in {"publish", "cache-pack", "cache-unpack", "carry", "check"}:
        print(__doc__)
        return 2
    command, first, second = argv[0], pathlib.Path(argv[1]), pathlib.Path(argv[2])
    commands = {"publish": publish, "cache-pack": cache_pack, "cache-unpack": cache_unpack, "carry": carry, "check": check}
    return commands[command](first, second)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
