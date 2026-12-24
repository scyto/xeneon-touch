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

    // Bringing the Dock back once it has moved (macOS moves it on wake or display changes, not only from the pointer).
    // The only way is what a person does: push the pointer against the main display's bottom edge, where no other
    // display is below. A warp alone doesn't summon the Dock, so this posts mouse events, which needs the "post events"
    // permission (listed under Accessibility).
    static let autoReturnKey = "BringDockBack"
    @Published var autoReturn: Bool {
        didSet {
            UserDefaults.standard.set(autoReturn, forKey: Self.autoReturnKey)
            if autoReturn && !hasPostEventAccess { requestAccess() }
        }
    }
    var hasPostEventAccess: Bool { CGPreflightPostEventAccess() || AXIsProcessTrusted() }

    // macOS doesn't always prompt for the post-events permission, so ask through Accessibility (which also adds the
    // app to that list) and open the Settings page.
    func requestAccess() {
        _ = CGRequestPostEventAccess()
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
    private var lastReturn = Date.distantPast

    private var monitors: [Any] = []
    private var slowTimer: Timer?
    private var screenObserver: Any?
    private var bands: [NSRect] = []          // bottom edges of the non-main displays, global coordinates
    private var mainTop: CGFloat = 0
    private var dockAtBottom = true

    private init() {
        enabled = UserDefaults.standard.object(forKey: Self.defaultsKey) as? Bool ?? true
        autoReturn = UserDefaults.standard.bool(forKey: Self.autoReturnKey)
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
        // Bring it back by itself, but only while nobody is using the mouse, and not more than every 30 s.
        if elsewhere && autoReturn && hasPostEventAccess && Date().timeIntervalSince(lastReturn) > 30
            && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved) > 2 {
            bringBack()
        }
    }

    private func check() {
        let p = NSEvent.mouseLocation                     // global, bottom-left origin
        guard let band = bands.first(where: { $0.contains(p) }) else { return }
        // CoreGraphics uses a top-left origin measured from the main display's top.
        CGWarpMouseCursorPosition(CGPoint(x: p.x, y: mainTop - (band.minY + 1 + 6)))
        CGAssociateMouseAndMouseCursorPosition(1)       // keep the pointer responsive right after the warp
    }

    // Pushes the pointer against the main display's bottom edge where no display is below, as a person would, then
    // puts the pointer back. Returns false without the post-events permission or with no free stretch of edge.
    @discardableResult
    func bringBack() -> Bool {
        lastReturn = Date()
        guard hasPostEventAccess, let main = NSScreen.screens.first else { return false }
        let f = main.frame
        // Parts of the bottom edge with a display directly below.
        let below = NSScreen.screens.dropFirst().filter { abs($0.frame.maxY - f.minY) < 2 }
            .map { max($0.frame.minX, f.minX)...min($0.frame.maxX, f.maxX) }
        var best: ClosedRange<CGFloat>? = nil, x = f.minX
        for r in (below.sorted { $0.lowerBound < $1.lowerBound }) + [f.maxX...f.maxX] {
            if r.lowerBound - x > (best.map { $0.upperBound - $0.lowerBound } ?? 0) { best = x...r.lowerBound }
            x = max(x, r.upperBound)
        }
        guard let free = best, free.upperBound - free.lowerBound > 40 else { return false }
        let mainTop = f.maxY
        func cg(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x, y: mainTop - p.y) }   // CoreGraphics: top-left origin
        let home = cg(NSEvent.mouseLocation)
        let edgeX = (free.lowerBound + free.upperBound) / 2
        let bottomRow = mainTop - f.minY - 1
        let src = CGEventSource(stateID: .hidSystemState)
        func move(_ p: CGPoint, dy: Int64) {
            guard let e = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left) else { return }
            e.setIntegerValueField(.mouseEventDeltaY, value: dy)
            e.post(tap: .cghidEventTap)
            usleep(15_000)
        }
        CGWarpMouseCursorPosition(CGPoint(x: edgeX, y: bottomRow - 60))
        for y in stride(from: bottomRow - 60, through: bottomRow, by: 6) { move(CGPoint(x: edgeX, y: y), dy: 6) }
        for _ in 0..<40 { move(CGPoint(x: edgeX, y: bottomRow), dy: 8) }   // keep pushing, like a hand on the mouse
        usleep(400_000)
        CGWarpMouseCursorPosition(home)
        CGAssociateMouseAndMouseCursorPosition(1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.slowCheck() }
        return true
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
