#!/usr/bin/env bash
# The GitLab pipeline's one job, `pages` (see .gitlab-ci.yml). It ends one of three ways:
#
# 1. The copy here is a week old, so GitHub has stopped sending its builds: build the index here,
#    publish it to this repository, and put it on GitLab Pages. A build takes 45 to 65 minutes.
# 2. GitHub's copy cannot be read, and Pages does not yet serve the newest build here: put that
#    build on Pages, adding the anime files to it first (as in 3) if it is one of GitHub's.
# 3. ANIME_ONLY is "true", or the newest anime files here are a week old: add the anime files to
#    the newest build here without building the manga index again (about 15 minutes, 30 the first
#    time TMDB is read), and publish that. GitHub's builds have no anime files, so while GitHub
#    sends its builds here, this is how the anime files stay fresh: once a week, on top of the
#    newest of GitHub's builds.
# 4. None of these: exit with code 3, which .gitlab-ci.yml allows. A `pages` job that succeeds
#    replaces the Pages site, so ending this way leaves it as it is, and costs seconds of CI time.
#
# The app reads GitLab's copy from Pages, not from the repository: GitLab allows only 60
# unauthenticated requests an hour from one IP address to the repository, and 1,000 every 50
# seconds to Pages. On Pages each build sits in a folder named after its commit, with latest.json
# beside it.
set -euo pipefail

days="${BUILD_AFTER_DAYS:-6.5}"
project="$CI_PROJECT_PATH"
pages_url="${PAGES_URL:-https://incogone.gitlab.io/anicaribe-meta}"
github_latest="https://cdn.jsdelivr.net/gh/incogone/anicaribe-meta@main/latest.json"
# Reads go through the job's own token, so they do not count as unauthenticated traffic.
reader="https://gitlab-ci-token:${CI_JOB_TOKEN}@gitlab.com/${project}.git"

build=false
if [ "${FORCE_BUILD:-false}" = "true" ] || ! python scripts/pointer.py fresh latest.json --days "$days"; then
  build=true
fi
anime_only=false
if [ "${ANIME_ONLY:-false}" = "true" ]; then
  anime_only=true
  build=false
elif [ "$build" = false ] && ! python scripts/pointer.py anime-fresh latest.json "$pages_url/latest.json" \
    --days "${ANIME_AFTER_DAYS:-6.5}"; then
  # The manga index here is recent (GitHub's), but its anime files are a week old or missing.
  anime_only=true
fi
if [ "${FORCE_DEPLOY:-false}" = "true" ]; then
  # Only put the newest build here on Pages; never build.
  build=false
  anime_only=false
fi
if { [ "$build" = true ] || [ "$anime_only" = true ]; } && [ -z "${GITLAB_TOKEN:-}" ]; then
  # A build could not be published without it; the build already here can still go on Pages.
  echo "WARNING: the copy here needs a new build, but the GITLAB_TOKEN CI/CD variable is missing." >&2
  build=false
  anime_only=false
fi

if [ "$build" = false ] && [ "$anime_only" = false ] && [ "${FORCE_DEPLOY:-false}" != "true" ]; then
  here=$(python scripts/pointer.py commit latest.json)
  served=$(python scripts/pointer.py commit "$pages_url/latest.json" 2> /dev/null || echo none)
  if [ "$here" = "$served" ]; then
    echo "Nothing to do: Pages already serves $here."
    exit 3
  fi
  if python scripts/pointer.py reachable "$github_latest" 2> /dev/null; then
    echo "Nothing to do: GitHub's copy can be read, so the app uses that and Pages is left as it is."
    exit 3
  fi
  if [ -n "${GITLAB_TOKEN:-}" ] && ! python scripts/pointer.py anime-fresh latest.json --days 36500 > /dev/null; then
    # The newest build here is one of GitHub's, which has no anime files. Putting it on Pages as it
    # is would take away the anime files Pages serves now, so they are added to it first.
    anime_only=true
  fi
fi

apt-get update -qq > /dev/null
apt-get install -y -qq --no-install-recommends git ca-certificates > /dev/null
git config --global user.name "AniCaribe index (GitLab CI)"
git config --global user.email "noreply@gitlab.com"

if [ "$build" = true ] || [ "$anime_only" = true ]; then
  remote="https://oauth2:${GITLAB_TOKEN}@gitlab.com/${project}.git"
  stamp=$(date -u +%Y%m%d-%H%M)

  # Publishing the build needs GITLAB_TOKEN to be allowed to push. Check that before the 40 or more
  # minutes of building (a dry run sends nothing), so a token that has expired or lacks the
  # write_repository scope fails the job in seconds.
  if ! GIT_TERMINAL_PROMPT=0 git push --dry-run -q "$remote" HEAD:refs/heads/push-check; then
    echo "ERROR: the GITLAB_TOKEN CI/CD variable cannot push to this repository, so a build could" >&2
    echo "not be published. Replace it with a personal access token that has the write_repository" >&2
    echo "scope and has not expired." >&2
    exit 1
  fi

  git clone -q --depth 1 --branch cache "$reader" cache || mkdir -p cache
  rm -rf cache/.git

  # A job here may run for 3 hours, and the free plan has 400 minutes a month, so:
  # - AniList is not read in full (that takes almost 3 hours: AniList allows 30 pages a minute).
  #   The copy of it on the cache branch is updated for 35 minutes, while MangaDex is read anyway:
  #   new titles, titles releasing or about to, and the next stretch of the rest.
  # - The slower catalogues are read again once a month, not weekly, and a read stops after an
  #   hour; one that fails or stops short keeps its copy for another month.
  if [ "$build" = true ]; then
    python scripts/build.py --out out --cache cache --previous latest.json --refresh-after 28 \
      --anilist-minutes 35 --slow-minutes 60
  else
    # The newest build here, to which only the anime files are added.
    git clone -q --depth 1 --branch data "$reader" out
    rm -rf out/.git
  fi

  # The anime files. Never a reason not to publish the manga index: if the stage fails, the
  # previous build's anime files are carried into this one.
  if ! bash scripts/anime_stage.sh cache out; then
    echo "WARNING: the anime stage failed" >&2
    if [ "$anime_only" = true ]; then
      exit 1
    fi
    if git clone -q --depth 1 --branch data "$reader" previous; then
      python scripts/anime_pack.py carry previous out || true
      rm -rf previous
    fi
  fi

  cd cache
  git init -q -b cache
  git add -A
  if git commit -q -m "Catalogue copies $(date -u +%Y-%m-%d)"; then
    git push -q --force "$remote" cache
  fi
  cd ..

  cd out
  git init -q -b data
  git add -A
  git commit -q -m "Data $stamp$([ "$anime_only" = true ] && echo ' (anime files added)')"
  git tag "data-$stamp"
  git push -q --force "$remote" data "data-$stamp"
  sha=$(git rev-parse HEAD)
  rm -rf .git
  cd ..

  python scripts/pointer.py write --manifest out/manifest.json --commit "$sha" --host gitlab \
    --repo "$project" --pages-url "$pages_url" --out latest.json
  git add latest.json
  git commit -q -m "Point at data $stamp (built on GitLab) [skip ci]"
  git pull -q --rebase "$remote" main
  git push -q "$remote" HEAD:main

  old=$(git ls-remote --tags "$remote" 'data-*' | sed 's#.*refs/tags/##' | grep -v '\^{}' | sort | head -n -14 || true)
  if [ -n "$old" ]; then
    # shellcheck disable=SC2086
    git push -q "$remote" --delete $old
  fi
  echo "Published data $stamp on GitLab"
else
  git clone -q --depth 1 --branch data "$reader" out
  sha=$(git -C out rev-parse HEAD)
  rm -rf out/.git
  if [ "$sha" != "$(python scripts/pointer.py commit latest.json)" ]; then
    echo "latest.json names a different commit from the data branch; not deploying." >&2
    exit 1
  fi
fi

mkdir -p "public/$sha"
cp -r out/. "public/$sha/"
python scripts/pointer.py write --manifest out/manifest.json --commit "$sha" --host gitlab \
  --repo "$project" --pages-url "$pages_url" --out public/latest.json
echo "Pages will serve $sha at $pages_url/$sha/"
