#include <os/log.h>
#include <DriverKit/IOLib.h>
#include "XeneonShared.h"

#define LOG(fmt, ...) os_log(OS_LOG_DEFAULT, "XeneonShared: " fmt, ##__VA_ARGS__)

namespace {
struct Pending { IOService *service; XeneonApplyUUID apply; };
constexpr int kMaxPending = 8;
IOLock *gLock;
OSString *gUUID;
Pending gPending[kMaxPending];
uint32_t gScaleX, gScaleY;
}

void XeneonSharedInit(void)
{
    if (!gLock) gLock = IOLockAlloc();
}

OSString *XeneonCopyDisplayUUID(void)
{
    XeneonSharedInit();
    IOLockLock(gLock);
    OSString *u = gUUID;
    if (u) u->retain();
    IOLockUnlock(gLock);
    return u;
}

void XeneonSetDisplayUUID(OSString *uuid)
{
    XeneonSharedInit();
    Pending todo[kMaxPending] = {};
    IOLockLock(gLock);
    bool changed = !gUUID || !gUUID->isEqualTo(uuid);
    OSSafeReleaseNULL(gUUID);
    gUUID = uuid;
    gUUID->retain();
    for (int i = 0; i < kMaxPending; i++) { todo[i] = gPending[i]; gPending[i] = {}; }
    IOLockUnlock(gLock);
    LOG("display UUID %{public}s%{public}s", uuid->getCStringNoCopy(), changed ? "" : " (unchanged)");
    for (int i = 0; i < kMaxPending; i++) {
        if (!todo[i].service) continue;
        todo[i].apply(todo[i].service, uuid);
        todo[i].service->release();
    }
}

bool XeneonAddPending(IOService *service, XeneonApplyUUID apply)
{
    XeneonSharedInit();
    IOLockLock(gLock);
    if (gUUID) { IOLockUnlock(gLock); return false; }
    for (int i = 0; i < kMaxPending; i++) {
        if (!gPending[i].service) {
            service->retain();
            gPending[i] = {service, apply};
            break;
        }
    }
    IOLockUnlock(gLock);
    LOG("touch service waiting for the display UUID from the app");
    return true;
}

void XeneonRemovePending(IOService *service)
{
    XeneonSharedInit();
    IOService *drop = nullptr;
    IOLockLock(gLock);
    for (int i = 0; i < kMaxPending; i++)
        if (gPending[i].service == service) { drop = service; gPending[i] = {}; }
    IOLockUnlock(gLock);
    if (drop) drop->release();
}

void XeneonSetScale(uint32_t x, uint32_t y)
{
    XeneonSharedInit();
    IOLockLock(gLock);
    gScaleX = x; gScaleY = y;
    IOLockUnlock(gLock);
    LOG("scale %u/%u per mille", x, y);
}

void XeneonGetScale(uint32_t *x, uint32_t *y)
{
    XeneonSharedInit();
    IOLockLock(gLock);
    *x = gScaleX; *y = gScaleY;
    IOLockUnlock(gLock);
}

void XeneonRegisterWhenKnown(IOService *service, OSString *fallbackUUID, XeneonApplyUUID apply)
{
    OSString *u = XeneonCopyDisplayUUID();
    if (!u && fallbackUUID) { u = fallbackUUID; u->retain(); }
    if (!u && XeneonAddPending(service, apply)) return;
    if (!u) u = XeneonCopyDisplayUUID();   // arrived between the two checks
    if (u) { apply(service, u); u->release(); }
}

void XeneonCreateConfigNub(IOService *touchService)
{
    IOService *nub = nullptr;
    kern_return_t r = touchService->Create(touchService, "XeneonConfigNubProperties", &nub);
    if (r != kIOReturnSuccess) LOG("config nub create failed 0x%x", r);
    OSSafeReleaseNULL(nub);
}
