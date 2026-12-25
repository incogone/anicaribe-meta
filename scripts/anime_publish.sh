#!/usr/bin/env bash
# Publishes the anime files as a package of their own, to one host.
#
#   bash scripts/anime_publish.sh github|gitlab REMOTE OWNER/NAME OUT CACHE
#
# OUT holds the anime files (anime_pack.py publish) and CACHE the stage's work (cache-pack). OUT goes
# to the `anime-data` branch and a dated tag, CACHE to the `anime-cache` branch, and anime-latest.json
# on `main` is pointed at the new files last, so a push that fails half-way changes nothing for the
# app. Run again for another host, it sends the same commits, so both hosts hold the same package.
#
# ANIME_STAMP names the tag; the caller sets it once for every host.
set -euo pipefail

host="$1"
remote="$2"
repo="$3"
out="$4"
cache="$5"
: "${ANIME_STAMP:?set ANIME_STAMP, for example to the output of: date -u +%Y%m%d-%H%M}"
here="$PWD"

# Both branches always hold a single commit, so the repository does not grow with every build. The
# tags keep the last few packages reachable while apps may still be reading them.
commit_all() {
  local folder="$1" branch="$2" message="$3"
  if [ ! -d "$folder/.git" ]; then
    git -C "$folder" init -q -b "$branch"
    git -C "$folder" add -A
    git -C "$folder" commit -q -m "$message"
  fi
}
commit_all "$cache" anime-cache "Anime work $ANIME_STAMP"
commit_all "$out" anime-data "Anime data $ANIME_STAMP"
git -C "$out" tag -f "anime-$ANIME_STAMP" > /dev/null
sha=$(git -C "$out" rev-parse HEAD)

git -C "$cache" push -q --force "$remote" anime-cache
git -C "$out" push -q --force "$remote" anime-data "anime-$ANIME_STAMP"

# The manga build may push to main at the same moment, so start again from the new main if it did.
pointed=false
for attempt in 1 2 3 4 5; do
  work=$(mktemp -d)
  git clone -q --depth 1 --branch main "$remote" "$work/main"
  python scripts/pointer.py write-anime --manifest "$out/anime-manifest.json" --commit "$sha" \
    --host "$host" --repo "$repo" --out "$work/main/anime-latest.json"
  cd "$work/main"
  git add anime-latest.json
  git diff --cached --quiet || git commit -q -m "Point at anime data $ANIME_STAMP [skip ci]"
  if git push -q origin HEAD:main; then
    pointed=true
  fi
  cd "$here"
  rm -rf "$work"
  if [ "$pointed" = true ]; then break; fi
  echo "main moved on (attempt $attempt); trying again"
  sleep $((attempt * 3))
done
if [ "$pointed" != true ]; then
  echo "ERROR: could not update anime-latest.json on $host" >&2
  exit 1
fi

old=$(git ls-remote --tags "$remote" 'anime-*' | sed 's#.*refs/tags/##' | grep -v '\^{}' | sort | head -n -7 || true)
if [ -n "$old" ]; then
  # shellcheck disable=SC2086
  git push -q "$remote" --delete $old
fi
echo "Published anime data $ANIME_STAMP ($sha) on $host"
