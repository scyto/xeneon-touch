#include <os/log.h>
#include <DriverKit/IOLib.h>
#include <HIDDriverKit/HIDDriverKit.h>
#include "XeneonShared.h"
#include "XeneonProtocol.h"
#include "XeneonTouch.h"
#include "XeneonTouchMT.h"

#define LOG(fmt, ...) os_log(OS_LOG_DEFAULT, "XeneonShared: " fmt, ##__VA_ARGS__)

namespace {
// One entry per touch interface; a Xeneon Edge has at most two, so this leaves room for several.
constexpr int kMaxServices = 16;
struct Entry { IOService *service; OSString *uuid; };   // uuid: registered with (nullptr while pending)
IOLock *gLock;
OSString *gUUID;
Entry gPending[kMaxServices];
Entry gRegistered[kMaxServices];
uint64_t gScale;   // x << 32 | y, per mille; read on every report, so atomic rather than locked

IOLock *lock()
{
    IOLock *l = __atomic_load_n(&gLock, __ATOMIC_ACQUIRE);
    if (l) return l;
    IOLock *mine = IOLockAlloc();
    IOLock *expected = nullptr;
    if (__atomic_compare_exchange_n(&gLock, &expected, mine, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) return mine;
    IOLockFree(mine);   // another service got there first
    return expected;
}

void setNumber(OSDictionary *d, const char *key, uint64_t v)
{
    OSNumber *n = OSNumber::withNumber(v, 32);
    if (n) { d->setObject(key, n); n->release(); }
}

const char *className(IOService *svc, OSDictionary *props)
{
    OSString *c = props ? OSDynamicCast(OSString, props->getObject("IOUserClass")) : nullptr;
    return c ? c->getCStringNoCopy() : "touch service";
}

// Sets displayUUID (if known) and registers the service. WindowServer reads displayUUID only now.
void applyAndRegister(IOService *svc, OSString *uuid)
{
    if (uuid) {
        OSDictionary *d = OSDictionary::withCapacity(1);
        if (d) { d->setObject("displayUUID", uuid); svc->SetProperties(d); d->release(); }
    }
    svc->RegisterService();
    IOLockLock(lock());
    for (int i = 0; i < kMaxServices; i++) {
        if (gRegistered[i].service) continue;
        svc->retain();
        if (uuid) uuid->retain();
        gRegistered[i] = {svc, uuid};
        break;
    }
    IOLockUnlock(lock());

    OSDictionary *p = nullptr;
    svc->CopyProperties(&p);
    OSString *v = p ? OSDynamicCast(OSString, p->getObject("XeneonVersion")) : nullptr;
    LOG("%{public}s %{public}s registered for display %{public}s", className(svc, p),
        v ? v->getCStringNoCopy() : "unknown", uuid ? uuid->getCStringNoCopy() : "(none: touch will not route)");
    OSSafeReleaseNULL(p);
}

void removeFrom(Entry *list, IOService *svc)
{
    for (int i = 0; i < kMaxServices; i++) {
        if (list[i].service != svc) continue;
        OSSafeReleaseNULL(list[i].uuid);
        list[i].service->release();
        list[i] = {};
    }
}
} // namespace

void XeneonReadPersonality(IOService *service, XeneonPersonality *out)
{
    *out = {nullptr, 1000, 1000, false};
    OSDictionary *mine = nullptr;
    if (service->CopyProperties(&mine) != kIOReturnSuccess || !mine) return;
    out->displayUUID = OSDynamicCast(OSString, mine->getObject("XeneonDisplayUUID"));
    if (out->displayUUID) out->displayUUID->retain();
    OSNumber *sx = OSDynamicCast(OSNumber, mine->getObject("XeneonScaleXPermille"));
    OSNumber *sy = OSDynamicCast(OSNumber, mine->getObject("XeneonScaleYPermille"));
    if (sx) out->scaleX = sx->unsigned32BitValue();
    if (sy) out->scaleY = sy->unsigned32BitValue();
    out->skipModeSwitch = mine->getObject("XeneonSkipModeSwitch") == kOSBooleanTrue;
    mine->release();
}

void XeneonReleasePersonality(XeneonPersonality *p) { OSSafeReleaseNULL(p->displayUUID); }

kern_return_t XeneonSetCommonProperties(IOService *service, bool advertiseTouchscreen)
{
    OSDictionary *props = OSDictionary::withCapacity(8);
    OSDictionary *surface = OSDictionary::withCapacity(2);
    if (!props || !surface) { OSSafeReleaseNULL(props); OSSafeReleaseNULL(surface); return kIOReturnNoMemory; }
    props->setObject(kIOHIDEventDriverHandlesReport, kOSBooleanTrue);
    props->setObject("DisplayIntegrated", kOSBooleanTrue);
    // Measured active area (the controller's descriptor claims 217 x 91 mm).
    setNumber(surface, "Width", (uint64_t)XT_PANEL_WIDTH_MM << 16);
    setNumber(surface, "Height", (uint64_t)XT_PANEL_HEIGHT_MM << 16);
    props->setObject(kIOHIDSurfaceDimensionsKey, surface);
    surface->release();
    if (advertiseTouchscreen) {
        setNumber(props, "PrimaryUsagePage", kHIDPage_Digitizer);
        setNumber(props, "PrimaryUsage", kHIDUsage_Dig_TouchScreen);
        OSDictionary *pair = OSDictionary::withCapacity(2);
        OSArray *pairs = OSArray::withCapacity(1);
        if (pair && pairs) {
            setNumber(pair, "DeviceUsagePage", kHIDPage_Digitizer);
            setNumber(pair, "DeviceUsage", kHIDUsage_Dig_TouchScreen);
            pairs->setObject(pair);
            props->setObject("DeviceUsagePairs", pairs);
        }
        OSSafeReleaseNULL(pair); OSSafeReleaseNULL(pairs);
    }
    kern_return_t ret = service->SetProperties(props);
    props->release();
    return ret;
}

void XeneonCreateConfigNub(IOService *touchService)
{
    IOService *nub = nullptr;
    kern_return_t r = touchService->Create(touchService, "XeneonConfigNubProperties", &nub);
    if (r != kIOReturnSuccess) LOG("config nub create failed 0x%x", r);
    OSSafeReleaseNULL(nub);
}

void XeneonRegisterWhenKnown(IOService *service, OSString *fallbackUUID)
{
    IOLockLock(lock());
    OSString *u = gUUID ? gUUID : fallbackUUID;
    if (u) { u->retain(); IOLockUnlock(lock()); applyAndRegister(service, u); u->release(); return; }
    for (int i = 0; i < kMaxServices; i++) {
        if (gPending[i].service) continue;
        service->retain();
        gPending[i] = {service, nullptr};
        IOLockUnlock(lock());
        LOG("touch service waiting for the display UUID from the app");
        return;
    }
    IOLockUnlock(lock());
    LOG("pending list full: registering without a display UUID");
    applyAndRegister(service, nullptr);
}

void XeneonServiceStopped(IOService *service)
{
    IOLockLock(lock());
    removeFrom(gPending, service);
    removeFrom(gRegistered, service);
    IOLockUnlock(lock());
}

bool XeneonSetDisplayUUID(OSString *uuid)
{
    IOService *todo[kMaxServices] = {};
    IOLockLock(lock());
    bool changed = !gUUID || !gUUID->isEqualTo(uuid);
    if (changed) { OSSafeReleaseNULL(gUUID); gUUID = uuid; gUUID->retain(); }
    for (int i = 0; i < kMaxServices; i++) { todo[i] = gPending[i].service; gPending[i] = {}; }
    bool stale = false;
    for (int i = 0; i < kMaxServices; i++)
        if (gRegistered[i].service && (!gRegistered[i].uuid || !gRegistered[i].uuid->isEqualTo(uuid))) stale = true;
    IOLockUnlock(lock());
    if (changed) LOG("display UUID %{public}s", uuid->getCStringNoCopy());
    if (stale) LOG("a touch service is registered for another display; it needs to reconnect");
    for (int i = 0; i < kMaxServices; i++) {
        if (!todo[i]) continue;
        applyAndRegister(todo[i], uuid);
        todo[i]->release();
    }
    return stale;
}

kern_return_t XeneonPushPointerSteps(IOHIDEventService *service, uint32_t steps)
{
    if (steps == 0 || steps > XT_PUSH_POINTER_MAX_STEPS) return kIOReturnBadArgument;
    kern_return_t ret = kIOReturnSuccess;
    for (uint32_t i = 0; i < steps && ret == kIOReturnSuccess; i++) {
        ret = service->dispatchRelativePointerEvent(mach_absolute_time(), 0, XT_PUSH_POINTER_STEP_PX << 16, 0, 0, false);
        IOSleep(XT_PUSH_POINTER_STEP_MS);
    }
    return ret;
}

// Hands the push to a registered touch service, which runs it on its own queue (not the user client's).
kern_return_t XeneonPushPointerDown(uint32_t steps)
{
    IOService *svc = nullptr;
    IOLockLock(lock());
    for (int i = 0; i < kMaxServices && !svc; i++)
        if (gRegistered[i].service) { svc = gRegistered[i].service; svc->retain(); }
    IOLockUnlock(lock());
    if (!svc) return kIOReturnNotReady;
    kern_return_t ret = kIOReturnUnsupported;
    if (XeneonTouchMT *mt = OSDynamicCast(XeneonTouchMT, svc)) ret = mt->PushPointer(steps);
    else if (XeneonTouch *st = OSDynamicCast(XeneonTouch, svc)) ret = st->PushPointer(steps);
    svc->release();
    return ret;
}

void XeneonSetScale(uint32_t x, uint32_t y)
{
    uint64_t v = (uint64_t)x << 32 | y;
    if (__atomic_exchange_n(&gScale, v, __ATOMIC_RELAXED) != v) LOG("scale %u/%u per mille", x, y);
}

void XeneonCurrentScale(const XeneonPersonality &p, uint32_t *x, uint32_t *y)
{
    uint64_t v = __atomic_load_n(&gScale, __ATOMIC_RELAXED);
    uint32_t ax = (uint32_t)(v >> 32), ay = (uint32_t)v;
    if (ax && ay) { *x = ax; *y = ay; } else { *x = p.scaleX; *y = p.scaleY; }
}
