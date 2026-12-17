import AppKit

// Keeps the Dock on the main display.
// With "Displays have separate Spaces" on, macOS moves a bottom Dock to whichever display the pointer rests on the
// bottom edge of. There's no API to pin it. This watches pointer moves and, when the pointer reaches the bottom edge
// of any other display, nudges it a few pixels up, so the Dock never gets summoned there. Mouse-move monitors need no
// permissions. (Touch doesn't move the pointer, so only mouse and trackpad matter here.)
final class DockGuard: ObservableObject {
    static let shared = DockGuard()
    static let defaultsKey = "KeepDockOnMainDisplay"

    @Published var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.defaultsKey); update() }
    }
    @Published private(set) var dockElsewhere = false   // the Dock is currently on another display

    private var monitors: [Any] = []
    private var slowTimer: Timer?
    private var screenObserver: Any?
    private var bands: [NSRect] = []          // bottom edges of the non-main displays, global coordinates
    private var mainTop: CGFloat = 0
    private var dockAtBottom = true

    private init() {
        enabled = UserDefaults.standard.object(forKey: Self.defaultsKey) as? Bool ?? true
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in self?.update() }
        update()
    }

    // Runs only while it can matter: enabled, more than one display, and the Dock at the bottom.
    private func update() {
        let screens = NSScreen.screens
        mainTop = screens.first?.frame.maxY ?? 0
        bands = screens.dropFirst().map { NSRect(x: $0.frame.minX, y: $0.frame.minY - 1, width: $0.frame.width, height: 4) }
        let wanted = enabled && !bands.isEmpty
        if wanted && slowTimer == nil {
            let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.slowCheck() }
            t.tolerance = 1
            RunLoop.main.add(t, forMode: .common)
            slowTimer = t
        } else if !wanted {
            slowTimer?.invalidate(); slowTimer = nil
        }
        slowCheck()
    }

    // Dock position and where the Dock is: these change rarely, so they are checked every few seconds.
    private func slowCheck() {
        let wanted = enabled && !bands.isEmpty
        dockAtBottom = (UserDefaults(suiteName: "com.apple.dock")?.string(forKey: "orientation") ?? "bottom") == "bottom"
        let watch = wanted && dockAtBottom
        if watch && monitors.isEmpty {
            let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            if let g = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { [weak self] _ in self?.check() }) { monitors.append(g) }
            if let l = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { [weak self] e in self?.check(); return e }) { monitors.append(l) }
        } else if !watch && !monitors.isEmpty {
            monitors.forEach(NSEvent.removeMonitor); monitors.removeAll()
        }
        let elsewhere = wanted && Self.dockOnOtherDisplay()
        if dockElsewhere != elsewhere { dockElsewhere = elsewhere }
    }

    private func check() {
        let p = NSEvent.mouseLocation                     // global, bottom-left origin
        guard let band = bands.first(where: { $0.contains(p) }) else { return }
        // CoreGraphics uses a top-left origin measured from the main display's top.
        CGWarpMouseCursorPosition(CGPoint(x: p.x, y: mainTop - (band.minY + 1 + 6)))
        CGAssociateMouseAndMouseCursorPosition(1)       // keep the pointer responsive right after the warp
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
