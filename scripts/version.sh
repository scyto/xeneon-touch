#!/usr/bin/env bash
# Prints the build's version label and build number.
#   On a v* tag:  v0.2.0        (formal release, from main)
#   Otherwise:    dev-1a2b3c4   (dev build; "-dirty" if there are uncommitted changes)
# Usage: scripts/version.sh [label|number|marketing|all]   (all: the three, one per line)
set -euo pipefail
cd "$(dirname "$0")/.."
tag=$(git describe --tags --exact-match --match 'v*' 2>/dev/null || true)
if [ -n "$tag" ]; then label=$tag; else label="dev-$(git rev-parse --short=7 HEAD)"; fi
git diff --quiet HEAD -- 2>/dev/null || label="$label-dirty"
last=$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null || echo v0.0.0)
case "${1:-label}" in
  label) echo "$label" ;;
  number) git rev-list --count HEAD ;;
  marketing) echo "${last#v}" ;;
  all) echo "$label"; git rev-list --count HEAD; echo "${last#v}" ;;
esac
