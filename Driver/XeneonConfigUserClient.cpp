#include <os/log.h>
#include <DriverKit/DriverKit.h>
#include <DriverKit/OSCollections.h>
#include "XeneonConfigUserClient.h"
#include "XeneonShared.h"
#include "XeneonProtocol.h"

#define LOG(fmt, ...) os_log(OS_LOG_DEFAULT, "XeneonConfigUserClient: " fmt, ##__VA_ARGS__)

// Only the Xeneon Touch app may configure the driver. The dext entitlement allow-any-userclient-access lets any
// process open this user client, so check the caller's application identifier (team ID + bundle ID). macOS only
// grants that entitlement to apps signed by the team with a matching provisioning profile.
static bool callerAllowed(IOUserClient *uc)
{
    OSDictionary *mine = nullptr, *ents = nullptr;
    bool ok = false;
    if (uc->CopyProperties(&mine) == kIOReturnSuccess && mine && uc->CopyClientEntitlements(&ents) == kIOReturnSuccess && ents) {
        OSString *want = OSDynamicCast(OSString, mine->getObject("XeneonClientApplicationIdentifier"));
        OSString *have = OSDynamicCast(OSString, ents->getObject("com.apple.application-identifier"));
        ok = want && have && want->isEqualTo(have);
        if (!ok) LOG("refused a client: application identifier %{public}s", have ? have->getCStringNoCopy() : "(none)");
    }
    OSSafeReleaseNULL(mine);
    OSSafeReleaseNULL(ents);
    return ok;
}

// 8-4-4-4-12 hex digits with dashes.
static bool isUUID(const char *s)
{
    for (int i = 0; i < 36; i++) {
        char c = s[i];
        bool dash = i == 8 || i == 13 || i == 18 || i == 23;
        if (dash ? c != '-' : !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))) return false;
    }
    return true;
}

kern_return_t IMPL(XeneonConfigUserClient, Start)
{
    return Start(provider, SUPERDISPATCH);
}

kern_return_t XeneonConfigUserClient::ExternalMethod(uint64_t selector, IOUserClientMethodArguments *a,
                                                     const IOUserClientMethodDispatch *, OSObject *, void *)
{
    // Checked per call (calls are rare: the app sends only changes).
    if (!callerAllowed(this)) return kIOReturnNotPermitted;
    switch (selector) {
    case XT_SELECTOR_SET_UUID: {
        // 36-character UUID string, optionally NUL-terminated. Output scalar 0 (if asked for): 1 when a touch
        // service is registered for another display and the device must reconnect to pick up this one.
        if (!a->structureInput) return kIOReturnBadArgument;
        size_t len = a->structureInput->getLength();
        const char *in = (const char *)a->structureInput->getBytesNoCopy();
        if (!(len == 36 || (len == 37 && in[36] == 0)) || !isUUID(in)) return kIOReturnBadArgument;
        char buf[37] = {};
        memcpy(buf, in, 36);
        OSString *uuid = OSString::withCString(buf);
        if (!uuid) return kIOReturnNoMemory;
        bool stale = XeneonSetDisplayUUID(uuid);
        uuid->release();
        if (a->scalarOutput && a->scalarOutputCount >= 1) { a->scalarOutput[0] = stale; a->scalarOutputCount = 1; }
        return kIOReturnSuccess;
    }
    case XT_SELECTOR_SET_SCALE:
        if (a->scalarInputCount != 2) return kIOReturnBadArgument;
        for (int i = 0; i < 2; i++)
            if (a->scalarInput[i] < XT_SCALE_MIN || a->scalarInput[i] > XT_SCALE_MAX) return kIOReturnBadArgument;
        XeneonSetScale((uint32_t)a->scalarInput[0], (uint32_t)a->scalarInput[1]);
        return kIOReturnSuccess;
    case XT_SELECTOR_PUSH_POINTER:
        // Keep narrow; see XT_SELECTOR_PUSH_POINTER.
        if (a->scalarInputCount != 1 || a->scalarInput[0] == 0 || a->scalarInput[0] > XT_PUSH_POINTER_MAX_STEPS)
            return kIOReturnBadArgument;
        return XeneonPushPointerDown((uint32_t)a->scalarInput[0]);
    default:
        return kIOReturnBadArgument;
    }
}
