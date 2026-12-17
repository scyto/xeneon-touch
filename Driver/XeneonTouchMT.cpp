#include <os/log.h>
#include <DriverKit/DriverKit.h>
#include <DriverKit/OSCollections.h>
#include <DriverKit/IOBufferMemoryDescriptor.h>
#include <HIDDriverKit/HIDDriverKit.h>
#include "XeneonTouchMT.h"
#include "XeneonShared.h"

#define LOG(fmt, ...) os_log(OS_LOG_DEFAULT, "XeneonTouchMT: " fmt, ##__VA_ARGS__)

// Report 0x0D (54 bytes): [0]=0x0D, then 10 contacts of 5 bytes
//   byte0: bit0 tip switch, bits 4..7 contact id; then X (16 bit, 0..16383), Y (16 bit, 0..9599)
// then scan time (16 bit) and contact count (8 bit).
static constexpr uint8_t  kReportID = 0x0D;
static constexpr uint32_t kSlots = 10;
static constexpr uint32_t kMaxX = 16383;
static constexpr uint32_t kMaxY = 9599;

struct Contact { bool down; IOFixed x; IOFixed y; uint32_t ident; };

struct XeneonTouchMT_IVars {
    IOHIDInterface *interface;
    uint32_t scaleX, scaleY;     // per-mille, see Info.plist
    Contact contacts[16];        // indexed by contact id (4 bits)
    uint32_t reports;
    uint32_t nextIdent;          // last identifier handed out (1..kMaxIdentifier), see newIdentifier()
};

// WindowServer indexes touch paths by identifier and rejects identifiers >= 30 ("MAX_PATH_COUNT").
// Hand out identifiers round-robin in 1..29, skipping any still in use, so a quick lift + retouch gets a
// different identifier than the finger that just lifted, without ever running past the limit.
static constexpr uint32_t kMaxIdentifier = 29;

static uint32_t newIdentifier(XeneonTouchMT_IVars *iv)
{
    for (uint32_t tries = 0; tries < kMaxIdentifier; tries++) {
        iv->nextIdent = iv->nextIdent % kMaxIdentifier + 1;
        bool used = false;
        for (uint32_t i = 0; i < 16; i++)
            if (iv->contacts[i].down && iv->contacts[i].ident == iv->nextIdent) used = true;
        if (!used) return iv->nextIdent;
    }
    return iv->nextIdent;
}

bool XeneonTouchMT::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(XeneonTouchMT_IVars, 1);
    if (!ivars) return false;
    ivars->scaleX = ivars->scaleY = 1000;
    return true;
}

void XeneonTouchMT::free()
{
    if (ivars) OSSafeReleaseNULL(ivars->interface);
    IOSafeDeleteNULL(ivars, XeneonTouchMT_IVars, 1);
    super::free();
}

static void setNumber(OSDictionary *d, const char *key, uint64_t v)
{
    OSNumber *n = OSNumber::withNumber(v, 32);
    if (n) { d->setObject(key, n); n->release(); }
}

static kern_return_t featureReport(IOHIDInterface *iface, bool set, uint8_t id, const uint8_t *data, uint32_t len,
                                   uint8_t *out, uint32_t outLen)
{
    IOBufferMemoryDescriptor *buf = nullptr;
    kern_return_t ret = IOBufferMemoryDescriptor::Create(set ? kIOMemoryDirectionOut : kIOMemoryDirectionIn,
                                                         set ? len : outLen, 0, &buf);
    if (ret != kIOReturnSuccess) return ret;
    IOAddressSegment seg = {};
    buf->GetAddressRange(&seg);
    uint8_t *p = (uint8_t *)seg.address;
    if (set) { memcpy(p, data, len); buf->SetLength(len); }
    ret = set ? iface->SetReport(buf, kIOHIDReportTypeFeature, id)
              : iface->GetReport(buf, kIOHIDReportTypeFeature, id);
    if (!set && ret == kIOReturnSuccess && out) memcpy(out, p, outLen);
    buf->release();
    return ret;
}


// Called (possibly later, from the config user client) once the display UUID is known.
static void applyDisplayUUID(IOService *svc, OSString *uuid)
{
    OSDictionary *d = OSDictionary::withCapacity(1);
    d->setObject("displayUUID", uuid);
    svc->SetProperties(d);
    d->release();
    svc->RegisterService();
    OSDictionary *p = nullptr;
    const char *version = "unknown";
    if (svc->CopyProperties(&p) == kIOReturnSuccess && p) {
        OSString *v = OSDynamicCast(OSString, p->getObject("XeneonVersion"));
        if (v) version = v->getCStringNoCopy();
    }
    os_log(OS_LOG_DEFAULT, "%{public}s %{public}s registered for display %{public}s", "XeneonTouchMT", version,
           uuid->getCStringNoCopy());
    OSSafeReleaseNULL(p);
}

static void registerWhenDisplayKnown(IOService *svc, OSString *fallback)
{
    XeneonRegisterWhenKnown(svc, fallback, applyDisplayUUID);
}

kern_return_t IMPL(XeneonTouchMT, Start)
{
    kern_return_t ret = Start(provider, SUPERDISPATCH);
    if (ret != kIOReturnSuccess) { LOG("super Start failed 0x%x", ret); return ret; }

    ivars->interface = OSDynamicCast(IOHIDInterface, provider);
    if (ivars->interface) ivars->interface->retain();

    OSDictionary *props = OSDictionary::withCapacity(8);
    OSDictionary *mine = nullptr;
    OSString *personalityUUID = nullptr;
    bool skipSwitch = false;
    if (CopyProperties(&mine) == kIOReturnSuccess && mine) {
        // Optional fixed UUID in the personality (development builds); normally the app supplies it.
        personalityUUID = OSDynamicCast(OSString, mine->getObject("XeneonDisplayUUID"));
        if (personalityUUID) personalityUUID->retain();
        OSNumber *sx = OSDynamicCast(OSNumber, mine->getObject("XeneonScaleXPermille"));
        OSNumber *sy = OSDynamicCast(OSNumber, mine->getObject("XeneonScaleYPermille"));
        if (sx) ivars->scaleX = sx->unsigned32BitValue();
        if (sy) ivars->scaleY = sy->unsigned32BitValue();
        skipSwitch = mine->getObject("XeneonSkipModeSwitch") == kOSBooleanTrue;
        mine->release();
    }
    props->setObject(kIOHIDEventDriverHandlesReport, kOSBooleanTrue);
    props->setObject("DisplayIntegrated", kOSBooleanTrue);
    OSDictionary *surface = OSDictionary::withCapacity(2);
    setNumber(surface, "Width", (uint64_t)350 << 16);
    setNumber(surface, "Height", (uint64_t)100 << 16);
    props->setObject(kIOHIDSurfaceDimensionsKey, surface);
    surface->release();
    ret = SetProperties(props);
    props->release();
    LOG("SetProperties 0x%x", ret);

    // Same sequence Windows uses (captured 2026-12-16): read Contact Count Maximum
    // (feature 0x0A), then set Input Mode = 2 (multi-touch), Device Index 0, twice.
    if (ivars->interface && !skipSwitch) {
        uint8_t cmax[2] = {};
        kern_return_t g = featureReport(ivars->interface, false, 0x0A, nullptr, 0, cmax, sizeof(cmax));
        static const uint8_t mode[3] = {0x21, 0x02, 0x00};
        kern_return_t s1 = featureReport(ivars->interface, true, 0x21, mode, sizeof(mode), nullptr, 0);
        IOSleep(7);
        kern_return_t s2 = featureReport(ivars->interface, true, 0x21, mode, sizeof(mode), nullptr, 0);
        LOG("contact max get 0x%x (%02x %02x), input mode set 0x%x / 0x%x", g, cmax[0], cmax[1], s1, s2);
    }

    XeneonCreateConfigNub(this);
    registerWhenDisplayKnown(this, personalityUUID);
    OSSafeReleaseNULL(personalityUUID);
    LOG("started");
    return kIOReturnSuccess;
}

kern_return_t IMPL(XeneonTouchMT, Stop)
{
    LOG("stopping");
    XeneonRemovePending(this);
    return Stop(provider, SUPERDISPATCH);
}

void XeneonTouchMT::handleReport(uint64_t timestamp, uint8_t *report, uint32_t reportLength,
                                 IOHIDReportType type, uint32_t reportID)
{
    if (type != kIOHIDReportTypeInput || reportLength < 1 + kSlots * 5 + 3 || report[0] != kReportID) return;

    uint32_t count = report[1 + kSlots * 5 + 2];
    if (count > kSlots) count = kSlots;
    if (ivars->reports++ < 3) LOG("multi-touch report, %u contacts", count);

    uint32_t scaleX = ivars->scaleX, scaleY = ivars->scaleY, ax, ay;
    XeneonGetScale(&ax, &ay);
    if (ax && ay) { scaleX = ax; scaleY = ay; }
    IOHIDDigitizerTouchData touches[16] = {};
    uint32_t n = 0;
    bool seen[16] = {};
    for (uint32_t i = 0; i < count; i++) {
        const uint8_t *c = report + 1 + i * 5;
        bool down = c[0] & 1;
        uint32_t id = c[0] >> 4;
        uint32_t rx = c[1] | (c[2] << 8), ry = c[3] | (c[4] << 8);
        if (rx > kMaxX) rx = kMaxX;
        if (ry > kMaxY) ry = kMaxY;
        Contact &st = ivars->contacts[id];
        if (seen[id]) continue;
        seen[id] = true;
        if (!down && !st.down) continue;          // repeated lift for a finger already up
        if (down && !st.down) st.ident = newIdentifier(ivars);   // new finger: new identifier
        IOFixed x = down ? (IOFixed)(((uint64_t)rx << 16) * scaleX / 1000 / kMaxX) : st.x;
        IOFixed y = down ? (IOFixed)(((uint64_t)ry << 16) * scaleY / 1000 / kMaxY) : st.y;

        IOHIDDigitizerTouchData &t = touches[n++];
        t.identifier = st.ident;
        t.x = x; t.y = y;
        t.inRange = down; t.touch = down; t.touchValid = 1;
        t.touchChanged = (down != st.down);
        t.rangeChanged = t.touchChanged;
        t.positionChanged = (x != st.x || y != st.y);
        st.down = down; st.x = x; st.y = y;
    }
    // A finger that was down but is missing from this report has lifted without a lift entry: lift it,
    // otherwise macOS keeps a stuck touch.
    for (uint32_t id = 0; id < 16 && n < 16; id++) {
        Contact &st = ivars->contacts[id];
        if (!st.down || seen[id]) continue;
        IOHIDDigitizerTouchData &t = touches[n++];
        t.identifier = st.ident;
        t.x = st.x; t.y = st.y;
        t.inRange = 0; t.touch = 0; t.touchValid = 1;
        t.touchChanged = 1; t.rangeChanged = 1;
        st.down = false;
    }
    if (n) dispatchDigitizerTouchEvent(timestamp, touches, n);
}
