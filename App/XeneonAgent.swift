import AppKit
import CoreGraphics
import ColorSync
import IOKit
import os
import ServiceManagement

// Keeps the driver configured for whichever Xeneon Edge is connected:
//  - tells the driver the Xeneon Edge's display UUID (WindowServer needs it to route touch to that screen)
//  - tells the driver how to scale touch (macOS maps touch onto the display's *native* mode, which is
//    1920x1080 over USB-C without the display fix, 2560x720 over HDMI or with the fix)
//  - recovers the Xeneon Edge when its HDMI input comes up with a placeholder EDID after a power cycle
//  - publishes the state the menu and settings window show
final class XeneonAgent: ObservableObject {
    @Published private(set) var connection: ConnectionState = .searching
    @Published private(set) var touch: TouchMode = .unknown
    @Published private(set) var recovery: RecoveryState = .idle
    @Published private(set) var health: Health = .off
    @Published private(set) var featureFlagOn = TouchFeatureFlag.enabled
    @Published private(set) var runningDriver: String?
    @Published private(set) var bridgeFirmware: BridgeFirmware?
    @Published private(set) var startAtLogin = SMAppService.mainApp.status == .enabled
    @Published private(set) var loginItemError = ""

    private var started = false
    private var timer: Timer?
    private var notifyPort: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var pendingRefresh: DispatchWorkItem?
    private var configured = false
    private var recovering = false
    private var lastRecovery = Date.distantPast
    private let recoveryQueue = DispatchQueue(label: "XeneonAgent.recovery")

    // What the driver was last told, so it is only told again when something changes.
    private struct SentConfig: Equatable { let service: UInt64; let uuid: String; let sx: UInt64; let sy: UInt64 }
    private var lastSent: SentConfig?
    private var reconnectedFor: String?
    private var nativeModes: [CGDirectDisplayID: (w: Int, h: Int)] = [:]
    // Registry path of the display connection the Xeneon Edge was last seen on, so recovery only switches the input
    // of that display (other monitors and capture devices also use the placeholder EDID).
    private var xeneonAVPath: String?
    private var xeneonAVPathStale = true   // re-read after display changes while the Xeneon Edge is present

    private func set<T: Equatable>(_ kp: ReferenceWritableKeyPath<XeneonAgent, T>, _ v: T) {
        if self[keyPath: kp] != v { self[keyPath: kp] = v }
    }

    func start() {
        guard !started else { return }
        started = true
        // Safety net; displays, the driver and USB devices all notify us when they change.
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.refresh() }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        timer = t

        CGDisplayRegisterReconfigurationCallback({ _, flags, ctx in
            guard !flags.contains(.beginConfigurationFlag), let ctx else { return }
            let agent = Unmanaged<XeneonAgent>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async {
                agent.nativeModes.removeAll()
                agent.xeneonAVPathStale = true
                agent.scheduleRefresh(after: 1)   // one refresh per burst of callbacks
            }
        }, Unmanaged.passUnretained(self).toOpaque())

        notifyPort = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(notifyPort, .main)
        let watched: [NSMutableDictionary] = [
            IOKitLookup.configMatching,
            IOKitLookup.userClassMatching("IOHIDEventService", "XeneonTouch"),
            IOKitLookup.userClassMatching("IOHIDEventService", "XeneonTouchMT"),
            IOKitLookup.usbMatching(vid: IOKitLookup.bridge.vid, pid: IOKitLookup.bridge.pid),
            IOKitLookup.usbMatching(vid: IOKitLookup.controller.vid, pid: IOKitLookup.controller.pid),
            IOKitLookup.usbMatching(vid: IOKitLookup.bridgeBootloader.vid, pid: IOKitLookup.bridgeBootloader.pid),
        ]
        // A terminated notification arrives when termination starts, while the service is still in the registry, so
        // look again a little later.
        let matched: IOServiceMatchingCallback = { ctx, it in
            while case let s = IOIteratorNext(it), s != 0 { IOObjectRelease(s) }
            guard let ctx else { return }
            Unmanaged<XeneonAgent>.fromOpaque(ctx).takeUnretainedValue().scheduleRefresh(after: 0.5)
        }
        let terminated: IOServiceMatchingCallback = { ctx, it in
            while case let s = IOIteratorNext(it), s != 0 { IOObjectRelease(s) }
            guard let ctx else { return }
            Unmanaged<XeneonAgent>.fromOpaque(ctx).takeUnretainedValue().scheduleRefresh(after: 2.5)
        }
        for match in watched {
            for type in [kIOMatchedNotification, kIOTerminatedNotification] {
                var it: io_iterator_t = 0
                IOServiceAddMatchingNotification(notifyPort, type, match.copy() as! NSDictionary,
                                                 type == kIOMatchedNotification ? matched : terminated,
                                                 Unmanaged.passUnretained(self).toOpaque(), &it)
                while case let s = IOIteratorNext(it), s != 0 { IOObjectRelease(s) }   // arms the notification
                iterators.append(it)
            }
        }
        refresh()
    }

    func scheduleRefresh(after delay: Double) {
        pendingRefresh?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.refresh() }
        pendingRefresh = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    func setStartAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            set(\.loginItemError, "")
        } catch { set(\.loginItemError, "Login item: \(error.localizedDescription)") }
        set(\.startAtLogin, SMAppService.mainApp.status == .enabled)
    }

    func refreshFeatureFlag() { set(\.featureFlagOn, TouchFeatureFlag.enabled) }

    // MARK: - Displays

    struct DisplayInfo { let id: CGDirectDisplayID; let uuid: String; let nativeW: Int; let nativeH: Int }

    static func onlineDisplays() -> [CGDirectDisplayID] {
        var n: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)   // far more displays than a Mac drives
        CGGetOnlineDisplayList(16, &ids, &n)
        return Array(ids.prefix(Int(n)))
    }

    static func isXeneon(_ d: CGDirectDisplayID) -> Bool {
        CGDisplayVendorNumber(d) == UInt32(XT_DISPLAY_VENDOR) && CGDisplayModelNumber(d) == UInt32(XT_DISPLAY_PRODUCT)
    }

    static func isPlaceholder(_ d: CGDirectDisplayID) -> Bool {
        CGDisplayVendorNumber(d) == UInt32(XT_PLACEHOLDER_VENDOR) && CGDisplayModelNumber(d) == UInt32(XT_PLACEHOLDER_PRODUCT)
    }

    static func placeholderPresent() -> Bool { onlineDisplays().contains(where: isPlaceholder) }

    private static let kDisplayModeNativeFlag: UInt32 = 0x0200_0000

    // Largest mode macOS flags as native. Copying every mode is the costliest call here, so it is cached per display
    // until the display configuration changes.
    private func nativeMode(_ d: CGDirectDisplayID) -> (w: Int, h: Int) {
        if let m = nativeModes[d] { return m }
        var best = (w: 0, h: 0)
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        for m in (CGDisplayCopyAllDisplayModes(d, opts) as? [CGDisplayMode]) ?? [] where m.ioFlags & Self.kDisplayModeNativeFlag != 0 {
            if m.pixelWidth * m.pixelHeight > best.w * best.h { best = (m.pixelWidth, m.pixelHeight) }
        }
        nativeModes[d] = best
        return best
    }

    private func xeneon(in displays: [CGDirectDisplayID]) -> DisplayInfo? {
        for d in displays where Self.isXeneon(d) {
            guard let cf = CGDisplayCreateUUIDFromDisplayID(d)?.takeRetainedValue(),
                  let uuid = CFUUIDCreateString(nil, cf) as String? else { continue }
            let n = nativeMode(d)
            return DisplayInfo(id: d, uuid: uuid, nativeW: n.w, nativeH: n.h)
        }
        return nil
    }

    // MARK: - Driver

    // Which touch services are registered with macOS (they carry displayUUID once registered).
    static func touchSummary() -> TouchMode {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDEventService"), &it) == KERN_SUCCESS else { return .unknown }
        defer { IOObjectRelease(it) }
        var bridge = false, direct = false, waiting = false
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            let cls = IOKitLookup.stringProperty(s, "IOUserClass")
            guard cls == "XeneonTouchMT" || cls == "XeneonTouch" else { continue }
            // The HID event system keeps the driver's properties in HIDEventServiceProperties.
            let props = IORegistryEntryCreateCFProperty(s, "HIDEventServiceProperties" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any]
            let hasUUID = props?["displayUUID"] != nil || IORegistryEntryCreateCFProperty(s, "displayUUID" as CFString, nil, 0) != nil
            // VendorID lives on the HID interface above the service: search the parents.
            let opts = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
            let vid = IORegistryEntrySearchCFProperty(s, kIOServicePlane, "VendorID" as CFString, nil, opts) as? Int
            let pid = IORegistryEntrySearchCFProperty(s, kIOServicePlane, "ProductID" as CFString, nil, opts) as? Int
            if !hasUUID { waiting = true } else if IOKitLookup.isBridge(vid: vid, pid: pid) { bridge = true } else if cls == "XeneonTouch" { direct = true }
        }
        if IOKitLookup.isPresent(vid: IOKitLookup.bridgeBootloader.vid, pid: IOKitLookup.bridgeBootloader.pid) { return .bridgeUpdating }
        if bridge { return .multiTouch }
        if direct { return .singleTouch }
        if waiting { return .waitingForDisplay }
        return .none
    }

    func refresh() {
        pendingRefresh?.cancel()
        let displays = Self.onlineDisplays()
        let placeholder = displays.contains(where: Self.isPlaceholder)
        let controller = IOKitLookup.touchControllerPresent
        let x = xeneon(in: displays)

        set(\.touch, Self.touchSummary())
        set(\.featureFlagOn, TouchFeatureFlag.enabled)
        set(\.runningDriver, Versions.runningDriver())
        set(\.bridgeFirmware, Versions.bridgeFirmware())
        if placeholder && controller { recoverPlaceholder() }

        if let x {
            // The Xeneon Edge is back with its real EDID: drop a stale failure.
            if case .failed = recovery, !recovering { set(\.recovery, .idle) }
            if xeneonAVPathStale, let path = DDC.services(vendor: UInt32(XT_DISPLAY_VENDOR), product: UInt32(XT_DISPLAY_PRODUCT)).first?.path {
                xeneonAVPath = path
                xeneonAVPathStale = false
            }
            configure(x)
        } else {
            configured = false
            set(\.connection, placeholder ? .placeholder : .notConnected)
        }
        ScreenControlAgent.shared.refresh()
        set(\.health, overallHealth(recovery: recovery, xeneonPresent: x != nil, placeholder: placeholder,
                                    configured: configured, touch: touch))
    }

    // Sends the display UUID and touch scale to the driver, once per change.
    private func configure(_ x: DisplayInfo) {
        let svc = IOKitLookup.configService()
        guard svc != 0 else { configured = false; lastSent = nil; set(\.connection, .driverNotRunning); return }
        defer { IOObjectRelease(svc) }
        var entryID: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(svc, &entryID)
        let (sx, sy) = TouchScale.permille(nativeW: x.nativeW, nativeH: x.nativeH)
        let want = SentConfig(service: entryID, uuid: x.uuid, sx: sx, sy: sy)
        let connected = ConnectionState.connected(nativeW: x.nativeW, nativeH: x.nativeH, scaleX: sx, scaleY: sy,
                                                  display: String(x.uuid.prefix(8)))
        if want == lastSent { configured = true; set(\.connection, connected); return }

        var conn: io_connect_t = 0
        var r = IOServiceOpen(svc, mach_task_self_, 0, &conn)
        var stale: UInt64 = 0
        if r == kIOReturnSuccess {
            let bytes = Array(x.uuid.utf8)
            var outCount: UInt32 = 1
            r = IOConnectCallMethod(conn, UInt32(XT_SELECTOR_SET_UUID), nil, 0, bytes, bytes.count, &stale, &outCount, nil, nil)
            if r == kIOReturnSuccess {
                var scalars = [sx, sy]
                r = IOConnectCallScalarMethod(conn, UInt32(XT_SELECTOR_SET_SCALE), &scalars, 2, nil, nil)
            }
            IOServiceClose(conn)
        }
        guard r == kIOReturnSuccess else { configured = false; lastSent = nil; set(\.connection, .configFailed(r)); return }
        lastSent = want
        configured = true
        set(\.connection, connected)
        // A touch service registered for an earlier display UUID keeps it until the device reconnects.
        if stale != 0 && reconnectedFor != x.uuid {
            reconnectedFor = x.uuid
            USBReconnect.touchDevice()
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
        set(\.recovery, .recovering(attempt: 0))
        let knownPath = xeneonAVPath
        recoveryQueue.async {
            // Give the Xeneon Edge time to finish starting after a power cycle before poking it: it ignores the input
            // reset until then. Measured on Windows: tries 7-15 s after the screen appeared failed, from about 20 s on
            // they worked. Retry a few times.
            Thread.sleep(forTimeInterval: 20)
            var attempts = 0
            let vendor = UInt32(XT_PLACEHOLDER_VENDOR), product = UInt32(XT_PLACEHOLDER_PRODUCT)
            while attempts < 3 && Self.placeholderPresent() {
                attempts += 1
                // The connection the Xeneon Edge was on; failing that, the only placeholder display. Never guess
                // between several.
                let found = DDC.services(vendor: vendor, product: product)
                guard let av = (found.first { $0.path == knownPath } ?? (found.count == 1 ? found.first : nil))?.av else { break }
                let n = attempts
                DispatchQueue.main.async { self.set(\.recovery, .recovering(attempt: n)) }
                // The Xeneon Edge ignores input changes while in standby, and it drops into standby a few seconds
                // after losing signal (for example on the USB-C input, which carries no video in the two-cable
                // setup). So wake it (VCP D6 = on) just before each input change. Without that, an attempt can leave
                // it stuck on USB-C, and every later attempt fails.
                DDC.write(av, vcp: 0xD6, value: 0x01)   // power: on
                Thread.sleep(forTimeInterval: 0.3)
                DDC.write(av, vcp: 0x60, value: 0x0F)   // input: DisplayPort / USB-C
                Thread.sleep(forTimeInterval: 5)
                DDC.write(av, vcp: 0xD6, value: 0x01)
                Thread.sleep(forTimeInterval: 0.3)
                DDC.write(av, vcp: 0x60, value: 0x11)   // input: HDMI 1
                // The Xeneon Edge acts on the switch ~10 s later and re-appears with its real EDID; leave it alone.
                for _ in 0..<25 where Self.placeholderPresent() { Thread.sleep(forTimeInterval: 1) }
            }
            let failed = Self.placeholderPresent()
            DispatchQueue.main.async {
                self.recovering = false
                self.set(\.recovery, failed ? .failed(attempts: attempts) : .recovered(at: Date()))
                self.refresh()
            }
        }
    }
}

// MARK: - DDC/CI over IOAVService (Apple silicon)

@_silgen_name("IOAVServiceCreateWithService")
private func IOAVServiceCreateWithService(_ allocator: CFAllocator?, _ service: io_service_t) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOAVServiceWriteI2C")
private func IOAVServiceWriteI2C(_ service: CFTypeRef, _ chip: UInt32, _ offset: UInt32, _ buf: UnsafePointer<UInt8>, _ len: UInt32) -> IOReturn

enum DDC {
    // External displays' AV services for the display with the given vendor/product codes, with their registry paths.
    // The display is identified from the registry (its framebuffer's IOMFBUUID starts with the EDID vendor and product
    // codes), so only the matching display's AV service is ever opened, never another monitor's.
    static func services(vendor: UInt32, product: UInt32) -> [(av: CFTypeRef, path: String)] {
        let want = displayIDPrefix(vendor: vendor, product: product)
        let ids = framebufferIDs()
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceNameMatching("DCPAVServiceProxy"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [(CFTypeRef, String)] = []
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            guard IOKitLookup.stringProperty(s, "Location") == "External",
                  let ctl = controllerName(s), ids[ctl]?.uppercased().hasPrefix(want) == true,
                  let av = IOAVServiceCreateWithService(nil, s)?.takeRetainedValue() else { continue }
            var path = [CChar](repeating: 0, count: 512)
            IORegistryEntryGetPath(s, kIOServicePlane, &path)
            out.append((av, String(cString: path)))
        }
        if out.isEmpty && !loggedNoMatch.contains(want) {
            loggedNoMatch.insert(want)
            os_log("No display connection matched IOMFBUUID prefix %{public}@ (controllers seen: %{public}@)",
                   want, ids.map { "\($0.key)=\($0.value.prefix(8))" }.sorted().joined(separator: ", "))
        }
        return out
    }
    private static var loggedNoMatch: Set<String> = []

    // The display controller ("dispext2") an AV service belongs to: its parent is named like "dispext2:dcpav-service-epic:0".
    private static func controllerName(_ s: io_service_t) -> String? {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(s, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(parent) }
        var n = [CChar](repeating: 0, count: 128)
        IORegistryEntryGetName(parent, &n)
        return XeneonTouch.controllerName(fromServiceParent: String(cString: n))
    }

    // Display controller name -> IOMFBUUID of the display on it, from each framebuffer's registry path ("…/dispext2@…/…").
    private static func framebufferIDs() -> [String: String] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebufferShim"), &it) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(it) }
        var out: [String: String] = [:]
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            guard let uuid = IOKitLookup.stringProperty(s, "IOMFBUUID") else { continue }
            var path = [CChar](repeating: 0, count: 512)
            IORegistryEntryGetPath(s, kIOServicePlane, &path)
            if let ctl = XeneonTouch.controllerName(fromRegistryPath: String(cString: path)) { out[ctl] = uuid }
        }
        return out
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
