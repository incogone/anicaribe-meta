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

# The slower catalogues, so a build on GitLab starts from the same copies GitHub has.
if git -C cache rev-parse -q --verify HEAD > /dev/null; then
  git -C cache push -q --force "$remote" cache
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
