#!/usr/bin/env bash
# The job of .github/workflows/anime.yml: makes the anime files, publishes them on GitHub, and sends
# the same package to GitLab, which puts it on Pages once a week and makes its own if GitHub stops.
#
# Needs GITHUB_TOKEN and TMDB_READ_TOKEN. GITLAB_TOKEN (write_repository) is for the copy; without
# it, or if GitLab refuses, the build on GitHub still counts.
set -euo pipefail

repo="$GITHUB_REPOSITORY"
project="${GITLAB_PROJECT:-Incogone/anicaribe-meta}"
github="https://x-access-token:${GITHUB_TOKEN}@github.com/${repo}.git"
gitlab_public="https://gitlab.com/${project}.git"
export ANIME_STAMP="${ANIME_STAMP:-$(date -u +%Y%m%d-%H%M)}"
git config --global user.name "github-actions[bot]"
git config --global user.email "41898282+github-actions[bot]@users.noreply.github.com"

# The work of the last run. The first time there is none here, so GitLab's is taken: it made the
# anime files until December 2026, on its `cache` branch. To take GitLab's again after a long stop
# (it goes on without GitHub), delete the anime-cache branch here and run the workflow.
echo "::group::Fetch the work of the last run"
rm -rf anime-cache out-anime
git clone -q --depth 1 --branch anime-cache "$github" anime-cache \
  || git clone -q --depth 1 --branch anime-cache "$gitlab_public" anime-cache \
  || git clone -q --depth 1 --branch cache "$gitlab_public" anime-cache
rm -rf anime-cache/.git
find anime-cache -mindepth 1 -maxdepth 1 ! -name 'anime-*.json.gz' -exec rm -rf {} +
ls -la anime-cache
echo "::endgroup::"

# Only the answer's status is printed. The build goes on without TMDB: the other sources still count.
if [ -n "${TMDB_READ_TOKEN:-}" ]; then
  status=$(curl -s -o /dev/null -m 20 -w '%{http_code}' -H "Authorization: Bearer ${TMDB_READ_TOKEN}" \
    https://api.themoviedb.org/3/authentication || true)
  echo "TMDB answered $status"
  if [ "$status" = "401" ]; then
    echo "::warning::TMDB refuses the token. It must be the long API Read Access Token, not the API key. Episode titles and stills are not updated."
    unset TMDB_READ_TOKEN
  fi
else
  echo "::warning::No TMDB token, so episode titles and stills are not updated."
fi

mkdir -p out-anime
bash scripts/anime_stage.sh anime-cache out-anime
python scripts/anime_pack.py check out-anime anime-latest.json

bash scripts/anime_publish.sh github "$github" "$repo" out-anime anime-cache

if [ -n "${GITLAB_TOKEN:-}" ]; then
  bash scripts/anime_publish.sh gitlab "https://oauth2:${GITLAB_TOKEN}@gitlab.com/${project}.git" \
    "$project" out-anime anime-cache \
    || echo "::warning::The anime files were not copied to GitLab."
else
  echo "::warning::No GITLAB_TOKEN secret, so the anime files were not copied to GitLab."
fi

# jsDelivr keeps a branch's files for up to 12 hours unless told that they changed.
curl -fsS -m 30 "https://purge.jsdelivr.net/gh/${repo}@main/anime-latest.json" || true
echo
sha=$(git -C out-anime rev-parse HEAD)
for file in anime-manifest.json anime-detail/0.json.gz anime-bundle/index.json.gz; do
  curl -sS -m 60 -o /dev/null -w "%{http_code} %{size_download} $file\n" \
    "https://cdn.jsdelivr.net/gh/${repo}@${sha}/$file" || true
done
