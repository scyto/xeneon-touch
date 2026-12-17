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
    RegisterService();
    LOG("started");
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
