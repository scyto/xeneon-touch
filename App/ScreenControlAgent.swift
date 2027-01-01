import AppKit
import IOKit.hid
import os

private let log = Logger(subsystem: "com.alexbal.XeneonTouch", category: "controls")

// Reads and changes the Xeneon Edge's picture settings, and turns the picture when the Xeneon Edge is turned. Talks to its
// control device, or the bridge's copy of it. Everything runs on the main thread except the USB writes, which can block.
final class ScreenControlAgent: ObservableObject {
    static let shared = ScreenControlAgent()

    @Published private(set) var values: [ScreenSetting: Int] = [:]
    @Published private(set) var ready = false      // the values are what the Xeneon Edge has
    @Published private(set) var status = ""
    @Published var autoRotate = UserDefaults.standard.bool(forKey: "AutoRotate") {
        didSet {
            UserDefaults.standard.set(autoRotate, forKey: "AutoRotate")
            log.notice("auto rotation \(self.autoRotate ? "on" : "off", privacy: .public)")
            turnedTo = nil
            refresh()
        }
    }

    private var manager: IOHIDManager?
    private var devices: [IOHIDDevice] = []
    private var device: IOHIDDevice?
    private var queue = ControlQueue()
    private var timeout: DispatchWorkItem?
    private var windowOpen = false
    private var position: Int?
    private var turnedTo: Int?     // the position the picture was last turned to
    private let usb = DispatchQueue(label: "ScreenControlAgent.usb")
    private static let gap = 0.05  // between requests: as fast as iCUE sends them

    // MARK: - For the window

    func windowOpened() {
        windowOpen = true
        start()
        readSettings()
    }

    func windowClosed() { windowOpen = false }

    func set(_ s: ScreenSetting, _ value: Int) {
        guard ready else { return }
        values[s] = s.clamp(value)
        send(.write(s, value))
    }

    // One setting at a time, not iCUE's reset: that interrupts the picture and can bring the placeholder EDID back.
    func restoreDefaults() {
        log.notice("restore defaults")
        for s in ScreenSetting.allCases { set(s, s.defaultValue) }
    }

    // MARK: - Device

    private func start() {
        guard manager == nil else { return }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, 0)
        let ids = [(Int(XT_CORSAIR_VID), Int(XT_CORSAIR_PID)), IOKitLookup.bridge]
        IOHIDManagerSetDeviceMatchingMultiple(m, ids.map { vid, pid in
            [kIOHIDVendorIDKey: vid, kIOHIDProductIDKey: pid,
             kIOHIDDeviceUsagePageKey: Int(XT_CTL_USAGE_PAGE), kIOHIDDeviceUsageKey: Int(XT_CTL_USAGE)]
        } as CFArray)
        let me = Unmanaged.passUnretained(self).toOpaque()   // shared instance: never freed
        IOHIDManagerRegisterDeviceMatchingCallback(m, { ctx, _, _, d in
            let me = Unmanaged<ScreenControlAgent>.fromOpaque(ctx!).takeUnretainedValue()
            if !me.devices.contains(d) { me.devices.append(d) }
            me.choose()
        }, me)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { ctx, _, _, d in
            let me = Unmanaged<ScreenControlAgent>.fromOpaque(ctx!).takeUnretainedValue()
            me.devices.removeAll { $0 == d }
            me.choose()
        }, me)
        IOHIDManagerRegisterInputReportCallback(m, { ctx, _, _, _, _, r, len in
            guard let report = ControlReport(Array(UnsafeBufferPointer(start: r, count: len))) else { return }
            Unmanaged<ScreenControlAgent>.fromOpaque(ctx!).takeUnretainedValue().received(report)
        }, me)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let r = IOHIDManagerOpen(m, 0)
        if r != kIOReturnSuccess { log.error("open failed \(r, privacy: .public)") }
        manager = m
    }

    // The Xeneon Edge's own device if it's there, else the bridge's.
    private func choose() {
        let corsair = devices.first { (IOHIDDeviceGetProperty($0, kIOHIDVendorIDKey as CFString) as? Int) == Int(XT_CORSAIR_VID) }
        let new = corsair ?? devices.first
        guard new != device else { return }
        device = new
        log.notice("\(new == nil ? "disconnected" : corsair != nil ? "connected" : "connected through the bridge", privacy: .public)")
        timeout?.cancel()
        queue.clear()
        position = nil
        readSettings()
        refresh()
    }

    private func readSettings() {
        ready = false
        guard device != nil else {
            status = IOKitLookup.bridgePresent ? "The bridge needs newer firmware for this. Update it in Settings."
                                               : "The Xeneon Edge's USB cable isn't connected."
            return
        }
        guard windowOpen else { return }
        status = "Reading the settings…"
        send(.readSettings)
    }

    // MARK: - Requests

    private func send(_ r: ControlRequest) {
        queue.add(r)
        sendNext()
    }

    private func sendNext() {
        guard let device, let request = queue.next() else { return }
        let failed = DispatchWorkItem { [weak self] in self?.failed(request) }
        timeout = failed
        DispatchQueue.main.asyncAfter(deadline: .now() + request.limit, execute: failed)
        usb.async {
            let bytes = request.bytes
            let r = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(bytes[0]), bytes, bytes.count)
            if r != kIOReturnSuccess { log.error("sending \(String(describing: request), privacy: .public) failed \(r, privacy: .public)") }
        }
    }

    private func received(_ report: ControlReport) {
        if case let .position(p) = report {
            if p != position { log.notice("position \(p, privacy: .public)") }
            position = p
            followPosition()
        }
        guard let current = queue.current, current.isAnswered(by: report) else { return }
        // A slider sends many values: only the one it stops at.
        if case .write = current, !queue.hasWrites { log.notice("\(String(describing: current), privacy: .public) confirmed") }
        if case let .settings(v) = report {
            log.notice("read \(ScreenSetting.allCases.map { "\($0.name) \(v[$0] ?? -1)" }.joined(separator: ", "), privacy: .public)")
            values = v.reduce(into: [:]) { $0[$1.key] = $1.key.clamp($1.value) }
            ready = true
            status = ""
        }
        timeout?.cancel()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.gap) { [weak self] in
            guard let self, self.queue.current == current else { return }
            self.queue.finish()
            self.sendNext()
        }
    }

    private func failed(_ request: ControlRequest) {
        guard queue.current == request else { return }
        log.error("no answer to \(String(describing: request), privacy: .public)")
        queue.finish()
        if request != .readPosition {
            // Read the settings again, so the sliders show what the Xeneon Edge has.
            queue.clear()
            ready = false
            status = "The Xeneon Edge isn't answering. Trying again…"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.windowOpen, self.device != nil, !self.ready else { return }
                self.send(.readSettings)
            }
        }
        sendNext()
    }

    // MARK: - Auto rotation

    // Called when displays or USB devices change, and once a minute. The Xeneon Edge reports a turn by itself; asking again
    // covers a report that got lost.
    func refresh() {
        guard autoRotate, DisplayRotation.available else { return }
        start()
        if device != nil { send(.readPosition) }
        followPosition()
    }

    // Only when the position changes, so a rotation picked in System Settings stays.
    private func followPosition() {
        guard autoRotate, let position, position != turnedTo,
              let display = XeneonAgent.onlineDisplays().first(where: XeneonAgent.isXeneon) else { return }
        turnedTo = position
        guard Int(CGDisplayRotation(display)) != position * 90 else { return }
        let ok = DisplayRotation.set(display, degrees: position * 90)
        log.notice("turning the picture to \(position * 90, privacy: .public) degrees: \(ok ? "asked" : "failed", privacy: .public)")
    }
}

// macOS has no public call to turn a display. This is the framework System Settings uses; it's private, so check everything
// before using it, and leave auto rotation out where something is missing.
enum DisplayRotation {
    private static let displayWithID = NSSelectorFromString("displayWithID:"), setOrientation = NSSelectorFromString("setOrientation:")
    private static let canChange = NSSelectorFromString("canChangeOrientation")

    private static let managerClass: NSObject.Type? = {
        guard dlopen("/System/Library/PrivateFrameworks/MonitorPanel.framework/MonitorPanel", RTLD_NOW) != nil,
              let manager = NSClassFromString("MPDisplayMgr") as? NSObject.Type, let display: AnyClass = NSClassFromString("MPDisplay"),
              class_respondsToSelector(manager, displayWithID), class_respondsToSelector(display, setOrientation),
              class_respondsToSelector(display, canChange) else { return nil }
        return manager
    }()
    private static var manager: NSObject?   // kept while the change runs

    static var available: Bool { managerClass != nil }

    static func set(_ id: CGDirectDisplayID, degrees: Int) -> Bool {
        guard let m = managerClass?.init() else { return false }
        manager = m
        typealias Find = @convention(c) (AnyObject, Selector, Int32) -> Unmanaged<AnyObject>?
        typealias Can = @convention(c) (AnyObject, Selector) -> Bool
        typealias Turn = @convention(c) (AnyObject, Selector, Int32) -> Void
        guard let find = m.method(for: displayWithID),
              let d = unsafeBitCast(find, to: Find.self)(m, displayWithID, Int32(bitPattern: id))?.takeUnretainedValue() as? NSObject,
              let can = d.method(for: canChange), unsafeBitCast(can, to: Can.self)(d, canChange),
              let turn = d.method(for: setOrientation) else { return false }
        unsafeBitCast(turn, to: Turn.self)(d, setOrientation, Int32(degrees))
        return true
    }
}
