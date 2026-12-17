#include <os/log.h>
#include <DriverKit/DriverKit.h>
#include <DriverKit/OSCollections.h>
#include "XeneonConfigUserClient.h"
#include "XeneonShared.h"
#include "XeneonProtocol.h"

kern_return_t IMPL(XeneonConfigUserClient, Start)
{
    return Start(provider, SUPERDISPATCH);
}

kern_return_t XeneonConfigUserClient::ExternalMethod(uint64_t selector, IOUserClientMethodArguments *a,
                                                     const IOUserClientMethodDispatch *, OSObject *, void *)
{
    switch (selector) {
    case XT_SELECTOR_SET_UUID: {
        // 36-character UUID string, optionally NUL-terminated. Output scalar 0 (if asked for): 1 when a touch
        // service is registered for another display and the device must reconnect to pick up this one.
        if (!a->structureInput) return kIOReturnBadArgument;
        size_t len = a->structureInput->getLength();
        const char *in = (const char *)a->structureInput->getBytesNoCopy();
        if (!(len == 36 || (len == 37 && in[36] == 0))) return kIOReturnBadArgument;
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
    default:
        return kIOReturnBadArgument;
    }
}
