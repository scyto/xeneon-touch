#include <os/log.h>
#include <DriverKit/DriverKit.h>
#include <DriverKit/OSCollections.h>
#include <HIDDriverKit/HIDDriverKit.h>
#include "XeneonTouch.h"

#define LOG(fmt, ...) os_log(OS_LOG_DEFAULT, "XeneonTouch: " fmt, ##__VA_ARGS__)

// The controller only sends its mouse-mode report (ID 7):
//   [0]=7 [1]=buttons(bit0 = finger down) [2..3]=X 0..16383 [4..5]=Y 0..9599 [6]=wheel
static constexpr uint8_t  kReportID = 7;
static constexpr uint32_t kMaxX = 16383;
static constexpr uint32_t kMaxY = 9599;

struct XeneonTouch_IVars {
    bool down;
    IOFixed lastX;
    IOFixed lastY;
    uint32_t moves;
    uint32_t scaleX;   // per-mille
    uint32_t scaleY;
};

bool XeneonTouch::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(XeneonTouch_IVars, 1);
    if (!ivars) return false;
    ivars->scaleX = ivars->scaleY = 1000;
    return true;
}

void XeneonTouch::free()
{
    IOSafeDeleteNULL(ivars, XeneonTouch_IVars, 1);
    super::free();
}

static void setNumber(OSDictionary *d, const char *key, uint64_t v)
{
    OSNumber *n = OSNumber::withNumber(v, 32);
    if (n) { d->setObject(key, n); n->release(); }
}

kern_return_t IMPL(XeneonTouch, Start)
{
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) { LOG("super Start failed 0x%x", ret); return ret; }

    // The display UUID comes from our personality (Info.plist), so it can be
    // changed without rebuilding code. Copy it onto the service before it is
    // registered: WindowServer reads it once, when the digitizer is added.
    OSDictionary *props = OSDictionary::withCapacity(8);
    OSDictionary *mine = nullptr;
    if (CopyProperties(&mine) == kIOReturnSuccess && mine) {
        OSObject *uuid = mine->getObject("XeneonDisplayUUID");
        if (uuid) props->setObject("displayUUID", uuid);
        // WindowServer maps the 0..1 touch range onto the display's default
        // mode (1920x1080 for the Xeneon, from its EDID) instead of the mode in
        // use (2560x720). These per-mille factors pre-scale the touch range so
        // it covers the real screen. Measured 2026-12-16 with tools/calibrate.
        OSNumber *sx = OSDynamicCast(OSNumber, mine->getObject("XeneonScaleXPermille"));
        OSNumber *sy = OSDynamicCast(OSNumber, mine->getObject("XeneonScaleYPermille"));
        ivars->scaleX = sx ? sx->unsigned32BitValue() : 1000;
        ivars->scaleY = sy ? sy->unsigned32BitValue() : 1000;
        mine->release();
    }
    props->setObject(kIOHIDEventDriverHandlesReport, kOSBooleanTrue);
    props->setObject("DisplayIntegrated", kOSBooleanTrue);
    // Real active area of the panel (the controller reports 217 x 91 mm).
    OSDictionary *surface = OSDictionary::withCapacity(2);
    setNumber(surface, "Width", (uint64_t)350 << 16);   // measured by Alex: 350 x 100 mm
    setNumber(surface, "Height", (uint64_t)100 << 16);
    props->setObject(kIOHIDSurfaceDimensionsKey, surface);
    surface->release();
    setNumber(props, "PrimaryUsagePage", kHIDPage_Digitizer);
    setNumber(props, "PrimaryUsage", kHIDUsage_Dig_TouchScreen);

    OSDictionary *pair = OSDictionary::withCapacity(2);
    setNumber(pair, "DeviceUsagePage", kHIDPage_Digitizer);
    setNumber(pair, "DeviceUsage", kHIDUsage_Dig_TouchScreen);
    OSArray *pairs = OSArray::withCapacity(1);
    pairs->setObject(pair);
    props->setObject("DeviceUsagePairs", pairs);
    pair->release(); pairs->release();

    ret = SetProperties(props);
    props->release();
    LOG("SetProperties 0x%x", ret);

    RegisterService();
    LOG("started");
    return kIOReturnSuccess;
}

kern_return_t IMPL(XeneonTouch, Stop)
{
    LOG("stopping");
    return Stop(provider, SUPERDISPATCH);
}

void XeneonTouch::handleReport(uint64_t timestamp, uint8_t *report, uint32_t reportLength,
                               IOHIDReportType type, uint32_t reportID)
{
    if (type != kIOHIDReportTypeInput || reportLength < 6 || report[0] != kReportID) return;

    bool down = report[1] & 1;
    uint32_t rx = report[2] | (report[3] << 8);
    uint32_t ry = report[4] | (report[5] << 8);
    if (rx > kMaxX) rx = kMaxX;
    if (ry > kMaxY) ry = kMaxY;
    IOFixed x = (IOFixed)(((uint64_t)rx << 16) * ivars->scaleX / 1000 / kMaxX);
    IOFixed y = (IOFixed)(((uint64_t)ry << 16) * ivars->scaleY / 1000 / kMaxY);

    // On lift the controller may report 0,0; keep the last position.
    if (!down) { x = ivars->lastX; y = ivars->lastY; }

    IOHIDDigitizerTouchData touch = {};
    touch.identifier = 1;
    touch.x = x;
    touch.y = y;
    touch.inRange = down;
    touch.touch = down;
    touch.touchValid = 1;
    touch.touchChanged = (down != ivars->down);
    touch.rangeChanged = touch.touchChanged;
    touch.positionChanged = (x != ivars->lastX || y != ivars->lastY);

    if (!touch.touchChanged && !touch.positionChanged) return;
    if (touch.touchChanged || (++ivars->moves % 25) == 0)
        LOG("%{public}s raw=%u,%u norm=%u,%u (1/65536)", touch.touchChanged ? (down ? "down" : "up") : "move",
            rx, ry, (unsigned)x, (unsigned)y);
    dispatchDigitizerTouchEvent(timestamp, &touch, 1);

    ivars->down = down;
    ivars->lastX = x;
    ivars->lastY = y;
}
