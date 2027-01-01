#!/usr/bin/env bash
# Prints which apps the changes since a commit affect, as mac=true|false and windows=true|false. mac includes the driver
# and the bridge firmware. Without a commit to compare with, both.
# Usage: scripts/changed.sh [base commit]
set -euo pipefail
cd "$(dirname "$0")/.."
mac=false windows=false
if [ -n "${1:-}" ] && base=$(git merge-base "$1" HEAD 2>/dev/null); then
  files=$(git diff --name-only --no-renames "$base" HEAD)
  while IFS= read -r file; do
    case "$file" in
      '') ;;
      windows/* | docs/edid/*) windows=true ;;      # the app contains the EDID
      docs/* | *.md | THIRD_PARTY_NOTICES.txt) ;;
      bridge/*) mac=true windows=true ;;            # both apps contain the firmware
      App/* | Driver/* | display/* | tests/* | tools/* | project.yml) mac=true ;;
      *) mac=true windows=true ;;                   # Shared, scripts, workflows, and anything new
    esac
  done <<< "$files"
else
  mac=true windows=true
fi
echo "mac=$mac"
echo "windows=$windows"
