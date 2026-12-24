// Single touch over the direct cable. The controller stays in mouse mode there (see docs/how-it-works.md) and sends
// report 7; this turns it into a direct-touch digitizer event.
#include <os/log.h>
#include <DriverKit/DriverKit.h>
#include <HIDDriverKit/HIDDriverKit.h>
#include "XeneonTouch.h"
#include "XeneonShared.h"
#include "TouchLogic.h"

#define LOG(fmt, ...) os_log(OS_LOG_DEFAULT, "XeneonTouch: " fmt, ##__VA_ARGS__)

struct XeneonTouch_IVars {
    XeneonPersonality personality;
    xt::SingleTouchState state;
};

bool XeneonTouch::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(XeneonTouch_IVars, 1);
    return ivars != nullptr;
}

void XeneonTouch::free()
{
    if (ivars) XeneonReleasePersonality(&ivars->personality);
    IOSafeDeleteNULL(ivars, XeneonTouch_IVars, 1);
    super::free();
}

kern_return_t IMPL(XeneonTouch, Start)
{
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) { LOG("super Start failed 0x%x", ret); return ret; }
    XeneonReadPersonality(this, &ivars->personality);
    // This interface's descriptor says "mouse": advertise it as a touchscreen.
    ret = XeneonSetCommonProperties(this, true);
    if (ret != kIOReturnSuccess) LOG("SetProperties 0x%x", ret);
    XeneonCreateConfigNub(this);
    XeneonRegisterWhenKnown(this, ivars->personality.displayUUID);
    LOG("started");
    return kIOReturnSuccess;
}

kern_return_t IMPL(XeneonTouch, PushPointer)
{
    return XeneonPushPointerSteps(this, steps);
}

kern_return_t IMPL(XeneonTouch, Stop)
{
    LOG("stopping");
    XeneonServiceStopped(this);
    return Stop(provider, SUPERDISPATCH);
}

void XeneonTouch::handleReport(uint64_t timestamp, uint8_t *report, uint32_t reportLength,
                               IOHIDReportType type, uint32_t reportID)
{
    if (type != kIOHIDReportTypeInput) return;
    uint32_t sx, sy;
    XeneonCurrentScale(ivars->personality, &sx, &sy);
    xt::Touch t;
    if (!xt::parseSingleTouch(ivars->state, report, reportLength, sx, sy, t)) return;

    IOHIDDigitizerTouchData touch = {};
    touch.identifier = t.identifier;
    touch.x = t.x;
    touch.y = t.y;
    touch.inRange = t.down;
    touch.touch = t.down;
    touch.touchValid = 1;
    touch.touchChanged = t.touchChanged;
    touch.rangeChanged = t.touchChanged;
    touch.positionChanged = t.positionChanged;
    dispatchDigitizerTouchEvent(timestamp, &touch, 1);
}
