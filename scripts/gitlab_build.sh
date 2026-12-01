#!/usr/bin/env bash
# The GitLab pipeline's one job (see .gitlab-ci.yml). It builds the index here only when the copy on
# GitLab is more than BUILD_AFTER_DAYS old, which only happens once GitHub has stopped copying its
# daily builds across. Otherwise it ends within seconds.
set -euo pipefail

days="${BUILD_AFTER_DAYS:-6.5}"
if [ "${FORCE_BUILD:-false}" != "true" ] && python scripts/pointer.py fresh latest.json --days "$days"; then
  echo "Nothing to do: the copy here is less than $days days old."
  exit 0
fi
if [ -z "${GITLAB_TOKEN:-}" ]; then
  echo "The GITLAB_TOKEN CI/CD variable is missing, so a build could not be published." >&2
  exit 1
fi

apt-get update -qq > /dev/null
apt-get install -y -qq --no-install-recommends git ca-certificates > /dev/null
git config --global user.name "AniCaribe index (GitLab CI)"
git config --global user.email "noreply@gitlab.com"

project="$CI_PROJECT_PATH"
remote="https://oauth2:${GITLAB_TOKEN}@gitlab.com/${project}.git"
stamp=$(date -u +%Y%m%d-%H%M)

git clone -q --depth 1 --branch cache "https://gitlab.com/${project}.git" cache || mkdir -p cache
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
cd ..

python scripts/pointer.py write --manifest out/manifest.json --commit "$sha" --host gitlab \
  --repo "$project" --out latest.json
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
