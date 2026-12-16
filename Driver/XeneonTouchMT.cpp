#include <os/log.h>
#include <DriverKit/DriverKit.h>
#include <DriverKit/OSCollections.h>
#include <DriverKit/IOBufferMemoryDescriptor.h>
#include <HIDDriverKit/HIDDriverKit.h>
#include "XeneonTouchMT.h"

#define LOG(fmt, ...) os_log(OS_LOG_DEFAULT, "XeneonTouchMT: " fmt, ##__VA_ARGS__)

// Report 0x0D (54 bytes): [0]=0x0D, then 10 contacts of 5 bytes
//   byte0: bit0 tip switch, bits 4..7 contact id; then X (16 bit, 0..16383), Y (16 bit, 0..9599)
// then scan time (16 bit) and contact count (8 bit).
static constexpr uint8_t  kReportID = 0x0D;
static constexpr uint32_t kSlots = 10;
static constexpr uint32_t kMaxX = 16383;
static constexpr uint32_t kMaxY = 9599;

struct Contact { bool down; IOFixed x; IOFixed y; };

struct XeneonTouchMT_IVars {
    IOHIDInterface *interface;
    uint32_t scaleX, scaleY;     // per-mille, see Info.plist
    Contact contacts[16];        // indexed by contact id (4 bits)
    uint32_t reports;
};

bool XeneonTouchMT::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(XeneonTouchMT_IVars, 1);
    if (!ivars) return false;
    ivars->scaleX = ivars->scaleY = 1000;
    return true;
}

void XeneonTouchMT::free()
{
    if (ivars) OSSafeReleaseNULL(ivars->interface);
    IOSafeDeleteNULL(ivars, XeneonTouchMT_IVars, 1);
    super::free();
}

static void setNumber(OSDictionary *d, const char *key, uint64_t v)
{
    OSNumber *n = OSNumber::withNumber(v, 32);
    if (n) { d->setObject(key, n); n->release(); }
}

static kern_return_t featureReport(IOHIDInterface *iface, bool set, uint8_t id, const uint8_t *data, uint32_t len,
                                   uint8_t *out, uint32_t outLen)
{
    IOBufferMemoryDescriptor *buf = nullptr;
    kern_return_t ret = IOBufferMemoryDescriptor::Create(set ? kIOMemoryDirectionOut : kIOMemoryDirectionIn,
                                                         set ? len : outLen, 0, &buf);
    if (ret != kIOReturnSuccess) return ret;
    IOAddressSegment seg = {};
    buf->GetAddressRange(&seg);
    uint8_t *p = (uint8_t *)seg.address;
    if (set) { memcpy(p, data, len); buf->SetLength(len); }
    ret = set ? iface->SetReport(buf, kIOHIDReportTypeFeature, id)
              : iface->GetReport(buf, kIOHIDReportTypeFeature, id);
    if (!set && ret == kIOReturnSuccess && out) memcpy(out, p, outLen);
    buf->release();
    return ret;
}

kern_return_t IMPL(XeneonTouchMT, Start)
{
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) { LOG("super Start failed 0x%x", ret); return ret; }

    ivars->interface = OSDynamicCast(IOHIDInterface, provider);
    if (ivars->interface) ivars->interface->retain();

    OSDictionary *props = OSDictionary::withCapacity(8);
    OSDictionary *mine = nullptr;
    bool skipSwitch = false;
    if (CopyProperties(&mine) == kIOReturnSuccess && mine) {
        OSObject *uuid = mine->getObject("XeneonDisplayUUID");
        if (uuid) props->setObject("displayUUID", uuid);
        OSNumber *sx = OSDynamicCast(OSNumber, mine->getObject("XeneonScaleXPermille"));
        OSNumber *sy = OSDynamicCast(OSNumber, mine->getObject("XeneonScaleYPermille"));
        if (sx) ivars->scaleX = sx->unsigned32BitValue();
        if (sy) ivars->scaleY = sy->unsigned32BitValue();
        skipSwitch = mine->getObject("XeneonSkipModeSwitch") == kOSBooleanTrue;
        mine->release();
    }
    props->setObject(kIOHIDEventDriverHandlesReport, kOSBooleanTrue);
    props->setObject("DisplayIntegrated", kOSBooleanTrue);
    OSDictionary *surface = OSDictionary::withCapacity(2);
    setNumber(surface, "Width", (uint64_t)350 << 16);
    setNumber(surface, "Height", (uint64_t)100 << 16);
    props->setObject(kIOHIDSurfaceDimensionsKey, surface);
    surface->release();
    ret = SetProperties(props);
    props->release();
    LOG("SetProperties 0x%x", ret);

    // Same sequence Windows uses (captured 2026-12-16): read Contact Count Maximum
    // (feature 0x0A), then set Input Mode = 2 (multi-touch), Device Index 0, twice.
    if (ivars->interface && !skipSwitch) {
        uint8_t cmax[2] = {};
        kern_return_t g = featureReport(ivars->interface, false, 0x0A, nullptr, 0, cmax, sizeof(cmax));
        static const uint8_t mode[3] = {0x21, 0x02, 0x00};
        kern_return_t s1 = featureReport(ivars->interface, true, 0x21, mode, sizeof(mode), nullptr, 0);
        IOSleep(7);
        kern_return_t s2 = featureReport(ivars->interface, true, 0x21, mode, sizeof(mode), nullptr, 0);
        LOG("contact max get 0x%x (%02x %02x), input mode set 0x%x / 0x%x", g, cmax[0], cmax[1], s1, s2);
    }

    RegisterService();
    LOG("started");
    return kIOReturnSuccess;
}

kern_return_t IMPL(XeneonTouchMT, Stop)
{
    LOG("stopping");
    return Stop(provider, SUPERDISPATCH);
}

void XeneonTouchMT::handleReport(uint64_t timestamp, uint8_t *report, uint32_t reportLength,
                                 IOHIDReportType type, uint32_t reportID)
{
    if (type != kIOHIDReportTypeInput || reportLength < 1 + kSlots * 5 + 3 || report[0] != kReportID) return;

    uint32_t count = report[1 + kSlots * 5 + 2];
    if (count > kSlots) count = kSlots;
    if (ivars->reports++ < 3) LOG("multi-touch report, %u contacts", count);

    IOHIDDigitizerTouchData touches[kSlots] = {};
    uint32_t n = 0;
    for (uint32_t i = 0; i < count; i++) {
        const uint8_t *c = report + 1 + i * 5;
        bool down = c[0] & 1;
        uint32_t id = c[0] >> 4;
        uint32_t rx = c[1] | (c[2] << 8), ry = c[3] | (c[4] << 8);
        if (rx > kMaxX) rx = kMaxX;
        if (ry > kMaxY) ry = kMaxY;
        Contact &st = ivars->contacts[id];
        IOFixed x = down ? (IOFixed)(((uint64_t)rx << 16) * ivars->scaleX / 1000 / kMaxX) : st.x;
        IOFixed y = down ? (IOFixed)(((uint64_t)ry << 16) * ivars->scaleY / 1000 / kMaxY) : st.y;

        IOHIDDigitizerTouchData &t = touches[n++];
        t.identifier = id + 1;
        t.x = x; t.y = y;
        t.inRange = down; t.touch = down; t.touchValid = 1;
        t.touchChanged = (down != st.down);
        t.rangeChanged = t.touchChanged;
        t.positionChanged = (x != st.x || y != st.y);
        st.down = down; st.x = x; st.y = y;
    }
    if (n) dispatchDigitizerTouchEvent(timestamp, touches, n);
}
