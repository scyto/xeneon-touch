import AppKit
import IOKit.hid

// "Test Touch": a full-screen window on the Xeneon Edge that shows every finger.
//  - Coloured rings: each finger the touch controller reports (raw HID: up to 10 through the Pico bridge,
//    1 over the direct cable). Proves the hardware and bridge.
//  - White crosshair: where macOS turns a tap or drag into a click. Proves the driver maps touch correctly.
//  - Top line: finger count, the most fingers seen at once, and the last gesture macOS recognised.
// Close with the Close button or Esc.
final class TouchTest {
    static let shared = TouchTest()
    private var window: NSWindow?
    private var view: TouchTestView?
    private var hid: IOHIDManager?
    private var rotation = 0.0          // cached; see readRotation()
    private var screenObserver: Any?

    func show() {
        if let window { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let screen = Self.xeneonScreen() ?? NSScreen.main!
        let w = TestWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
        let v = TouchTestView(frame: NSRect(origin: .zero, size: screen.frame.size))
        v.onClose = { [weak self] in self?.close() }
        w.contentView = v
        w.level = .floating
        w.isReleasedWhenClosed = false
        w.setFrame(screen.frame, display: true)
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(v)
        NSApp.activate(ignoringOtherApps: true)
        window = w; view = v
        readRotation()
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in self?.readRotation() }
        startHID()
    }

    // The Xeneon Edge's rotation in Displays. Raw reports are in the panel's own orientation; macOS rotates clicks,
    // so the rings must be rotated the same way to line up. Read when the test opens and when displays change, not per
    // report.
    private func readRotation() {
        guard let id = Self.xeneonScreen()?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { rotation = 0; return }
        rotation = CGDisplayRotation(id)
    }

    // Normalised panel point (top-left origin) to the same point on the screen rotated clockwise by `degrees`.
    static func rotated(_ p: CGPoint, degrees: Double) -> CGPoint {
        switch Int(degrees.rounded()) % 360 {
        case 90: return CGPoint(x: 1 - p.y, y: p.x)
        case 180: return CGPoint(x: 1 - p.x, y: 1 - p.y)
        case 270: return CGPoint(x: p.y, y: 1 - p.x)
        default: return p
        }
    }

    func close() {
        if let hid { IOHIDManagerClose(hid, 0) }
        hid = nil
        window?.orderOut(nil)
        window = nil; view = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
    }

    static func xeneonScreen() -> NSScreen? {
        NSScreen.screens.first { s in
            guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
            return XeneonAgent.isXeneon(id)
        }
    }

    // Raw finger reports: the bridge (report 0x0D, 10 contacts) and the direct cable (mouse-mode report 7, one
    // contact). Registered on the manager, so a device plugged in while the test is open is picked up too.
    private func startHID() {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, 0)
        IOHIDManagerSetDeviceMatchingMultiple(m, [
            [kIOHIDVendorIDKey: IOKitLookup.bridge.vid, kIOHIDProductIDKey: IOKitLookup.bridge.pid],
            [kIOHIDVendorIDKey: IOKitLookup.controller.vid, kIOHIDProductIDKey: IOKitLookup.controller.pid],
        ] as CFArray)
        // Callbacks run on the main run loop.
        IOHIDManagerRegisterInputReportCallback(m, { ctx, _, _, _, _, r, len in
            guard let ctx, let now = TouchTest.fingers(r, len) else { return }
            let me = Unmanaged<TouchTest>.fromOpaque(ctx).takeUnretainedValue()
            let degrees = me.rotation
            me.view?.setRaw(now.mapValues { TouchTest.rotated($0, degrees: degrees) })
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(m, 0)
        hid = m
    }

    // Fingers down in a report, by contact id, normalised with a top-left origin. nil for other reports.
    static func fingers(_ r: UnsafePointer<UInt8>, _ len: Int) -> [Int: CGPoint]? {
        func point(_ c: UnsafePointer<UInt8>) -> CGPoint {
            CGPoint(x: Double(Int(c[0]) | Int(c[1]) << 8) / Double(XT_MAX_X), y: Double(Int(c[2]) | Int(c[3]) << 8) / Double(XT_MAX_Y))
        }
        let slots = Int(XT_CONTACT_SLOTS), size = Int(XT_CONTACT_SIZE), countAt = 1 + slots * size + 2
        if len > countAt && r[0] == UInt8(XT_REPORT_MULTITOUCH) {
            var f: [Int: CGPoint] = [:]
            for i in 0..<min(Int(r[countAt]), slots) {
                let c = r + 1 + i * size
                if c[0] & 1 == 1 { f[Int(c[0] >> 4)] = point(c + 1) }
            }
            return f
        }
        if len >= 6 && r[0] == UInt8(XT_REPORT_MOUSE) { return r[1] & 1 == 1 ? [0: point(r + 2)] : [:] }
        return nil
    }
}

private final class TestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class TouchTestView: NSView {
    var onClose: (() -> Void)?
    private var raw: [Int: CGPoint] = [:]       // contact id -> normalised position, top-left origin
    private var maxFingers = 0
    private var click: CGPoint?
    private var gesture = "none yet"
    private let colors: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemBlue, .systemPurple,
                                     .systemOrange, .systemTeal, .systemPink, .systemBrown, .systemMint]
    private var closeRect: NSRect { NSRect(x: bounds.width - 130, y: bounds.height - 60, width: 110, height: 40) }

    override var acceptsFirstResponder: Bool { true }

    func setRaw(_ r: [Int: CGPoint]) {
        raw = r
        maxFingers = max(maxFingers, r.count)
        needsDisplay = true
    }

    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { onClose?() } }   // Esc
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if closeRect.contains(p) { onClose?(); return }
        click = p; gesture = "tap"; needsDisplay = true
    }
    override func mouseDragged(with e: NSEvent) { click = convert(e.locationInWindow, from: nil); gesture = "drag"; needsDisplay = true }
    override func rightMouseDown(with e: NSEvent) { click = convert(e.locationInWindow, from: nil); gesture = "long press (right click)"; needsDisplay = true }
    override func magnify(with e: NSEvent) { gesture = String(format: "pinch %+.2f", e.magnification); needsDisplay = true }
    override func rotate(with e: NSEvent) { gesture = String(format: "rotate %+.0f°", e.rotation); needsDisplay = true }
    override func scrollWheel(with e: NSEvent) { gesture = String(format: "scroll %.0f, %.0f", e.scrollingDeltaX, e.scrollingDeltaY); needsDisplay = true }
    override func smartMagnify(with e: NSEvent) { gesture = "smart zoom (two-finger double tap)"; needsDisplay = true }

    override func draw(_ r: NSRect) {
        NSColor.black.setFill(); bounds.fill()
        for (id, n) in raw {
            let p = CGPoint(x: n.x * bounds.width, y: (1 - n.y) * bounds.height)
            let ring = NSBezierPath(ovalIn: NSRect(x: p.x - 55, y: p.y - 55, width: 110, height: 110))
            ring.lineWidth = 7
            colors[id % colors.count].setStroke(); ring.stroke()
        }
        if let c = click {
            let x = NSBezierPath(); x.lineWidth = 4
            x.move(to: CGPoint(x: c.x - 40, y: c.y)); x.line(to: CGPoint(x: c.x + 40, y: c.y))
            x.move(to: CGPoint(x: c.x, y: c.y - 40)); x.line(to: CGPoint(x: c.x, y: c.y + 40))
            NSColor.white.setStroke(); x.stroke()
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 22, weight: .semibold), .foregroundColor: NSColor.white]
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.lightGray]
        ("Fingers: \(raw.count)   Most at once: \(maxFingers)   Gesture: \(gesture)" as NSString)
            .draw(at: CGPoint(x: 24, y: bounds.height - 48), withAttributes: attrs)
        ("Rings: fingers the touch controller reports.  Crosshair: where macOS clicks.  Esc or Close to exit." as NSString)
            .draw(at: CGPoint(x: 24, y: bounds.height - 78), withAttributes: small)
        NSColor.darkGray.setFill(); NSBezierPath(roundedRect: closeRect, xRadius: 8, yRadius: 8).fill()
        ("Close" as NSString).draw(at: CGPoint(x: closeRect.minX + 30, y: closeRect.minY + 9), withAttributes: attrs)
    }
}
