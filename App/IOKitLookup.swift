import Foundation
import IOKit

// Registry lookups shared by the agent, installer, Test Touch and USB reconnect.
enum IOKitLookup {
    static let bridge = (vid: Int(XT_BRIDGE_VID), pid: Int(XT_BRIDGE_PID))
    // Only the bridge's own ID: TinyUSB's test ID (CAFE:4E58, used before v0.2.6) is shared by other hobby devices,
    // and the app must never treat one of those as the bridge (or update it).
    static let bridges = [bridge]
    static func isBridge(vid: Int?, pid: Int?) -> Bool { bridges.contains { $0.vid == vid && $0.pid == pid } }
    static func isBridgeVendor(_ vid: Int?) -> Bool { bridges.contains { $0.vid == vid } }

    // The bridge's USB device (either ID), or 0. The caller releases a non-zero result.
    static func bridgeDevice() -> io_service_t {
        for b in bridges { let s = usbDevice(vid: b.vid, pid: b.pid); if s != 0 { return s } }
        return 0
    }
    static let controller = (vid: Int(XT_CONTROLLER_VID), pid: Int(XT_CONTROLLER_PID))
    static let bridgeBootloader = (vid: 0x2E8A, pid: 0x000F)   // RP2350 UF2 bootloader (Raspberry Pi)

    static func usbMatching(vid: Int, pid: Int) -> NSMutableDictionary {
        let m = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
        m["idVendor"] = vid; m["idProduct"] = pid
        return m
    }

    // The USB device, or 0. The caller releases a non-zero result.
    static func usbDevice(vid: Int, pid: Int) -> io_service_t {
        IOServiceGetMatchingService(kIOMainPortDefault, usbMatching(vid: vid, pid: pid))
    }

    static func isPresent(vid: Int, pid: Int) -> Bool {
        let s = usbDevice(vid: vid, pid: pid)
        if s != 0 { IOObjectRelease(s) }
        return s != 0
    }

    static var bridgePresent: Bool { bridges.contains { isPresent(vid: $0.vid, pid: $0.pid) } }
    // A touch controller is attached, directly or through the bridge.
    static var touchControllerPresent: Bool { bridgePresent || isPresent(vid: controller.vid, pid: controller.pid) }

    static func userClassMatching(_ base: String, _ userClass: String) -> NSMutableDictionary {
        let m = IOServiceMatching(base) as NSMutableDictionary
        m["IOPropertyMatch"] = ["IOUserClass": userClass]
        return m
    }

    // The driver's config service (one per connected touch device), or 0. The caller releases it.
    static var configMatching: NSMutableDictionary { userClassMatching("IOUserService", "XeneonConfig") }
    static func configService() -> io_service_t { IOServiceGetMatchingService(kIOMainPortDefault, configMatching) }

    // Opens the driver's config user client, runs `body`, closes it. kIOReturnNotFound if the driver isn't running.
    static func withConfigConnection(_ body: (io_connect_t) -> kern_return_t) -> kern_return_t {
        let svc = configService()
        guard svc != 0 else { return kIOReturnNotFound }
        defer { IOObjectRelease(svc) }
        var conn: io_connect_t = 0
        let r = IOServiceOpen(svc, mach_task_self_, 0, &conn)
        guard r == kIOReturnSuccess else { return r }
        defer { IOServiceClose(conn) }
        return body(conn)
    }

    static func stringProperty(_ s: io_service_t, _ key: String) -> String? {
        IORegistryEntryCreateCFProperty(s, key as CFString, nil, 0)?.takeRetainedValue() as? String
    }
}
