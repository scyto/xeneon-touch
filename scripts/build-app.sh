#!/usr/bin/env bash
# Generates the Xcode project from project.yml and builds the app and driver with version stamping. Extra arguments
# go to xcodebuild (e.g. archive settings). Needs XcodeGen (brew install xcodegen).
# XT_LOCAL_SIGNING=1 (CI): sign with the certificate and profiles installed on this Mac only, without signing in to
# the developer account (the runner user has no Apple ID).
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate --quiet
# Bundle the firmware: CI downloads it to build/firmware; locally, use the last bridge/build.sh output.
if [ ! -f build/firmware/xeneon_bridge.uf2 ] && [ -f bridge/build-ci/xeneon_bridge.version ]; then
  mkdir -p build/firmware && cp bridge/build-ci/xeneon_bridge.uf2 bridge/build-ci/xeneon_bridge.version build/firmware/
fi
{ read -r label; read -r number; read -r marketing; } < <(scripts/version.sh all)
{ read -r driver; read -r driver_number; } < <(scripts/version.sh driver)
account=(-allowProvisioningUpdates)
[ "${XT_LOCAL_SIGNING:-}" = 1 ] && account=()
xcodebuild -project XeneonTouch.xcodeproj -scheme XeneonTouch ${account[@]+"${account[@]}"} \
  XT_VERSION="$label" CURRENT_PROJECT_VERSION="$number" MARKETING_VERSION="$marketing" \
  XT_DRIVER_VERSION="$driver" XT_DRIVER_NUMBER="$driver_number" \
  "$@"
