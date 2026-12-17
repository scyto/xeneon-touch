import AppKit

// Keeps the Dock on the main display.
// With "Displays have separate Spaces" on, macOS moves a bottom Dock to whichever display the pointer rests on the
// bottom edge of. There's no API to pin it. This watches the pointer and, when it reaches the bottom edge of any
// other display, nudges it a few pixels up, so the Dock never gets summoned there. No permissions needed.
final class DockGuard: ObservableObject {
    static let shared = DockGuard()
    static let defaultsKey = "KeepDockOnMainDisplay"

    @Published var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.defaultsKey); enabled ? start() : stop() }
    }
    @Published var dockElsewhere = false   // the Dock is currently on another display

    private var timer: Timer?
    private var checks = 0

    private init() {
        enabled = UserDefaults.standard.object(forKey: Self.defaultsKey) as? Bool ?? true
        if enabled { start() }
    }

    private func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func stop() { timer?.invalidate(); timer = nil; dockElsewhere = false }

    private static var dockAtBottom: Bool {
        (UserDefaults(suiteName: "com.apple.dock")?.string(forKey: "orientation") ?? "bottom") == "bottom"
    }

    private func tick() {
        checks += 1
        if checks % 60 == 0 { dockElsewhere = Self.dockOnOtherDisplay() }   // once a second
        guard Self.dockAtBottom, let mainScreen = NSScreen.screens.first else { return }
        let p = NSEvent.mouseLocation                     // global, bottom-left origin
        for s in NSScreen.screens.dropFirst() {
            let f = s.frame
            guard p.x >= f.minX && p.x < f.maxX && p.y >= f.minY - 1 && p.y < f.minY + 3 else { continue }
            // CoreGraphics uses a top-left origin measured from the main display's top.
            let target = CGPoint(x: p.x, y: mainScreen.frame.maxY - (f.minY + 6))
            CGWarpMouseCursorPosition(target)
            CGAssociateMouseAndMouseCursorPosition(1)   // keep the pointer responsive right after the warp
            return
        }
    }

    // The Dock's own window spans the display the Dock is on.
    static func dockOnOtherDisplay() -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list where (w[kCGWindowOwnerName as String] as? String) == "Dock"
                         && (w[kCGWindowName as String] as? String) == "Dock"
                         && (w[kCGWindowLayer as String] as? Int) == 20 {
            guard let b = w[kCGWindowBounds as String] as? [String: Any],
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary) else { continue }
            return !CGDisplayBounds(CGMainDisplayID()).intersects(r)
        }
        return false
    }
}
