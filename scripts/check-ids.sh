#!/usr/bin/env bash
# Fails if Driver/Info.plist's matching IDs differ from Shared/XeneonProtocol.h.
set -euo pipefail
cd "$(dirname "$0")/.."
h() { printf '%d' "$(awk -v k="$1" '$1=="#define" && $2==k {print $3}' Shared/XeneonProtocol.h)"; }
want_ctl_v=$(h XT_CONTROLLER_VID) want_ctl_p=$(h XT_CONTROLLER_PID) want_br_v=$(h XT_BRIDGE_VID) want_br_p=$(h XT_BRIDGE_PID)
want_lg_v=$(h XT_BRIDGE_LEGACY_VID) want_lg_p=$(h XT_BRIDGE_LEGACY_PID)
pl() { /usr/libexec/PlistBuddy -c "Print :IOKitPersonalities:$1:$2" Driver/Info.plist 2>/dev/null || python3 -c "import plistlib,sys;print(plistlib.load(open('Driver/Info.plist','rb'))['IOKitPersonalities']['$1']['$2'])"; }
fail=0
check() { [ "$(pl "$1" "$2")" = "$3" ] || { echo "Info.plist $1.$2 = $(pl "$1" "$2"), header says $3"; fail=1; }; }
check XeneonTouch VendorID "$want_ctl_v"; check XeneonTouch ProductID "$want_ctl_p"
check XeneonTouchMT VendorID "$want_ctl_v"; check XeneonTouchMT ProductID "$want_ctl_p"
check XeneonTouchBridge VendorID "$want_br_v"; check XeneonTouchBridge ProductID "$want_br_p"
check XeneonTouchBridgeLegacy VendorID "$want_lg_v"; check XeneonTouchBridgeLegacy ProductID "$want_lg_p"
[ $fail = 0 ] && echo "USB IDs consistent"
exit $fail
