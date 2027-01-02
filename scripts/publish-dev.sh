#!/usr/bin/env bash
# Publishes a dev build of one app as a pre-release, so the apps can find and download it without signing in. Each has its own
# tag, <app>-dev-<sha>: on a repo with immutable releases a published release can't change, and its tag can't be used again.
# Keeps the newest two of each app.
# Usage: scripts/publish-dev.sh <mac|windows> <title> <notes> <files...>   (in a workflow, with GH_TOKEN)
#        scripts/publish-dev.sh <mac|windows>   prints the commit of the newest one, or nothing
set -euo pipefail
app=$1 R=$GITHUB_REPOSITORY
published() {   # newest first
  gh api "repos/$R/releases?per_page=100" --jq "[.[] | select((.draft | not) and (.tag_name | startswith(\"$app-dev-\")))] | sort_by(.published_at) | reverse | .[].tag_name"
}
if [ $# = 1 ]; then published | sed -n "1s/^$app-dev-//p"; exit; fi

title=$2 notes=$3; shift 3
tag=$app-dev-${GITHUB_SHA::7}
case $(gh release view "$tag" --repo "$R" --json isDraft --jq .isDraft 2>/dev/null || true) in
  false) echo "$tag is already published"; exit ;;
  true) gh release delete "$tag" --repo "$R" --yes ;;   # left by a run that stopped halfway
esac
# A draft until all files are there.
gh release create "$tag" "$@" --repo "$R" --draft --prerelease --target "$GITHUB_SHA" --title "$title dev-${GITHUB_SHA::7}" --notes "$notes"
gh release edit "$tag" --repo "$R" --draft=false --prerelease
published | tail -n +3 | while read -r old; do gh release delete "$old" --repo "$R" --yes --cleanup-tag; done
