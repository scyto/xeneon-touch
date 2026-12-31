#ifndef TUSB_CONFIG_H_
#define TUSB_CONFIG_H_

#define CFG_TUSB_OS               OPT_OS_PICO
#undef CFG_TUSB_DEBUG
#define CFG_TUSB_DEBUG            0
#define CFG_TUD_LOG_LEVEL         3
#define CFG_TUSB_DEBUG_PRINTF     bridge_printf
int bridge_printf(const char *fmt, ...);

// Device stack on the native USB-C port (to the Mac)
#define CFG_TUD_ENABLED           1
#define BOARD_TUD_RHPORT          0
#define CFG_TUD_ENDPOINT0_SIZE    64
#define CFG_TUD_HID               2     // touch, screen controls
#define CFG_TUD_HID_EP_BUFSIZE    64
#define CFG_TUD_CDC               1
#define CFG_TUD_CDC_RX_BUFSIZE    64
#define CFG_TUD_CDC_TX_BUFSIZE    1024
#define CFG_TUD_CDC_EP_BUFSIZE    64

// Host stack on the PIO-USB USB-A port (to the Xeneon touch controller)
#define CFG_TUH_ENABLED           1
#define CFG_TUH_RPI_PIO_USB       1
#define BOARD_TUH_RHPORT          1
#define CFG_TUH_HUB               1
#define CFG_TUH_DEVICE_MAX        6
#define CFG_TUH_HID               8
#define CFG_TUH_HID_EPIN_BUFSIZE  64
#define CFG_TUH_HID_EPOUT_BUFSIZE 64
// Must hold the 704-byte report descriptor
#define CFG_TUH_ENUMERATION_BUFSIZE 1024
// Don't read string descriptors during enumeration: the WCH controller withholds
// multi-touch reports when they are read length-first (tinyusb issue 4346).
// Needs patches/tinyusb-skip-enum-strings.patch.
#define CFG_TUH_ENUM_SKIP_STRINGS 1

#endif
