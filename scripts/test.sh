#!/usr/bin/env bash
# Runs the host tests. Usage: scripts/test.sh [c|swift|all]  (default all; swift needs macOS)
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
what=${1:-all}
if [ "$what" != swift ]; then
  # One command per line: set -e ignores a failure on the left of &&.
  ${CXX:-c++} -std=c++17 -Wall -Wextra -Werror -IShared -IDriver tests/touch_logic_test.cpp -o "$out/touch"
  "$out/touch"
  ${CC:-cc} -std=c11 -Wall -Wextra -Werror -IShared -Ibridge/src tests/report_logic_test.c -o "$out/report"
  "$out/report"
  ${CC:-cc} -std=c11 -Wall -Wextra -Werror -IShared -Ibridge/src tests/control_logic_test.c -o "$out/control"
  "$out/control"
fi
if [ "$what" != c ]; then
  swiftc -import-objc-header Shared/XeneonProtocol.h App/Logic.swift App/Updates.swift App/UF2.swift App/ScreenControls.swift tests/swift/main.swift -o "$out/app"
  "$out/app"
fi
