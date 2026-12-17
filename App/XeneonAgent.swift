import AppKit
import CoreGraphics
import ColorSync
import IOKit
import ServiceManagement

// Keeps the driver configured for whichever Xeneon Edge is connected:
//  - tells the driver the Xeneon Edge's display UUID (WindowServer needs it to route touch to that screen)
//  - tells the driver how to scale touch (macOS maps touch onto the display's *native* mode, which is
//    1920x1080 over USB-C without the display fix, 2560x720 over HDMI or with the fix)
//  - recovers the Xeneon Edge when its HDMI input comes up with a placeholder EDID after a power cycle
final class XeneonAgent: ObservableObject {
    @Published var status = "Looking for the Xeneon Edge…"
    @Published var recoveryStatus = ""
    @Published var touch = ""
    enum Health { case ok, attention, off }
    @Published var health: Health = .off
    private var started = false
    private var timer: Timer?
    @Published var startAtLogin = SMAppService.mainApp.status == .enabled

    static let xeneonVendor: UInt32 = 0x0E58, xeneonProduct: UInt32 = 0xED00
    static let placeholderVendor: UInt32 = 0x4F2E, placeholderProduct: UInt32 = 0x3000   // "SYN" / "Non-PnP"
    static let panelW = 2560.0, panelH = 720.0

    private var notifyPort: IONotificationPortRef?
    private var configIterator: io_iterator_t = 0
    private var recovering = false
    private var lastRecovery = Date.distantPast

    func start() {
        guard !started else { return }
        started = true
        // Touch services come and go (replug, sleep) without a notification we listen for; poll lightly.
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refresh() }
        CGDisplayRegisterReconfigurationCallback({ _, flags, ctx in
            guard !flags.contains(.beginConfigurationFlag), let ctx else { return }
            let agent = Unmanaged<XeneonAgent>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { agent.refresh() }
        }, Unmanaged.passUnretained(self).toOpaque())

        // Re-send the configuration whenever the driver's config service (re)appears.
        notifyPort = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(notifyPort, .main)
        let match = IOServiceMatching("IOUserService") as NSMutableDictionary
        match["IOPropertyMatch"] = ["IOUserClass": "XeneonConfig"]
        IOServiceAddMatchingNotification(notifyPort, kIOMatchedNotification, match, { ctx, it in
            while case let s = IOIteratorNext(it), s != 0 { IOObjectRelease(s) }
            guard let ctx else { return }
            Unmanaged<XeneonAgent>.fromOpaque(ctx).takeUnretainedValue().refresh()
        }, Unmanaged.passUnretained(self).toOpaque(), &configIterator)
        while case let s = IOIteratorNext(configIterator), s != 0 { IOObjectRelease(s) }

        refresh()
    }

    private var configured = false

    private func updateHealth() {
        if recovering || !recoveryStatus.isEmpty && !recoveryStatus.hasPrefix("Recovered") { health = .attention; return }
        guard Self.xeneon() != nil else { health = Self.placeholderPresent() ? .attention : .off; return }
        health = (configured && (touch.hasPrefix("Multi-touch") || touch.hasPrefix("Single touch"))) ? .ok : .attention
    }

    func setStartAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { status = "Login item: \(error.localizedDescription)" }
        startAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: - Displays

    struct DisplayInfo { let id: CGDirectDisplayID; let uuid: String; let nativeW: Int; let nativeH: Int }

    static func onlineDisplays() -> [CGDirectDisplayID] {
        var n: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetOnlineDisplayList(16, &ids, &n)
        return Array(ids.prefix(Int(n)))
    }

    static func xeneon() -> DisplayInfo? {
        for d in onlineDisplays() where CGDisplayVendorNumber(d) == xeneonVendor && CGDisplayModelNumber(d) == xeneonProduct {
            guard let cf = CGDisplayCreateUUIDFromDisplayID(d)?.takeRetainedValue(),
                  let uuid = CFUUIDCreateString(nil, cf) as String? else { continue }
            var nw = 0, nh = 0
            let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
            for m in (CGDisplayCopyAllDisplayModes(d, opts) as? [CGDisplayMode]) ?? [] where m.ioFlags & 0x0200_0000 != 0 {
                if m.pixelWidth * m.pixelHeight > nw * nh { nw = m.pixelWidth; nh = m.pixelHeight }
            }
            return DisplayInfo(id: d, uuid: uuid, nativeW: nw, nativeH: nh)
        }
        return nil
    }

    static func placeholderPresent() -> Bool {
        onlineDisplays().contains { CGDisplayVendorNumber($0) == placeholderVendor && CGDisplayModelNumber($0) == placeholderProduct }
    }

    // A Xeneon Edge touch controller is attached, directly (27C0:0859) or through the Pico bridge (CAFE:4E58).
    static func touchControllerPresent() -> Bool {
        for (v, p) in [(0x27C0, 0x0859), (0xCAFE, 0x4E58)] {
            let m = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
            m["idVendor"] = v; m["idProduct"] = p
            let s = IOServiceGetMatchingService(kIOMainPortDefault, m)
            if s != 0 { IOObjectRelease(s); return true }
        }
        return false
    }

    // MARK: - Driver

    private func withConfigConnection(_ body: (io_connect_t) -> kern_return_t) -> kern_return_t {
        let match = IOServiceMatching("IOUserService") as NSMutableDictionary
        match["IOPropertyMatch"] = ["IOUserClass": "XeneonConfig"]
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, match)
        guard svc != 0 else { return kIOReturnNotFound }
        defer { IOObjectRelease(svc) }
        var conn: io_connect_t = 0
        let r = IOServiceOpen(svc, mach_task_self_, 0, &conn)
        guard r == kIOReturnSuccess else { return r }
        defer { IOServiceClose(conn) }
        return body(conn)
    }

    // Which touch services are registered with macOS (they carry displayUUID once registered).
    static func touchSummary() -> String {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDEventService"), &it) == KERN_SUCCESS else { return "" }
        defer { IOObjectRelease(it) }
        var bridge = false, direct = false, waiting = false
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            let cls = IORegistryEntryCreateCFProperty(s, "IOUserClass" as CFString, nil, 0)?.takeRetainedValue() as? String
            guard cls == "XeneonTouchMT" || cls == "XeneonTouch" else { continue }
            // The HID event system keeps the driver's properties in HIDEventServiceProperties.
            let props = IORegistryEntryCreateCFProperty(s, "HIDEventServiceProperties" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any]
            let hasUUID = props?["displayUUID"] != nil || IORegistryEntryCreateCFProperty(s, "displayUUID" as CFString, nil, 0) != nil
            // VendorID lives on the HID interface above the service: search the parents.
            let vid = IORegistryEntrySearchCFProperty(s, kIOServicePlane, "VendorID" as CFString, nil,
                                                      IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? Int
            if !hasUUID { waiting = true } else if vid == 0xCAFE { bridge = true } else if cls == "XeneonTouch" { direct = true }
        }
        if bridge { return "Multi-touch through the Pico bridge" }
        if direct { return "Single touch over the direct cable" }
        if waiting { return "Driver waiting for the display ID" }
        return "No touch controller connected"
    }

    func refresh() {
        touch = Self.touchSummary()
        if Self.placeholderPresent() && Self.touchControllerPresent() { recoverPlaceholder() }
        defer { updateHealth() }
        guard let x = Self.xeneon() else { status = Self.placeholderPresent() ? "Connected with a placeholder EDID (recovering)." : "Not connected."; return }
        // The Xeneon Edge is back with its real EDID: drop any stale recovery warning.
        if !recovering && recoveryStatus.hasPrefix("Recovery didn't take") { recoveryStatus = "" }

        let r1 = withConfigConnection { conn in
            let bytes = Array(x.uuid.utf8)
            return IOConnectCallStructMethod(conn, 0, bytes, bytes.count, nil, nil)
        }
        var sx: UInt64 = 1000, sy: UInt64 = 1000
        if x.nativeW > 0 && x.nativeH > 0 {
            sx = UInt64((Self.panelW / Double(x.nativeW) * 1000).rounded())
            sy = UInt64((Self.panelH / Double(x.nativeH) * 1000).rounded())
        }
        let r2 = withConfigConnection { conn in
            var scalars = [sx, sy]
            return IOConnectCallScalarMethod(conn, 1, &scalars, 2, nil, nil)
        }
        if r1 == kIOReturnSuccess && r2 == kIOReturnSuccess {
            status = "Connected, \(x.nativeW) × \(x.nativeH) native, touch scale \(sx)/\(sy) (display \(x.uuid.prefix(8)))."
            configured = true
        } else if r1 == kIOReturnNotFound {
            configured = false
            status = "Connected, but the touch driver isn't running."
        } else {
            configured = false
            status = String(format: "Could not configure the driver (0x%x / 0x%x).", r1, r2)
        }
    }

    // MARK: - HDMI placeholder-EDID recovery

    // After losing USB-C power the Xeneon Edge's HDMI input boots with a placeholder EDID ("Non-PnP", 1024x768)
    // until it is re-initialised. Switching its input to USB-C and back over DDC does that: wait ~5 s on the
    // other input, switch back, and the Xeneon Edge re-appears with its real EDID about 10 s later. Don't touch the
    // display during that window.
    func recoverPlaceholder() {
        guard !recovering, Date().timeIntervalSince(lastRecovery) > 60 else { return }
        recovering = true
        lastRecovery = Date()
        recoveryStatus = "Xeneon Edge came up with a placeholder EDID: re-initialising its HDMI input…"
        DispatchQueue.global().async {
            // Give the Xeneon Edge time to finish booting after a power cycle before poking it; an attempt made
            // while it is still starting up doesn't take. Retry a few times.
            Thread.sleep(forTimeInterval: 10)
            var attempts = 0, ok = (false, false)
            while attempts < 3 && Self.placeholderPresent() {
                attempts += 1
                guard let av = DDC.serviceForEDID(vendor: Self.placeholderVendor, product: Self.placeholderProduct) else { break }
                DispatchQueue.main.async { self.recoveryStatus = "Placeholder EDID: re-initialising the Xeneon Edge's HDMI input (attempt \(attempts))…" }
                let a = DDC.write(av, vcp: 0x60, value: 0x0F)   // input: DisplayPort / USB-C
                Thread.sleep(forTimeInterval: 5)
                let b = DDC.write(av, vcp: 0x60, value: 0x11)   // input: HDMI 1
                ok = (a, b)
                // The Xeneon Edge acts on the switch ~10 s later and re-appears with its real EDID; leave it alone.
                for _ in 0..<25 where Self.placeholderPresent() { Thread.sleep(forTimeInterval: 1) }
            }
            DispatchQueue.main.async {
                self.recovering = false
                self.recoveryStatus = Self.placeholderPresent()
                    ? "Recovery didn't take after \(attempts) attempts (DDC \(ok.0)/\(ok.1)). Replug the HDMI cable."
                    : "Recovered the Xeneon Edge's HDMI EDID at \(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short))."
                self.refresh()
            }
        }
    }
}

// MARK: - DDC/CI over IOAVService (Apple silicon)

@_silgen_name("IOAVServiceCreateWithService")
private func IOAVServiceCreateWithService(_ allocator: CFAllocator?, _ service: io_service_t) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOAVServiceCopyEDID")
private func IOAVServiceCopyEDID(_ service: CFTypeRef, _ edid: UnsafeMutablePointer<Unmanaged<CFData>?>) -> IOReturn
@_silgen_name("IOAVServiceWriteI2C")
private func IOAVServiceWriteI2C(_ service: CFTypeRef, _ chip: UInt32, _ offset: UInt32, _ buf: UnsafePointer<UInt8>, _ len: UInt32) -> IOReturn

enum DDC {
    // Finds the external display's AV service whose EDID has the given vendor/product codes.
    static func serviceForEDID(vendor: UInt32, product: UInt32) -> CFTypeRef? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceNameMatching("DCPAVServiceProxy"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            let loc = IORegistryEntryCreateCFProperty(s, "Location" as CFString, nil, 0)?.takeRetainedValue() as? String
            guard loc == "External", let av = IOAVServiceCreateWithService(nil, s)?.takeRetainedValue() else { continue }
            var edid: Unmanaged<CFData>?
            guard IOAVServiceCopyEDID(av, &edid) == kIOReturnSuccess, let data = edid?.takeRetainedValue() as Data?,
                  data.count >= 12 else { continue }
            let v = UInt32(data[8]) << 8 | UInt32(data[9])
            let p = UInt32(data[10]) | UInt32(data[11]) << 8
            if v == vendor && p == product { return av }
        }
        return nil
    }

    // VCP "set feature" packet: 0x51 source, length 0x84, opcode 0x03, VCP code, value hi/lo, checksum.
    @discardableResult
    static func write(_ av: CFTypeRef, vcp: UInt8, value: UInt16) -> Bool {
        var d: [UInt8] = [0x84, 0x03, vcp, UInt8(value >> 8), UInt8(value & 0xFF), 0]
        d[5] = d[0..<5].reduce(0x6E ^ 0x51, ^)
        for _ in 0..<3 {
            if IOAVServiceWriteI2C(av, 0x37, 0x51, d, UInt32(d.count)) == kIOReturnSuccess { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return false
    }
}
