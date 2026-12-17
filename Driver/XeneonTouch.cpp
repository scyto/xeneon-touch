#include <os/log.h>
#include <DriverKit/DriverKit.h>
#include <DriverKit/OSCollections.h>
#include <HIDDriverKit/HIDDriverKit.h>
#include "XeneonTouch.h"
#include "XeneonShared.h"

#define LOG(fmt, ...) os_log(OS_LOG_DEFAULT, "XeneonTouch: " fmt, ##__VA_ARGS__)

// Over the direct cable the controller stays in mouse mode (see docs/how-it-works.md) and sends report 7:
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
    // Gesture test: fake a second contact from the one real finger.
    bool fakeTwo;      // XeneonFakeTwoFinger
    uint32_t fakeMode; // XeneonFakeTwoFingerMode: 0 = mirror (pinch), 1 = parallel (scroll)
    IOFixed lastX2;
    IOFixed lastY2;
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


// Called (possibly later, from the config user client) once the display UUID is known.
static void applyDisplayUUID(IOService *svc, OSString *uuid)
{
    OSDictionary *d = OSDictionary::withCapacity(1);
    d->setObject("displayUUID", uuid);
    svc->SetProperties(d);
    d->release();
    svc->RegisterService();
    OSDictionary *p = nullptr;
    const char *version = "unknown";
    if (svc->CopyProperties(&p) == kIOReturnSuccess && p) {
        OSString *v = OSDynamicCast(OSString, p->getObject("XeneonVersion"));
        if (v) version = v->getCStringNoCopy();
    }
    os_log(OS_LOG_DEFAULT, "%{public}s %{public}s registered for display %{public}s", "XeneonTouch", version,
           uuid->getCStringNoCopy());
    OSSafeReleaseNULL(p);
}

static void registerWhenDisplayKnown(IOService *svc, OSString *fallback)
{
    XeneonRegisterWhenKnown(svc, fallback, applyDisplayUUID);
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
    OSString *personalityUUID = nullptr;
    if (CopyProperties(&mine) == kIOReturnSuccess && mine) {
        personalityUUID = OSDynamicCast(OSString, mine->getObject("XeneonDisplayUUID"));
        if (personalityUUID) personalityUUID->retain();
        // WindowServer maps the 0..1 touch range onto the display's native mode, not the mode in use.
        // Over USB-C without the display fix that is 1920x1080, so touch must be pre-scaled. The app
        // sends the right factors (XeneonSetScale); these personality values are only the fallback.
        OSNumber *sx = OSDynamicCast(OSNumber, mine->getObject("XeneonScaleXPermille"));
        OSNumber *sy = OSDynamicCast(OSNumber, mine->getObject("XeneonScaleYPermille"));
        ivars->scaleX = sx ? sx->unsigned32BitValue() : 1000;
        ivars->scaleY = sy ? sy->unsigned32BitValue() : 1000;
        // Gesture test mode: each real contact is sent as two contacts.
        OSBoolean *ft = OSDynamicCast(OSBoolean, mine->getObject("XeneonFakeTwoFinger"));
        ivars->fakeTwo = (ft == kOSBooleanTrue);
        OSNumber *fm = OSDynamicCast(OSNumber, mine->getObject("XeneonFakeTwoFingerMode"));
        ivars->fakeMode = fm ? fm->unsigned32BitValue() : 0;
        mine->release();
    }
    props->setObject(kIOHIDEventDriverHandlesReport, kOSBooleanTrue);
    props->setObject("DisplayIntegrated", kOSBooleanTrue);
    // Active area of the panel, measured (the controller's descriptor claims 217 x 91 mm).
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
    if (ivars->fakeTwo)
        LOG("fake two-finger mode ON (%{public}s)", ivars->fakeMode == 1 ? "parallel: B = x+0.08, same y" : "mirror: B = 1-x, 1-y");

    XeneonCreateConfigNub(this);
    registerWhenDisplayKnown(this, personalityUUID);
    OSSafeReleaseNULL(personalityUUID);
    LOG("started");
    return kIOReturnSuccess;
}

kern_return_t IMPL(XeneonTouch, Stop)
{
    LOG("stopping");
    XeneonRemovePending(this);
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
    // Normalised 0..1 (IOFixed) before the per-mille scale.
    uint64_t nx = ((uint64_t)rx << 16) / kMaxX;
    uint64_t ny = ((uint64_t)ry << 16) / kMaxY;
    uint32_t scaleX = ivars->scaleX, scaleY = ivars->scaleY, ax, ay;
    XeneonGetScale(&ax, &ay);
    if (ax && ay) { scaleX = ax; scaleY = ay; }
    IOFixed x = (IOFixed)(nx * scaleX / 1000);
    IOFixed y = (IOFixed)(ny * scaleY / 1000);

    // Gesture test: contact B, derived in normalised space, then scaled.
    uint64_t nx2, ny2;
    if (ivars->fakeMode == 1) {
        nx2 = nx + 5243;                  // + 0.08
        if (nx2 > 65536) nx2 = 65536;
        ny2 = ny;
    } else {
        nx2 = 65536 - nx;                 // mirrored through the centre
        ny2 = 65536 - ny;
    }
    IOFixed x2 = (IOFixed)(nx2 * scaleX / 1000);
    IOFixed y2 = (IOFixed)(ny2 * scaleY / 1000);

    // On lift the controller may report 0,0; keep the last position.
    if (!down) { x = ivars->lastX; y = ivars->lastY; x2 = ivars->lastX2; y2 = ivars->lastY2; }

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
    if (ivars->fakeTwo) {
        IOHIDDigitizerTouchData touches[2] = { touch, touch };
        touches[1].identifier = 2;
        touches[1].x = x2;
        touches[1].y = y2;
        touches[1].positionChanged = (x2 != ivars->lastX2 || y2 != ivars->lastY2);
        dispatchDigitizerTouchEvent(timestamp, touches, 2);
    } else {
        dispatchDigitizerTouchEvent(timestamp, &touch, 1);
    }

    ivars->down = down;
    ivars->lastX = x;
    ivars->lastY = y;
    ivars->lastX2 = x2;
    ivars->lastY2 = y2;
}
