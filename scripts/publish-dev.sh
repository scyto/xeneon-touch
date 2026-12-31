#!/usr/bin/env bash
# Replaces one of the dev build drafts. Drafts are visible to maintainers only and never published, so they stay editable on
# a repo with immutable releases (published releases can't change their files or move their tag).
# Usage: scripts/publish-dev.sh <tag> <title> <notes> <files...>   (in a workflow, with GH_TOKEN)
set -euo pipefail
tag=$1 title=$2 notes=$3; shift 3
R=$GITHUB_REPOSITORY
# --cleanup-tag: a draft has no tag of its own, but drop any leftover tag so it can't point at older code than the files.
gh release delete "$tag" --repo "$R" --yes --cleanup-tag 2>/dev/null || true
gh api -X DELETE "repos/$R/git/refs/tags/$tag" 2>/dev/null || true
gh release create "$tag" "$@" --repo "$R" --draft --target "$GITHUB_SHA" --title "$title dev-${GITHUB_SHA::7}" --notes "$notes"
