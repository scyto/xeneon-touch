#!/usr/bin/env bash
# Builds the app and driver with version stamping. Extra arguments go to xcodebuild (e.g. archive settings).
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -project XeneonTouch.xcodeproj -scheme XeneonTouch -allowProvisioningUpdates \
  XT_VERSION="$(scripts/version.sh label)" \
  CURRENT_PROJECT_VERSION="$(scripts/version.sh number)" \
  MARKETING_VERSION="$(scripts/version.sh marketing)" \
  "$@"
