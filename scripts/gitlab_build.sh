#!/usr/bin/env bash
# The GitLab pipeline's one job, `pages` (see .gitlab-ci.yml). It ends one of three ways:
#
# 1. The copy here is a week old, so GitHub has stopped sending its builds: build the index here,
#    publish it to this repository, and put it on GitLab Pages.
# 2. GitHub's copy cannot be read, and Pages does not yet serve the newest build here: put that
#    build on Pages.
# 3. Neither: exit with code 3, which .gitlab-ci.yml allows. A `pages` job that succeeds replaces
#    the Pages site, so ending this way leaves it as it is, and costs seconds of CI time.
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
if [ "${FORCE_DEPLOY:-false}" = "true" ]; then
  # Only put the newest build here on Pages; never build.
  build=false
fi
if [ "$build" = true ] && [ -z "${GITLAB_TOKEN:-}" ]; then
  # A build could not be published without it; the build already here can still go on Pages.
  echo "WARNING: the copy here needs a new build, but the GITLAB_TOKEN CI/CD variable is missing." >&2
  build=false
fi
if [ "$build" = true ] && ! python scripts/anilist_probe.py; then
  # GitLab's shared machines share their internet addresses with other jobs, and AniList limits
  # each address. When it is refusing this one, a build would spend hours waiting; try again on
  # the next day's run, and meanwhile make sure Pages has the build already here.
  echo "WARNING: AniList is turning this machine away, so the index is not built today." >&2
  build=false
fi

if [ "$build" = false ] && [ "${FORCE_DEPLOY:-false}" != "true" ]; then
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
fi

apt-get update -qq > /dev/null
apt-get install -y -qq --no-install-recommends git ca-certificates > /dev/null
git config --global user.name "AniCaribe index (GitLab CI)"
git config --global user.email "noreply@gitlab.com"

if [ "$build" = true ]; then
  remote="https://oauth2:${GITLAB_TOKEN}@gitlab.com/${project}.git"
  stamp=$(date -u +%Y%m%d-%H%M)

  git clone -q --depth 1 --branch cache "$reader" cache || mkdir -p cache
  rm -rf cache/.git

  # Here the slower catalogues are read again once a month, not weekly: reading them all takes two
  # hours or more, and the free plan has 400 minutes a month.
  python scripts/build.py --out out --cache cache --previous latest.json --refresh-after 28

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
  git commit -q -m "Data $stamp"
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
  echo "Built and published data $stamp on GitLab"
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
