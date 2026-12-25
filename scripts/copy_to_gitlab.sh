#!/usr/bin/env bash
# Copies the build GitHub has just published to the GitLab copy of this repository, so the app can
# still read the index when GitHub or jsDelivr cannot serve it. Run by .github/workflows/build.yml
# after the data is published, with DATA_SHA and STAMP set by the publish step.
#
# It needs the GITLAB_TOKEN secret: a GitLab personal access token with the write_repository
# scope. Without it, nothing is copied and the run still succeeds.
set -euo pipefail

if [ -z "${GITLAB_TOKEN:-}" ]; then
  echo "No GITLAB_TOKEN secret, so the GitLab copy is not updated."
  exit 0
fi
project="${GITLAB_PROJECT:-Incogone/anicaribe-meta}"
remote="https://oauth2:${GITLAB_TOKEN}@gitlab.com/${project}.git"

# The data commit itself, so both copies hold the same commit, and its tag.
git -C out push -q --force "$remote" data "data-${STAMP}"

# The slower catalogues, so a build on GitLab starts from the same copies GitHub has. They are laid
# over GitLab's branch rather than replacing it, so a catalogue only GitLab could read is kept.
# GitHub's copy of AniList replaces GitLab's whole, as its number of files can differ. The anime
# stage's work was on this branch until it got its own (anime-cache, see anime_publish.sh); it is
# dropped here once GitLab has that branch.
if git -C cache rev-parse -q --verify HEAD > /dev/null; then
  rm -rf gitlab-cache
  if git clone -q --depth 1 --branch cache "$remote" gitlab-cache; then
    rm -rf gitlab-cache/.git
  else
    mkdir -p gitlab-cache
  fi
  if compgen -G "cache/anilist-*.json.gz" > /dev/null; then
    rm -f gitlab-cache/anilist-*.json.gz
  fi
  if git ls-remote --exit-code --heads "$remote" anime-cache > /dev/null; then
    rm -f gitlab-cache/anime-*.json.gz
  fi
  tar -C cache --exclude=.git -cf - . | tar -C gitlab-cache -xf -
  (
    cd gitlab-cache
    git init -q -b cache
    git add -A
    git commit -q -m "Catalogue copies $(date -u +%Y-%m-%d) (from GitHub)"
    # Like GitHub's, the cache branch is always a single commit.
    git push -q --force "$remote" cache
  )
fi

# GitLab's own latest.json, which points at GitLab, with the code kept the same as GitHub's.
rm -rf gitlab-main
git clone -q --depth 1 --branch main "$remote" gitlab-main
rm -rf gitlab-main/scripts
cp -r scripts .gitlab-ci.yml README.md LICENSE .gitignore gitlab-main/
python scripts/pointer.py write --manifest out/manifest.json --commit "$DATA_SHA" --host gitlab \
  --repo "$project" --out gitlab-main/latest.json
cd gitlab-main
git add -A
git commit -q -m "Point at data ${STAMP} (copied from GitHub) [skip ci]"
git push -q origin HEAD:main

# Keep the last 14 data tags, as GitHub does.
old=$(git ls-remote --tags origin 'data-*' | sed 's#.*refs/tags/##' | grep -v '\^{}' | sort | head -n -14 || true)
if [ -n "$old" ]; then
  # shellcheck disable=SC2086
  git push -q origin --delete $old
fi
echo "Copied data ${STAMP} to gitlab.com/${project}"
