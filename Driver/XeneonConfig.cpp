#include <os/log.h>
#include <DriverKit/DriverKit.h>
#include <DriverKit/IOUserClient.h>
#include "XeneonConfig.h"
#include "XeneonShared.h"

#define LOG(fmt, ...) os_log(OS_LOG_DEFAULT, "XeneonConfig: " fmt, ##__VA_ARGS__)

kern_return_t IMPL(XeneonConfig, Start)
{
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) return ret;
    XeneonSharedInit();
    // XeneonVersion comes from the personality (stamped at build time: v1.2.3 or dev-<sha>).
    OSDictionary *props = nullptr;
    const char *version = "unknown";
    if (CopyProperties(&props) == kIOReturnSuccess && props) {
        OSString *v = OSDynamicCast(OSString, props->getObject("XeneonVersion"));
        if (v) version = v->getCStringNoCopy();
    }
    RegisterService();
    LOG("started, driver %{public}s", version);
    OSSafeReleaseNULL(props);
    return kIOReturnSuccess;
}

kern_return_t IMPL(XeneonConfig, NewUserClient)
{
    IOService *client = nullptr;
    kern_return_t ret = Create(this, "UserClientProperties", &client);
    if (ret != kIOReturnSuccess) { LOG("user client create failed 0x%x", ret); return ret; }
    *userClient = OSDynamicCast(IOUserClient, client);
    if (!*userClient) { client->release(); return kIOReturnError; }
    return kIOReturnSuccess;
}
