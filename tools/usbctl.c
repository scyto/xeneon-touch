// Sends the exact control requests Windows sends to the Xeneon touch controller (27c0:0859).
// Build: clang usbctl.c -framework IOKit -framework CoreFoundation -o usbctl
#include <stdio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <unistd.h>
#include <string.h>
#include <time.h>
#include <stdlib.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>
#include <IOKit/IOCFPlugIn.h>

static IOUSBDeviceInterface **dev;
static double t0;

static IOReturn req(UInt8 type, UInt8 r, UInt16 val, UInt16 idx, UInt16 len, UInt8 *data, const char *what)
{
    IOUSBDevRequest q = { type, r, val, idx, len, data, 0 };
    IOReturn ret = (*dev)->DeviceRequest(dev, &q);
    printf("%8.1f ms %-28s ret 0x%08x done %u", clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1e6 - t0, what, ret, (unsigned)q.wLenDone);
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

static void sequence(void)
{
    if (getenv("STR255")) {
        UInt8 sb[256];
        req(0x80, 0x06, 0x0300, 0x0000, 255, sb, "GET_STRING 0 len255");
        for (UInt16 i = 1; i <= 3; i++) { char w[32]; snprintf(w, sizeof w, "GET_STRING %u len255", i); req(0x80, 0x06, 0x0300 | i, 0x0409, 255, sb, w); }
    }
    UInt8 buf[256] = {0};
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
}

int main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    if (argc > 1 && !strcmp(argv[1], "reset")) {
        // bus reset without re-enumeration (no string reads), then configure ourselves and switch
        io_service_t s = findDev(); dev = s ? openIf(s) : NULL;
        if (!dev) { printf("not found\n"); return 1; }
        IOReturn o = (*dev)->USBDeviceOpenSeize(dev);
        printf("open 0x%08x\n", o);
        printf("reset 0x%08x\n", (*dev)->ResetDevice(dev));
        printf("set config 0x%08x\n", (*dev)->SetConfiguration(dev, 1));
        sequence();
        if (o == kIOReturnSuccess) (*dev)->USBDeviceClose(dev);
        return 0;
    }
    if (argc > 2 && !strcmp(argv[1], "burst")) {
        // burst <seconds> [mode]: SET input mode every 5 ms, print GET 0x0A periodically
        int secs = atoi(argv[2]); UInt8 modeVal = argc > 3 ? (UInt8)atoi(argv[3]) : 2;
        io_service_t s = findDev(); dev = s ? openIf(s) : NULL;
        if (!dev) { printf("not found\n"); return 1; }
        UInt8 mode[3] = {0x21, modeVal, 0x00};
        int ok = 0, fail = 0;
        for (int i = 0; i < secs * 200; i++) {
            IOUSBDevRequest q = { 0x21, 0x09, 0x0321, 0, 3, mode, 0 };
            if ((*dev)->DeviceRequest(dev, &q) == kIOReturnSuccess) ok++; else fail++;
            usleep(5000);
        }
        printf("burst mode %u: %d ok, %d failed\n", modeVal, ok, fail);
        return 0;
    }
    if (argc > 1 && !strcmp(argv[1], "watch")) {
        uint64_t lastId = 0; int present = 0;
        { io_service_t n = findDev(); if (n) { IORegistryEntryGetRegistryEntryID(n, &lastId); present = 1; IOObjectRelease(n); } }
        printf("watching (present now: %d)\n", present);
        for (;;) {
            io_service_t n = findDev();
            uint64_t id = 0;
            if (n) IORegistryEntryGetRegistryEntryID(n, &id);
            if (n && id != lastId) {
                t0 = clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1e6;
                time_t now = time(NULL);
                printf("--- device appeared %s", ctime(&now));
                // wait until configured (interfaces published), then fire like Windows (~40 ms after config)
                int waited = 0;
                for (; waited < 3000; waited++) {
                    io_iterator_t it = 0; int ifs = 0;
                    if (IORegistryEntryGetChildIterator(n, kIOServicePlane, &it) == KERN_SUCCESS) {
                        io_object_t c; while ((c = IOIteratorNext(it))) { if (IOObjectConformsTo(c, "IOUSBHostInterface")) ifs++; IOObjectRelease(c); }
                        IOObjectRelease(it);
                    }
                    if (ifs >= 3) break;
                    usleep(1000);
                }
                printf("interfaces up after %d ms\n", waited);
                usleep(40000);
                dev = openIf(n);
                if (dev) { sequence(); (*dev)->Release(dev); dev = NULL; }
                lastId = id;
            } else if (!n && present) {
                printf("--- device gone\n");
            }
            present = n != 0;
            if (n) IOObjectRelease(n);
            usleep(1000);
        }
    }

    t0 = clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1e6;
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
        uint64_t oldId = 0; IORegistryEntryGetRegistryEntryID(s, &oldId);
        IOObjectRelease(s);
        for (int i = 0; i < 5000; i++) {
            io_service_t n = findDev();
            uint64_t id = 0;
            if (n) IORegistryEntryGetRegistryEntryID(n, &id);
            if (n && id != oldId) { printf("back after ~%d ms\n", i); IOObjectRelease(n); break; }
            if (n) IOObjectRelease(n);
            usleep(1000);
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

    sequence();
    (*dev)->Release(dev);
    return 0;
}
