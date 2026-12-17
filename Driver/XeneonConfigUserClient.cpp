#include <os/log.h>
#include <DriverKit/DriverKit.h>
#include <DriverKit/OSCollections.h>
#include "XeneonConfigUserClient.h"
#include "XeneonShared.h"

#define LOG(fmt, ...) os_log(OS_LOG_DEFAULT, "XeneonConfigUserClient: " fmt, ##__VA_ARGS__)

kern_return_t IMPL(XeneonConfigUserClient, Start)
{
    return Start(provider, SUPERDISPATCH);
}

kern_return_t XeneonConfigUserClient::ExternalMethod(uint64_t selector, IOUserClientMethodArguments *a,
                                                     const IOUserClientMethodDispatch *, OSObject *, void *)
{
    switch (selector) {
    case 0: {
        if (!a->structureInput) return kIOReturnBadArgument;
        size_t len = a->structureInput->getLength();
        if (len < 36 || len > 64) return kIOReturnBadArgument;
        char buf[65] = {};
        memcpy(buf, a->structureInput->getBytesNoCopy(), len);
        buf[36] = 0;
        OSString *uuid = OSString::withCString(buf);
        if (!uuid) return kIOReturnNoMemory;
        XeneonSetDisplayUUID(uuid);
        uuid->release();
        return kIOReturnSuccess;
    }
    case 1:
        if (a->scalarInputCount != 2) return kIOReturnBadArgument;
        if (a->scalarInput[0] < 100 || a->scalarInput[0] > 4000 || a->scalarInput[1] < 100 || a->scalarInput[1] > 4000)
            return kIOReturnBadArgument;
        XeneonSetScale((uint32_t)a->scalarInput[0], (uint32_t)a->scalarInput[1]);
        return kIOReturnSuccess;
    default:
        return kIOReturnBadArgument;
    }
}
