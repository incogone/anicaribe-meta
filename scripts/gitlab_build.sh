#!/usr/bin/env bash
# The GitLab pipeline's one job, `pages` (see .gitlab-ci.yml). GitHub makes both the manga index and
# the anime files every day and copies them here; this job keeps them on GitLab Pages, and makes
# them itself when GitHub stops. Each time it asks three questions:
#
# 1. Is the manga index here a week old? Then GitHub has stopped sending it: build it here. That
#    takes 45 to 65 minutes. (Or FORCE_BUILD is "true".)
# 2. Are the anime files here a week old? Then GitHub has stopped sending those: make them here, in
#    about 15 minutes. (Or ANIME_ONLY is "true".)
# 3. Does Pages need the newest of both? Yes after 1 or 2, when its anime files are a week old, and
#    when GitHub's copy cannot be read and Pages does not serve the newest yet. (Or FORCE_DEPLOY is
#    "true", which never builds.) That takes a few minutes.
#
# If none of these holds, it exits with code 3, which .gitlab-ci.yml allows. A `pages` job that
# succeeds replaces the Pages site, so ending this way leaves it as it is, and costs seconds of CI
# time.
#
# The app reads GitLab's copy from Pages, not from the repository: GitLab allows only 60
# unauthenticated requests an hour from one IP address to the repository, and 1,000 every 50
# seconds to Pages. On Pages the manga index and the anime files share one folder, named after the
# index's commit, with latest.json beside it. Versions 1.1.5 build 10 to 12 of the app read the
# anime files only from there, so Pages gets new ones every week even while GitHub is well.
set -euo pipefail

project="$CI_PROJECT_PATH"
pages_url="${PAGES_URL:-https://incogone.gitlab.io/anicaribe-meta}"
github_latest="${GITHUB_LATEST:-https://cdn.jsdelivr.net/gh/incogone/anicaribe-meta@main/latest.json}"
# Reads go through the job's own token, so they do not count as unauthenticated traffic.
reader="https://gitlab-ci-token:${CI_JOB_TOKEN}@gitlab.com/${project}.git"
anime_days="${ANIME_AFTER_DAYS:-6.5}"

build=false
make_anime=false
deploy=false
if [ "${FORCE_DEPLOY:-false}" = "true" ]; then
  deploy=true
elif [ "${ANIME_ONLY:-false}" = "true" ]; then
  make_anime=true
else
  if [ "${FORCE_BUILD:-false}" = "true" ] || ! python scripts/pointer.py fresh latest.json --days "${BUILD_AFTER_DAYS:-6.5}"; then
    build=true
  fi
  # Before the first copy from GitHub, the only anime files are the ones Pages serves.
  if ! python scripts/pointer.py anime-fresh anime-latest.json "$pages_url/latest.json" --days "$anime_days"; then
    make_anime=true
  fi
fi
if { [ "$build" = true ] || [ "$make_anime" = true ]; } && [ -z "${GITLAB_TOKEN:-}" ]; then
  # A build could not be published without it; what is already here can still go on Pages.
  echo "WARNING: the copy here needs a new build, but the GITLAB_TOKEN CI/CD variable is missing." >&2
  build=false
  make_anime=false
fi

if [ "$build" = true ] || [ "$make_anime" = true ]; then
  deploy=true
elif [ "$deploy" = false ]; then
  here=$(python scripts/pointer.py commit latest.json)
  served=$(python scripts/pointer.py commit "$pages_url/latest.json" 2> /dev/null || echo none)
  newer_anime=false
  if python scripts/pointer.py anime-newer anime-latest.json "$pages_url/latest.json"; then newer_anime=true; fi
  if [ "$here" = "$served" ] && [ "$newer_anime" = false ]; then
    echo "Nothing to do: Pages already serves $here and the newest anime files."
    exit 3
  fi
  if [ "$newer_anime" = true ] \
    && ! python scripts/pointer.py anime-fresh "$pages_url/latest.json" --days "$anime_days"; then
    echo "The anime files on Pages are a week old: putting the newest there."
    deploy=true
  elif ! python scripts/pointer.py reachable "$github_latest"; then
    echo "GitHub's copy cannot be read: putting the newest here on Pages."
    deploy=true
  else
    echo "Nothing to do: GitHub's copy can be read, so the app uses that and Pages is left as it is."
    exit 3
  fi
fi

apt-get update -qq > /dev/null
apt-get install -y -qq --no-install-recommends git ca-certificates curl > /dev/null
git config --global user.name "AniCaribe index (GitLab CI)"
git config --global user.email "noreply@gitlab.com"
export ANIME_STAMP="$(date -u +%Y%m%d-%H%M)"

if [ "$build" = true ] || [ "$make_anime" = true ]; then
  remote="https://oauth2:${GITLAB_TOKEN}@gitlab.com/${project}.git"
  # Publishing the build needs GITLAB_TOKEN to be allowed to push. Check that before the 15 or more
  # minutes of building (a dry run sends nothing), so a token that has expired or lacks the
  # write_repository scope fails the job in seconds.
  if ! GIT_TERMINAL_PROMPT=0 git push --dry-run -q "$remote" HEAD:refs/heads/push-check; then
    echo "ERROR: the GITLAB_TOKEN CI/CD variable cannot push to this repository, so a build could" >&2
    echo "not be published. Replace it with a personal access token that has the write_repository" >&2
    echo "scope and has not expired." >&2
    exit 1
  fi
fi

# A job here may run for 3 hours, and the free plan has 400 minutes a month, so:
# - AniList is not read in full (that takes almost 3 hours: AniList allows 30 pages a minute).
#   The copy of it on the cache branch is updated for 35 minutes, while MangaDex is read anyway:
#   new titles, titles releasing or about to, and the next stretch of the rest.
# - The slower catalogues are read again once a month, not weekly, and a read stops after an
#   hour; one that fails or stops short keeps its copy for another month.
if [ "$build" = true ]; then
  stamp="$ANIME_STAMP"
  git clone -q --depth 1 --branch cache "$reader" cache || mkdir -p cache
  rm -rf cache/.git
  python scripts/build.py --out out --cache cache --previous latest.json --refresh-after 28 \
    --anilist-minutes 35 --slow-minutes 60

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

# The anime files are published apart from the index, as GitHub does it. Never a reason not to put
# the manga index on Pages: if they cannot be made, the last ones are used again.
anime_made=false
if [ "$make_anime" = true ]; then
  # Until December 2026 the stage's work was kept on the `cache` branch.
  git clone -q --depth 1 --branch anime-cache "$reader" anime-cache \
    || git clone -q --depth 1 --branch cache "$reader" anime-cache
  rm -rf anime-cache/.git
  find anime-cache -mindepth 1 -maxdepth 1 ! -name 'anime-*.json.gz' -exec rm -rf {} +
  mkdir -p out-anime
  if bash scripts/anime_stage.sh anime-cache out-anime \
    && python scripts/anime_pack.py check out-anime anime-latest.json \
    && bash scripts/anime_publish.sh gitlab "$remote" "$project" out-anime anime-cache; then
    anime_made=true
  else
    echo "WARNING: the anime files could not be made" >&2
    if [ "$build" != true ]; then exit 1; fi
    rm -rf out-anime
  fi
fi
if [ "$anime_made" = false ]; then
  if ! git clone -q --depth 1 --branch anime-data "$reader" out-anime; then
    # Pages holds the only anime files there are; putting the index there alone would remove them.
    echo "ERROR: there are no anime files in this repository to put on Pages with the index." >&2
    exit 1
  fi
fi
rm -rf out-anime/.git

mkdir -p "public/$sha"
cp -r out/. "public/$sha/"
python scripts/anime_pack.py carry out-anime "public/$sha"
python scripts/pointer.py write --manifest "public/$sha/manifest.json" --commit "$sha" --host gitlab \
  --repo "$project" --pages-url "$pages_url" --out public/latest.json
cat public/latest.json
echo "Pages will serve $sha at $pages_url/$sha/"
