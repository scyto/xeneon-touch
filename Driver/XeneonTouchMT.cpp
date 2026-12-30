// Multi-touch: 10-finger digitizer reports (0x0D). Used for the Pico bridge, and for the direct cable's digitizer
// interface, which only ever sends 0x0D if the controller grants multi-touch. On macOS it doesn't today (see
// docs/how-it-works.md), but the personality costs nothing and starts working by itself if a firmware update
// changes that.
#include <os/log.h>
#include <DriverKit/DriverKit.h>
#include <DriverKit/IOBufferMemoryDescriptor.h>
#include <HIDDriverKit/HIDDriverKit.h>
#include "XeneonTouchMT.h"
#include "XeneonShared.h"
#include "TouchLogic.h"

#define LOG(fmt, ...) os_log(OS_LOG_DEFAULT, "XeneonTouchMT: " fmt, ##__VA_ARGS__)

struct XeneonTouchMT_IVars {
    IOHIDInterface *interface;
    XeneonPersonality personality;
    xt::MultiTouchState state;
    uint32_t reports;
};

bool XeneonTouchMT::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(XeneonTouchMT_IVars, 1);
    return ivars != nullptr;
}

void XeneonTouchMT::free()
{
    if (ivars) {
        OSSafeReleaseNULL(ivars->interface);
        XeneonReleasePersonality(&ivars->personality);
    }
    IOSafeDeleteNULL(ivars, XeneonTouchMT_IVars, 1);
    super::free();
}

// GET (out != nullptr) or SET a feature report. For a GET, *outLen is the buffer size in and the bytes received out.
static kern_return_t featureReport(IOHIDInterface *iface, uint8_t id, const uint8_t *data, uint32_t len,
                                   uint8_t *out, uint32_t *outLen)
{
    bool set = out == nullptr;
    IOBufferMemoryDescriptor *buf = nullptr;
    kern_return_t ret = IOBufferMemoryDescriptor::Create(set ? kIOMemoryDirectionOut : kIOMemoryDirectionIn,
                                                         set ? len : *outLen, 0, &buf);
    if (ret != kIOReturnSuccess) return ret;
    IOAddressSegment seg = {};
    buf->GetAddressRange(&seg);
    uint8_t *p = (uint8_t *)seg.address;
    if (set) { memcpy(p, data, len); buf->SetLength(len); }
    ret = set ? iface->SetReport(buf, kIOHIDReportTypeFeature, id)
              : iface->GetReport(buf, kIOHIDReportTypeFeature, id);
    if (!set) {
        uint64_t got = 0;
        if (ret == kIOReturnSuccess) buf->GetLength(&got);
        if (got > *outLen) got = *outLen;
        memcpy(out, p, got);
        *outLen = (uint32_t)got;
    }
    buf->release();
    return ret;
}

kern_return_t IMPL(XeneonTouchMT, Start)
{
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) { LOG("super Start failed 0x%x", ret); return ret; }

    ivars->interface = OSDynamicCast(IOHIDInterface, provider);
    if (ivars->interface) ivars->interface->retain();
    XeneonReadPersonality(this, &ivars->personality);
    ret = XeneonSetCommonProperties(this, false);
    if (ret != kIOReturnSuccess) LOG("SetProperties 0x%x", ret);

    // Windows' sequence (captured 2026-12-16): read Contact Count Maximum, then set Input Mode = 2 (multi-touch),
    // Device Index 0, twice. The bridge does this itself (XeneonSkipModeSwitch).
    if (ivars->interface && !ivars->personality.skipModeSwitch) {
        uint8_t cmax[2] = {};
        uint32_t got = sizeof cmax;
        kern_return_t g = featureReport(ivars->interface, XT_FEATURE_CONTACT_MAX, nullptr, 0, cmax, &got);
        static const uint8_t mode[3] = {XT_FEATURE_INPUT_MODE, 0x02, 0x00};
        kern_return_t s1 = featureReport(ivars->interface, XT_FEATURE_INPUT_MODE, mode, sizeof mode, nullptr, nullptr);
        IOSleep(7);
        kern_return_t s2 = featureReport(ivars->interface, XT_FEATURE_INPUT_MODE, mode, sizeof mode, nullptr, nullptr);
        LOG("contact max get 0x%x (%u bytes: %02x %02x), input mode set 0x%x / 0x%x", g, got, cmax[0], cmax[1], s1, s2);
    }

    XeneonCreateConfigNub(this);
    XeneonRegisterWhenKnown(this, ivars->personality.displayUUID);
    LOG("started");
    return kIOReturnSuccess;
}

kern_return_t IMPL(XeneonTouchMT, PushPointer)
{
    return XeneonPushPointerSteps(this, steps);
}

kern_return_t IMPL(XeneonTouchMT, Stop)
{
    LOG("stopping");
    XeneonServiceStopped(this);
    return Stop(provider, SUPERDISPATCH);
}

void XeneonTouchMT::handleReport(uint64_t timestamp, uint8_t *report, uint32_t reportLength,
                                 IOHIDReportType type, uint32_t reportID)
{
    if (type != kIOHIDReportTypeInput) return;
    uint32_t sx, sy;
    XeneonCurrentScale(ivars->personality, &sx, &sy);
    xt::Touch parsed[XT_CONTACT_IDS];
    uint32_t n = xt::parseMultiTouch(ivars->state, report, reportLength, sx, sy, parsed);
    if (n && ivars->reports++ < 3) LOG("multi-touch report, %u touches", n);
    if (!n) return;

    IOHIDDigitizerTouchData touches[XT_CONTACT_IDS] = {};
    for (uint32_t i = 0; i < n; i++) {
        const xt::Touch &p = parsed[i];
        IOHIDDigitizerTouchData &t = touches[i];
        t.identifier = p.identifier;
        t.x = p.x; t.y = p.y;
        t.inRange = p.down; t.touch = p.down; t.touchValid = 1;
        t.touchChanged = p.touchChanged;
        t.rangeChanged = p.touchChanged;
        t.positionChanged = p.positionChanged;
    }
    dispatchDigitizerTouchEvent(timestamp, touches, n);
}
