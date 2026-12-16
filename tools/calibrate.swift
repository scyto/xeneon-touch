// Calibration helper: covers the Xeneon with a window showing 5 targets, and logs
// where macOS delivers each touch (screen points) next to the raw controller report.
import AppKit
import IOKit.hid

let outPath = CommandLine.arguments.dropFirst().first
if let p = outPath { FileManager.default.createFile(atPath: p, contents: nil) }
let out = outPath.flatMap { FileHandle(forWritingAtPath: $0) } ?? FileHandle.standardOutput
func emit(_ s: String) { out.write((s + "\n").data(using: .utf8)!) }
var lastRaw = (0, 0, 0)

let mgr = IOHIDManagerCreate(kCFAllocatorDefault, 0)
IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: 0x27c0, kIOHIDProductIDKey: 0x0859] as CFDictionary)
IOHIDManagerRegisterInputReportCallback(mgr, { _, _, _, _, id, r, len in
  guard id == 7, len >= 6 else { return }
  let b = (Int(r[1]), Int(r[2]) | Int(r[3]) << 8, Int(r[4]) | Int(r[5]) << 8)
  if b.0 != lastRaw.0 { emit("raw \(b.0 == 1 ? "down" : "up") x=\(b.1) y=\(b.2)") }
  lastRaw = b
}, nil)
IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
emit("hid open: \(IOHIDManagerOpen(mgr, 0))")

final class View: NSView {
  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
  override func draw(_ r: NSRect) {
    NSColor.black.setFill(); bounds.fill()
    NSColor.systemRed.setFill()
    let m: CGFloat = 40
    for p in [CGPoint(x: m, y: bounds.maxY - m), CGPoint(x: bounds.maxX - m, y: bounds.maxY - m),
              CGPoint(x: m, y: m), CGPoint(x: bounds.maxX - m, y: m), CGPoint(x: bounds.midX, y: bounds.midY)] {
      NSBezierPath(ovalIn: NSRect(x: p.x - 15, y: p.y - 15, width: 30, height: 30)).fill()
    }
    ("Tap each red dot once: top-left, top-right, bottom-left, bottom-right, centre. Press Esc to quit." as NSString)
      .draw(at: NSPoint(x: 120, y: bounds.midY + 60), withAttributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 22)])
  }
  func log(_ kind: String, _ e: NSEvent) {
    let p = window!.convertPoint(toScreen: e.locationInWindow)
    let local = convert(e.locationInWindow, from: nil)
    emit("event \(kind) type=\(e.type.rawValue) subtype=\(e.subtype.rawValue) local=\(Int(local.x)),\(Int(bounds.height - local.y)) of \(Int(bounds.width))x\(Int(bounds.height)) screen=\(Int(p.x)),\(Int(p.y)) raw=\(lastRaw.1),\(lastRaw.2)")
  }
  override func mouseDown(with e: NSEvent) { log("down", e) }
  override func mouseUp(with e: NSEvent) { log("up", e) }
  override func keyDown(with e: NSEvent) { if e.keyCode == 53 { NSApp.terminate(nil) } }
  override func touchesBegan(with e: NSEvent) { emit("touchesBegan \(e.allTouches())") }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let screen = NSScreen.screens.first { $0.localizedName.contains("XENEON") } ?? NSScreen.screens.last!
emit("screen \(screen.localizedName) frame=\(screen.frame)")
let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
w.level = .screenSaver
let v = View(frame: NSRect(origin: .zero, size: screen.frame.size))
v.allowedTouchTypes = [.direct, .indirect]
w.contentView = v
w.setFrame(screen.frame, display: true)
w.makeKeyAndOrderFront(nil)
w.makeFirstResponder(v)
app.activate()
app.run()
