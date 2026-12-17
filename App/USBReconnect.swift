import Foundation
import IOKit
import IOKit.usb
import IOKit.usb.IOUSBLib

// Software unplug/replug of a USB device (re-enumeration), so a newly installed driver attaches without anyone
// touching a cable. For the Pico bridge this only resets its Mac-facing side: the Xeneon Edge stays powered, so
// its HDMI EDID problem isn't triggered.
enum USBReconnect {
    private static func uuid(_ b: [UInt8]) -> CFUUID {
        CFUUIDGetConstantUUIDWithBytes(nil, b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                                       b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15])
    }
    // kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, kIOUSBDeviceInterfaceID (macros not visible to Swift)
    private static let userClientType = uuid([0x9d,0xc7,0xb7,0x80,0x9e,0xc0,0x11,0xd4,0xa5,0x4f,0x00,0x0a,0x27,0x05,0x28,0x61])
    private static let plugInInterface = uuid([0xC2,0x44,0xE8,0x58,0x10,0x9C,0x11,0xD4,0x91,0xD4,0x00,0x50,0xE4,0xC6,0x42,0x6F])
    private static let deviceInterface = uuid([0x5c,0x81,0x87,0xd0,0x9e,0xf3,0x11,0xd4,0x8b,0x45,0x00,0x0a,0x27,0x05,0x28,0x61])

    // Re-enumerates the Pico bridge if attached, else the Xeneon Edge's touch controller. Returns true on success.
    @discardableResult
    static func touchDevice() -> Bool {
        for (v, p) in [(0xCAFE, 0x4E58), (0x27C0, 0x0859)] where reenumerate(vid: v, pid: p) { return true }
        return false
    }

    static func reenumerate(vid: Int, pid: Int) -> Bool {
        let m = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
        m["idVendor"] = vid; m["idProduct"] = pid
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, m)
        guard svc != 0 else { return false }
        defer { IOObjectRelease(svc) }
        var plug: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        guard IOCreatePlugInInterfaceForService(svc, userClientType, plugInInterface, &plug, &score) == KERN_SUCCESS,
              let plug, let p = plug.pointee else { return false }
        defer { _ = p.pointee.Release(plug) }
        var raw: UnsafeMutableRawPointer?
        _ = p.pointee.QueryInterface(plug, CFUUIDGetUUIDBytes(deviceInterface), &raw)
        guard let raw else { return false }
        let dev = raw.assumingMemoryBound(to: UnsafeMutablePointer<IOUSBDeviceInterface>.self)
        defer { _ = dev.pointee.pointee.Release(dev) }
        let opened = dev.pointee.pointee.USBDeviceOpen(dev) == kIOReturnSuccess
        let ok = dev.pointee.pointee.USBDeviceReEnumerate(dev, 0) == kIOReturnSuccess
        if opened { _ = dev.pointee.pointee.USBDeviceClose(dev) }
        return ok
    }
}
