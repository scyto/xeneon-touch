// Sends the exact control requests Windows sends to the Xeneon touch controller (27c0:0859).
// Build: clang usbctl.c -framework IOKit -framework CoreFoundation -o usbctl
#include <stdio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <unistd.h>
#include <string.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>
#include <IOKit/IOCFPlugIn.h>

static IOUSBDeviceInterface **dev;

static IOReturn req(UInt8 type, UInt8 r, UInt16 val, UInt16 idx, UInt16 len, UInt8 *data, const char *what)
{
    IOUSBDevRequest q = { type, r, val, idx, len, data, 0 };
    IOReturn ret = (*dev)->DeviceRequest(dev, &q);
    printf("%-28s ret 0x%08x done %u", what, ret, (unsigned)q.wLenDone);
    if ((type & 0x80) && ret == kIOReturnSuccess) {
        printf(" data:");
        for (unsigned i = 0; i < q.wLenDone; i++) printf(" %02x", data[i]);
    }
    printf("\n");
    return ret;
}

static io_service_t findDev(void)
{
    CFMutableDictionaryRef m = IOServiceMatching("IOUSBHostDevice");
    int vid = 0x27c0, pid = 0x0859;
    CFDictionarySetValue(m, CFSTR("idVendor"), CFNumberCreate(NULL, kCFNumberIntType, &vid));
    CFDictionarySetValue(m, CFSTR("idProduct"), CFNumberCreate(NULL, kCFNumberIntType, &pid));
    return IOServiceGetMatchingService(kIOMainPortDefault, m);
}

static IOUSBDeviceInterface **openIf(io_service_t svc)
{
    IOCFPlugInInterface **plug; SInt32 score; IOUSBDeviceInterface **d = NULL;
    if (IOCreatePlugInInterfaceForService(svc, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plug, &score)) return NULL;
    (*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID), (LPVOID *)&d);
    (*plug)->Release(plug);
    return d;
}

int main(int argc, char **argv)
{
    if (argc > 1 && !strcmp(argv[1], "reenum")) {
        io_service_t s = findDev();
        IOUSBDeviceInterface **d = s ? openIf(s) : NULL;
        if (!d) { printf("not found\n"); return 1; }
        IOReturn o = (*d)->USBDeviceOpen(d);
        printf("open 0x%08x\n", o);
        IOReturn r = (*d)->USBDeviceReEnumerate(d, 0);
        printf("reenumerate 0x%08x\n", r);
        if (o == kIOReturnSuccess) (*d)->USBDeviceClose(d);
        (*d)->Release(d);
        IOObjectRelease(s);
        usleep(200000);
        for (int i = 0; i < 1000; i++) {
            io_service_t n = findDev();
            if (n && n != s) { printf("back after %d ms\n", 200 + i * 5); break; }
            if (n) IOObjectRelease(n);
            usleep(5000);
        }
    }

    CFMutableDictionaryRef m = IOServiceMatching("IOUSBHostDevice");
    int vid = 0x27c0, pid = 0x0859;
    CFDictionarySetValue(m, CFSTR("idVendor"), CFNumberCreate(NULL, kCFNumberIntType, &vid));
    CFDictionarySetValue(m, CFSTR("idProduct"), CFNumberCreate(NULL, kCFNumberIntType, &pid));
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, m);
    if (!svc) { printf("device not found\n"); return 1; }
    IOCFPlugInInterface **plug; SInt32 score;
    if (IOCreatePlugInInterfaceForService(svc, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plug, &score)) {
        printf("plugin failed\n"); return 1;
    }
    (*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID), (LPVOID *)&dev);
    (*plug)->Release(plug);
    if (!dev) { printf("no device interface\n"); return 1; }

    UInt8 buf[256] = {0};
    req(0x80, 0x06, 0x03EE, 0, 18, buf, "GET_DESCRIPTOR string 0xEE");
    req(0x80, 0x06, 0x0200, 0, 255, buf, "GET_DESCRIPTOR config 255");
    req(0x80, 0x06, 0x0F00, 0, 5, buf, "GET_DESCRIPTOR BOS");
    req(0x80, 0x06, 0x0300, 0, 255, buf, "GET_DESCRIPTOR string 0");
    for (UInt16 i = 0; i < 3; i++) {
        char w[32]; snprintf(w, sizeof w, "SET_IDLE iface %u", i);
        req(0x21, 0x0A, 0, i, 0, NULL, w);
    }
    req(0xA1, 0x01, 0x030A, 0, 2, buf, "GET_REPORT feature 0x0A");
    UInt8 mode[3] = {0x21, 0x02, 0x00};
    req(0x21, 0x09, 0x0321, 0, 3, mode, "SET_REPORT feature 0x21");
    usleep(7000);
    req(0x21, 0x09, 0x0321, 0, 3, mode, "SET_REPORT feature 0x21");
    req(0xA1, 0x01, 0x0321, 0, 3, buf, "GET_REPORT feature 0x21");
    (*dev)->Release(dev);
    return 0;
}
