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
    private let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)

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
        startHID()
    }

    func close() {
        if let hid { IOHIDManagerClose(hid, 0) }
        hid = nil
        window?.orderOut(nil)
        window = nil; view = nil
    }

    static func xeneonScreen() -> NSScreen? {
        NSScreen.screens.first { s in
            guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
            return CGDisplayVendorNumber(id) == XeneonAgent.xeneonVendor && CGDisplayModelNumber(id) == XeneonAgent.xeneonProduct
        }
    }

    // Raw finger reports: the bridge (CAFE:4E58, report 0x0D, 10 contacts) and the direct cable (27C0:0859,
    // mouse-mode report 0x07, one contact).
    private func startHID() {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, 0)
        IOHIDManagerSetDeviceMatchingMultiple(m, [
            [kIOHIDVendorIDKey: 0xCAFE, kIOHIDProductIDKey: 0x4E58],
            [kIOHIDVendorIDKey: 0x27C0, kIOHIDProductIDKey: 0x0859],
        ] as CFArray)
        IOHIDManagerOpen(m, 0)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        for d in (IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>) ?? [] {
            IOHIDDeviceRegisterInputReportCallback(d, buf, 64, { ctx, _, _, _, _, r, len in
                guard let ctx else { return }
                let me = Unmanaged<TouchTest>.fromOpaque(ctx).takeUnretainedValue()
                var now: [Int: CGPoint]?
                if len >= 54 && r[0] == 0x0D {
                    let count = min(Int(r[53]), 10)
                    var f: [Int: CGPoint] = [:]
                    for i in 0..<count {
                        let c = r + 1 + i * 5
                        guard c[0] & 1 == 1 else { continue }
                        f[Int(c[0] >> 4)] = CGPoint(x: Double(Int(c[1]) | Int(c[2]) << 8) / 16383,
                                                    y: Double(Int(c[3]) | Int(c[4]) << 8) / 9599)
                    }
                    now = f
                } else if len >= 6 && r[0] == 0x07 {
                    now = r[1] & 1 == 1 ? [0: CGPoint(x: Double(Int(r[2]) | Int(r[3]) << 8) / 16383,
                                                      y: Double(Int(r[4]) | Int(r[5]) << 8) / 9599)] : [:]
                }
                guard let now else { return }
                DispatchQueue.main.async { me.view?.setRaw(now) }
            }, ctx)
        }
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        hid = m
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
