// Multi-touch demo for the Xeneon Edge. Opens a full-screen window on the Xeneon and draws every finger:
//  - filled dots: fingers as macOS delivers them to apps (AppKit NSTouch, direct touches)
//  - rings: raw fingers straight from the bridge's HID reports (1209:5854, or CAFE:4E58 before v0.2.6; report 0x0D), for comparison
// Quit with Cmd-Q or by clicking the "Quit" label.
import AppKit
import IOKit.hid

let reportID: UInt8 = 0x0D, slots = 10, maxX = 16383.0, maxY = 9599.0

final class TouchView: NSView {
    var appTouches: [ObjectIdentifier: CGPoint] = [:]
    var rawTouches: [Int: CGPoint] = [:]   // contact id -> normalized 0..1 (top-left origin)
    var maxApp = 0, maxRaw = 0

    override var acceptsFirstResponder: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        allowedTouchTypes = [.direct, .indirect]
        wantsRestingTouches = true
    }
    required init?(coder: NSCoder) { fatalError() }

    private func update(_ event: NSEvent) {
        appTouches = [:]
        for t in event.touches(matching: .touching, in: self) {
            appTouches[ObjectIdentifier(t.identity as AnyObject)] =
                t.type == .direct ? t.location(in: self) : CGPoint(x: t.normalizedPosition.x * bounds.width, y: t.normalizedPosition.y * bounds.height)
        }
        maxApp = max(maxApp, appTouches.count)
        needsDisplay = true
    }
    override func touchesBegan(with e: NSEvent) { update(e) }
    override func touchesMoved(with e: NSEvent) { update(e) }
    override func touchesEnded(with e: NSEvent) { update(e) }
    override func touchesCancelled(with e: NSEvent) { update(e) }
    override func magnify(with e: NSEvent) { lastGesture = String(format: "pinch %.3f", e.magnification); needsDisplay = true }
    override func rotate(with e: NSEvent) { lastGesture = String(format: "rotate %.1f°", e.rotation); needsDisplay = true }
    override func scrollWheel(with e: NSEvent) { lastGesture = String(format: "scroll %.0f,%.0f", e.scrollingDeltaX, e.scrollingDeltaY); needsDisplay = true }
    var mousePoint: CGPoint?
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if p.x < 140 && p.y > bounds.height - 60 { NSApp.terminate(nil) }
        mousePoint = p; lastGesture = "mouse down"; needsDisplay = true
    }
    override func mouseDragged(with e: NSEvent) { mousePoint = convert(e.locationInWindow, from: nil); lastGesture = "mouse drag"; needsDisplay = true }
    override func mouseUp(with e: NSEvent) { mousePoint = convert(e.locationInWindow, from: nil); lastGesture = "mouse up"; needsDisplay = true }
    var lastGesture = "-"

    override func draw(_ r: NSRect) {
        NSColor.black.setFill(); bounds.fill()
        let colors: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemBlue, .systemPurple,
                                 .systemOrange, .systemTeal, .systemPink, .systemBrown, .systemMint]
        // raw HID rings
        for (id, n) in rawTouches {
            let p = CGPoint(x: n.x * bounds.width, y: (1 - n.y) * bounds.height)
            let ring = NSBezierPath(ovalIn: NSRect(x: p.x - 55, y: p.y - 55, width: 110, height: 110))
            ring.lineWidth = 6; colors[id % colors.count].setStroke(); ring.stroke()
        }
        // AppKit touches
        for (i, p) in appTouches.values.enumerated() {
            colors[i % colors.count].setFill()
            NSBezierPath(ovalIn: NSRect(x: p.x - 35, y: p.y - 35, width: 70, height: 70)).fill()
        }
        // where macOS puts the click/drag that the touch produced
        if let m = mousePoint {
            let c = NSBezierPath(); c.lineWidth = 5
            c.move(to: CGPoint(x: m.x - 60, y: m.y)); c.line(to: CGPoint(x: m.x + 60, y: m.y))
            c.move(to: CGPoint(x: m.x, y: m.y - 60)); c.line(to: CGPoint(x: m.x, y: m.y + 60))
            NSColor.white.setStroke(); c.stroke()
        }
        let text = "Quit    macOS touches: \(appTouches.count) (max \(maxApp))    raw bridge fingers: \(rawTouches.count) (max \(maxRaw))    last gesture: \(lastGesture)"
        (text as NSString).draw(at: CGPoint(x: 16, y: bounds.height - 40),
                                withAttributes: [.font: NSFont.systemFont(ofSize: 22, weight: .semibold), .foregroundColor: NSColor.white])
    }
}

// Raw HID from the bridge
var view: TouchView!
let hid = IOHIDManagerCreate(kCFAllocatorDefault, 0)
IOHIDManagerSetDeviceMatchingMultiple(hid, [[kIOHIDVendorIDKey: 0x1209, kIOHIDProductIDKey: 0x5854],
                                             [kIOHIDVendorIDKey: 0xCAFE, kIOHIDProductIDKey: 0x4E58]] as CFArray)
IOHIDManagerOpen(hid, 0)
let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
if let devs = IOHIDManagerCopyDevices(hid) as? Set<IOHIDDevice> {
    for d in devs {
        IOHIDDeviceRegisterInputReportCallback(d, buf, 64, { _, _, _, _, rid, r, len in
            guard len >= 1 + slots * 5 + 3, r[0] == reportID else { return }
            let count = min(Int(r[1 + slots * 5 + 2]), slots)
            var now: [Int: CGPoint] = [:]
            for i in 0..<count {
                let c = r + 1 + i * 5
                guard c[0] & 1 == 1 else { continue }
                let x = Double(Int(c[1]) | Int(c[2]) << 8) / maxX, y = Double(Int(c[3]) | Int(c[4]) << 8) / maxY
                now[Int(c[0] >> 4)] = CGPoint(x: x, y: y)
            }
            DispatchQueue.main.async {
                view.rawTouches = now
                view.maxRaw = max(view.maxRaw, now.count)
                view.needsDisplay = true
            }
        }, nil)
    }
}
IOHIDManagerScheduleWithRunLoop(hid, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

// Window on the Xeneon (the 2560x720 screen), full screen
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let screen = NSScreen.screens.first { Int($0.frame.width) == 2560 && Int($0.frame.height) == 720 } ?? NSScreen.main!
let win = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
view = TouchView(frame: NSRect(origin: .zero, size: screen.frame.size))
win.contentView = view
win.level = .floating
win.setFrame(screen.frame, display: true)
win.makeKeyAndOrderFront(nil)
win.makeFirstResponder(view)
let menu = NSMenu(); let item = NSMenuItem(); menu.addItem(item)
let sub = NSMenu(); sub.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"); item.submenu = sub
app.mainMenu = menu
app.activate(ignoringOtherApps: true)
app.run()
