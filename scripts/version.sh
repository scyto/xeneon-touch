#!/usr/bin/env bash
# Prints the build's version label and build number.
#   On a v* tag:  v0.2.0        (formal release, from main)
#   Otherwise:    dev-1a2b3c4   (dev build; "-dirty" if there are uncommitted changes)
# The bridge firmware's label names the last commit that changed the firmware, so apps built from other commits carry the
# same one. Its build number is USB bcdDevice: 0x1000 plus the hours from 2026-12-01 to that commit, so the apps can tell
# which of two firmwares is newer (older firmware has 0x0100 to 0x0102 there).
# Usage: scripts/version.sh [label|number|marketing|all|firmware]   (all: the three, one per line; firmware: its label and
# build number, one per line)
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
  firmware)
    files=(bridge Shared ':!*.md')
    read -r sha time < <(git log -1 --abbrev=7 --format='%h %ct' -- "${files[@]}")
    if [ -n "$tag" ]; then firmware=$tag; time=$(git log -1 --format=%ct); else firmware="dev-$sha"; fi
    git diff --quiet HEAD -- "${files[@]}" || { firmware="$firmware-dirty"; time=$(date +%s); }
    echo "$firmware"; echo $((0x1000 + (time - 1796083200) / 3600)) ;;
  all) echo "$label"; git rev-list --count HEAD; echo "${last#v}" ;;
esac
