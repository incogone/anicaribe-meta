#!/usr/bin/env bash
# Publishes the manga release dates (see releases_build.py) as the `releases` branch, which holds
# that one file and always exactly one commit. Run by .github/workflows/releases.yml.
#
#     bash scripts/releases_publish.sh <folder> <remote> [<remote> …]
set -euo pipefail

folder="$1"
shift
cd "$folder"
rm -rf .git
git init -q -b releases
git add releases.json.gz
git -c user.name="github-actions[bot]" -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
  commit -q -m "Manga releases $(date -u +%Y%m%d-%H%M)"
failed=0
for remote in "$@"; do
  # Never the address itself: it holds the token.
  if git push -q --force "$remote" releases 2> push-error.txt; then
    echo "Published to ${remote##*@}"
  else
    sed -E 's#//[^@/]*@#//#g' push-error.txt >&2
    failed=1
  fi
done
exit "$failed"
