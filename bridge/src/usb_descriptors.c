// USB descriptors the bridge presents to the computer: HID digitizer (cloned from the Xeneon), CDC debug log, and a HID
// interface for the Xeneon Edge's picture settings and position (the Corsair device's requests, see control_logic.h).
#include <string.h>
#include "tusb.h"
#include "xeneon_desc.h"
#include "bridge_version.h"
#include "XeneonProtocol.h"

static const tusb_desc_device_t desc_device = {
    .bLength = sizeof(tusb_desc_device_t),
    .bDescriptorType = TUSB_DESC_DEVICE,
    .bcdUSB = 0x0200,
    .bDeviceClass = TUSB_CLASS_MISC,
    .bDeviceSubClass = MISC_SUBCLASS_COMMON,
    .bDeviceProtocol = MISC_PROTOCOL_IAD,
    .bMaxPacketSize0 = CFG_TUD_ENDPOINT0_SIZE,
    .idVendor = XT_BRIDGE_VID,
    .idProduct = XT_BRIDGE_PID,
    .bcdDevice = XT_BRIDGE_REVISION,
    .iManufacturer = 1,
    .iProduct = 2,
    .iSerialNumber = 3,
    .bNumConfigurations = 1,
};

const uint8_t *tud_descriptor_device_cb(void) { return (const uint8_t *)&desc_device; }

// Same usage and report as the Corsair device, so the apps use one or the other the same way.
static const uint8_t controls_desc[] = {
    0x06, U16_TO_U8S_LE(XT_CTL_USAGE_PAGE), 0x09, XT_CTL_USAGE, 0xA1, 0x01, 0x85, XT_CTL_REPORT_ID,
    0x15, 0x00, 0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, XT_CTL_REPORT_LEN - 1,
    0x09, 0x01, 0x81, 0x02,   // to the computer
    0x09, 0x02, 0x91, 0x02,   // from the computer
    0xC0,
};

const uint8_t *tud_hid_descriptor_report_cb(uint8_t instance)
{
    return instance == 0 ? xeneon_digitizer_desc : controls_desc;
}

enum { ITF_HID = 0, ITF_CDC, ITF_CDC_DATA, ITF_CONTROLS, ITF_TOTAL };   // touch stays first: Windows' touch mapping names it
#define EP_HID_IN   0x81
#define EP_CDC_NOTIF 0x82
#define EP_CDC_OUT  0x03
#define EP_CDC_IN   0x83
#define EP_CTL_OUT  0x04
#define EP_CTL_IN   0x84
#define CONFIG_LEN (TUD_CONFIG_DESC_LEN + TUD_HID_DESC_LEN + TUD_CDC_DESC_LEN + TUD_HID_INOUT_DESC_LEN)

static const uint8_t desc_config[] = {
    TUD_CONFIG_DESCRIPTOR(1, ITF_TOTAL, 0, CONFIG_LEN, 0x00, 500),
    TUD_HID_DESCRIPTOR(ITF_HID, 4, HID_ITF_PROTOCOL_NONE, XENEON_DIGITIZER_DESC_LEN, EP_HID_IN, 64, 1),
    TUD_CDC_DESCRIPTOR(ITF_CDC, 5, EP_CDC_NOTIF, 8, EP_CDC_OUT, EP_CDC_IN, 64),
    TUD_HID_INOUT_DESCRIPTOR(ITF_CONTROLS, 6, HID_ITF_PROTOCOL_NONE, sizeof controls_desc, EP_CTL_OUT, EP_CTL_IN, 64, 4),
};

const uint8_t *tud_descriptor_configuration_cb(uint8_t index)
{
    (void)index;
    return desc_config;
}

static const char *strings[] = {
    // 3 = serial number: carries the firmware version so the Mac (and the app) can show it.
    NULL, "Xeneon Touch Bridge", "Xeneon Touch Bridge", BRIDGE_VERSION, "Touchscreen", "Bridge log", "Screen controls",
};

static uint16_t desc_str[33];

const uint16_t *tud_descriptor_string_cb(uint8_t index, uint16_t langid)
{
    (void)langid;
    uint8_t chr_count;
    if (index == 0) {
        desc_str[1] = 0x0409;
        chr_count = 1;
    } else {
        if (index >= sizeof(strings) / sizeof(strings[0])) return NULL;
        const char *s = strings[index];
        chr_count = (uint8_t)strlen(s);
        if (chr_count > 32) chr_count = 32;
        for (uint8_t i = 0; i < chr_count; i++) desc_str[1 + i] = s[i];
    }
    desc_str[0] = (uint16_t)((TUSB_DESC_STRING << 8) | (2 * chr_count + 2));
    return desc_str;
}
