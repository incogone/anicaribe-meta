#!/usr/bin/env bash
# The anime stage: episode lists, title page records, skip times, the airing calendar and the
# recommendation graph, written as the anime-* files (see anime_pack.py). GitHub runs it every day
# (anime_github.sh), and GitLab when GitHub's files stop coming (gitlab_build.sh).
#
#   bash scripts/anime_stage.sh CACHE OUT
#
# CACHE is a checkout of the anime-cache branch: the stage's work from the last run is unpacked from
# it and packed back into it. OUT is the folder being published. Each step has a time limit, so a
# slow or failing source costs minutes, not the job: what it did not reach keeps its copy from the
# last run. The stage fails only if there is nothing to publish, and the last files then stay.
#
# A run takes 15 to 40 minutes. TMDB needs TMDB_READ_TOKEN; without it episode titles and stills are
# not fetched, and everything else still is.
set -uo pipefail

cache="$1"
out="$2"
export ANIME_WORK="${ANIME_WORK:-$PWD/anime-work}"
episode_minutes="${EPISODE_MINUTES:-12}"
mkdir -p "$ANIME_WORK"

# One step, stopped after $1 minutes. SIGINT first: the catalogue walk saves what it read on it.
step() {
  local minutes="$1"
  shift
  echo "== $* (up to $minutes min)"
  if ! timeout -s INT -k 60 "$((minutes * 60))" "$@"; then
    echo "WARNING: did not finish: $*" >&2
  fi
}

pip install -q --disable-pip-version-check --root-user-action=ignore requests numpy || exit 1
python scripts/anime_pack.py cache-unpack "$cache" "$ANIME_WORK" || exit 1
if [ ! -f "$ANIME_WORK/catalog.json" ]; then
  echo "ERROR: the cache holds no anime catalogue. It is seeded from a full run on a PC." >&2
  exit 1
fi

step 12 python scripts/konoha_build.py catalog --update
if [ -n "${TMDB_READ_TOKEN:-}" ]; then
  step "$((episode_minutes + 3))" python scripts/konoha_build.py episodes --pending --minutes "$episode_minutes"
  step 8 python scripts/konoha_build.py anizip --tmdb-only --minutes 5
else
  echo "WARNING: TMDB_READ_TOKEN is missing, so episode titles and stills are not updated." >&2
fi
step 6 python scripts/konoha_build.py anizip --popular-first --minutes 4
step 8 python scripts/skip_index_build.py crawl --top 1500 --minutes 5
step 8 python scripts/recs_build.py fetch --stale-days 28
step 5 python scripts/recs_build.py emit --out "$ANIME_WORK/data"
step 5 python scripts/konoha_build.py schedule --months 2

python scripts/konoha_build.py emit || exit 1
python scripts/anime_pack.py publish "$ANIME_WORK" "$out" || exit 1
python scripts/anime_pack.py cache-pack "$ANIME_WORK" "$cache" || exit 1
