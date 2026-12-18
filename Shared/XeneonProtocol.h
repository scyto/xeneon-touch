// Constants shared by the driver, the app (via the bridging header), the bridge firmware and the tools.
// Change USB IDs here; Driver/Info.plist holds the same numbers for matching (scripts/check-ids.sh keeps them in
// step, and CI runs it).
#ifndef XENEON_PROTOCOL_H
#define XENEON_PROTOCOL_H

// USB devices
#define XT_BRIDGE_VID            0x1209   // Pico bridge (pid.codes)
#define XT_BRIDGE_PID            0x5854
#define XT_BRIDGE_LEGACY_VID     0xCAFE   // bridge firmware up to v0.2.5 (TinyUSB's test ID); still recognised
#define XT_BRIDGE_LEGACY_PID     0x4E58
#define XT_CONTROLLER_VID        0x27C0   // Xeneon Edge touch controller ("wch.cn TouchScreen")
#define XT_CONTROLLER_PID        0x0859

// Display (EDID vendor/product as CoreGraphics reports them)
#define XT_DISPLAY_VENDOR        0x0E58   // Xeneon Edge
#define XT_DISPLAY_PRODUCT       0xED00
#define XT_PLACEHOLDER_VENDOR    0x4F2E   // "SYN" placeholder EDID after a power cycle ("Non-PnP")
#define XT_PLACEHOLDER_PRODUCT   0x3000
#define XT_PANEL_WIDTH_PX        2560
#define XT_PANEL_HEIGHT_PX       720
#define XT_PANEL_WIDTH_MM        350      // measured active area
#define XT_PANEL_HEIGHT_MM       100

// Multi-touch report (controller interface 0, forwarded unchanged by the bridge)
#define XT_REPORT_MULTITOUCH     0x0D
#define XT_REPORT_MOUSE          0x07     // mouse-mode report (interface 2)
#define XT_FEATURE_CONTACT_MAX   0x0A
#define XT_FEATURE_INPUT_MODE    0x21
#define XT_CONTACT_SLOTS         10
#define XT_CONTACT_SIZE          5        // byte0: bit0 tip, bits4-7 contact id; X lo/hi; Y lo/hi
#define XT_CONTACT_COUNT_OFFSET  (1 + XT_CONTACT_SLOTS * XT_CONTACT_SIZE + 2)   // after scan time
#define XT_MULTITOUCH_REPORT_LEN (XT_CONTACT_COUNT_OFFSET + 1)                 // 54
#define XT_CONTACT_IDS           16       // contact id is 4 bits
#define XT_MAX_X                 16383
#define XT_MAX_Y                 9599

// WindowServer drops touch identifiers >= 30 ("MAX_PATH_COUNT")
#define XT_MAX_TOUCH_IDENTIFIER  29

// Driver config user client
#define XT_SELECTOR_SET_UUID     0        // structure input: 36-char UUID string (optional trailing NUL)
#define XT_SELECTOR_SET_SCALE    1        // scalar input: x, y per mille
#define XT_SCALE_MIN             100
#define XT_SCALE_MAX             4000

#endif
