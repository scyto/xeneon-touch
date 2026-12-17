#!/usr/bin/env bash
# Generates the Xcode project from project.yml and builds the app and driver with version stamping. Extra arguments
# go to xcodebuild (e.g. archive settings). Needs XcodeGen (brew install xcodegen).
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate --quiet
{ read -r label; read -r number; read -r marketing; } < <(scripts/version.sh all)
xcodebuild -project XeneonTouch.xcodeproj -scheme XeneonTouch -allowProvisioningUpdates \
  XT_VERSION="$label" CURRENT_PROJECT_VERSION="$number" MARKETING_VERSION="$marketing" \
  "$@"
