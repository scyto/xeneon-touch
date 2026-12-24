import AppKit
import IOKit

// Keeps the Dock on the main display, and brings it back when macOS moves it anyway (after sleep, display changes).
// With "Displays have separate Spaces" on, macOS moves a bottom Dock to whichever display the pointer rests on the
// bottom edge of. There's no API to pin it. This watches pointer moves and, when the pointer reaches the bottom edge
// of any other display, nudges it a few pixels up, so the Dock never gets summoned there. Mouse-move monitors need no
// permissions. (Touch doesn't move the pointer, so only mouse and trackpad matter here.)
final class DockGuard: ObservableObject {
    static let shared = DockGuard()
    static let defaultsKey = "KeepDockOnMainDisplay"

    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.defaultsKey)
            update()
            if enabled && Self.dockOnOtherDisplay() { bringBack() }   // act now, not at the next check
        }
    }
    @Published private(set) var dockElsewhere = false   // the Dock is currently on another display

    // Bringing the Dock back once it has moved (macOS moves it on wake or display changes, not only from the pointer).
    // The only way is what a person does: push the pointer against the main display's bottom edge, where no other
    // display is below. The touch driver does the push, so no extra permission is needed. Part of the same setting.
    private var suspendGuard = false   // while bringing the Dock back, don't nudge the pointer away
    private var lastReturn = Date.distantPast

    private var monitors: [Any] = []
    private var slowTimer: Timer?
    private var screenObserver: Any?
    private var wakeObserver: Any?
    private var bands: [NSRect] = []          // bottom edges of the non-main displays, global coordinates
    private var mainTop: CGFloat = 0
    private var dockAtBottom = true

    private init() {
        enabled = UserDefaults.standard.object(forKey: Self.defaultsKey) as? Bool ?? true
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in self?.update() }
        // After the screens wake, macOS often moves the Dock. Check every second for a while instead of waiting for the
        // 5 s timer, so it comes back as soon as the mouse is left alone.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification,
                                                                         object: nil, queue: .main) { [weak self] _ in
            self?.watchClosely()
        }
        // Also as soon as macOS reports the main display back (added, enabled or reconfigured), which can come before
        // or without a wake notification.
        CGDisplayRegisterReconfigurationCallback({ display, flags, ctx in
            guard let ctx, display == CGMainDisplayID(), !flags.contains(.beginConfigurationFlag) else { return }
            let me = Unmanaged<DockGuard>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { me.watchClosely() }
        }, Unmanaged.passUnretained(self).toOpaque())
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
        // Bring it back by itself, not more than every 10 s. Right after the displays come back, act straight away
        // (unless a button is held, so a drag is never broken); otherwise wait until nobody is using the mouse.
        if elsewhere && Date().timeIntervalSince(lastReturn) > 10
            && (closeWatchUntil > Date() ? !Self.buttonHeld : Self.mouseIdle(seconds: 2)) {
            bringBack()
        }
    }

    private func check() {
        if suspendGuard { return }
        let p = NSEvent.mouseLocation                     // global, bottom-left origin
        guard let band = bands.first(where: { $0.contains(p) }) else { return }
        // CoreGraphics uses a top-left origin measured from the main display's top.
        CGWarpMouseCursorPosition(CGPoint(x: p.x, y: mainTop - (band.minY + 1 + 6)))
        CGAssociateMouseAndMouseCursorPosition(1)       // keep the pointer responsive right after the warp
    }

    // Check now, then every second for 45 s: the Dock usually moves while displays are coming back.
    private var closeWatchUntil = Date.distantPast
    private func watchClosely() {
        lastReturn = .distantPast
        let already = closeWatchUntil > Date()
        closeWatchUntil = Date().addingTimeInterval(45)
        guard !already else { return }
        func tick() {
            slowCheck()
            if Date() < closeWatchUntil { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { tick() } }
        }
        tick()
    }

    private static var buttonHeld: Bool {
        [CGMouseButton.left, .right, .center].contains { CGEventSource.buttonState(.combinedSessionState, button: $0) }
    }

    // No pointer movement or drag for `seconds`, and no mouse button held (a drag in progress must never be interrupted).
    private static func mouseIdle(seconds: Double) -> Bool {
        let kinds: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                    .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let quiet = kinds.allSatisfy { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) > seconds }
        return quiet && !buttonHeld
    }

    // Puts the pointer on the main display's bottom edge where no display is below, has the touch driver push it down
    // as a mouse would (posting mouse events from the app would need Accessibility permission; the driver doesn't), then
    // puts the pointer back. Returns false with no free stretch of edge or no touch driver running.
    @discardableResult
    func bringBack() -> Bool {
        lastReturn = Date()
        guard let main = NSScreen.screens.first else { return false }
        let f = main.frame
        // Parts of the bottom edge with a display directly below.
        let below = NSScreen.screens.dropFirst()
            .filter { abs($0.frame.maxY - f.minY) < 2 && $0.frame.maxX > f.minX && $0.frame.minX < f.maxX }
            .map { max($0.frame.minX, f.minX)...min($0.frame.maxX, f.maxX) }
        var best: ClosedRange<CGFloat>? = nil, x = f.minX
        for r in (below.sorted { $0.lowerBound < $1.lowerBound }) + [f.maxX...f.maxX] {
            if r.lowerBound - x > (best.map { $0.upperBound - $0.lowerBound } ?? 0) { best = x...r.lowerBound }
            x = max(x, r.upperBound)
        }
        guard let free = best, free.upperBound - free.lowerBound > 40 else { return false }
        let mainTop = f.maxY
        let home = CGPoint(x: NSEvent.mouseLocation.x, y: mainTop - NSEvent.mouseLocation.y)   // CoreGraphics: top-left origin
        let edge = CGPoint(x: (free.lowerBound + free.upperBound) / 2, y: mainTop - f.minY - 2)
        suspendGuard = true
        CGWarpMouseCursorPosition(edge)
        CGAssociateMouseAndMouseCursorPosition(1)
        let ok = Self.driverPushPointer(steps: 40) == kIOReturnSuccess
        usleep(300_000)
        CGWarpMouseCursorPosition(home)
        CGAssociateMouseAndMouseCursorPosition(1)
        suspendGuard = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.slowCheck() }
        return ok
    }

    private static func driverPushPointer(steps: UInt64) -> kern_return_t {
        let svc = IOKitLookup.configService()
        guard svc != 0 else { return kIOReturnNotFound }
        defer { IOObjectRelease(svc) }
        var conn: io_connect_t = 0
        var r = IOServiceOpen(svc, mach_task_self_, 0, &conn)
        guard r == kIOReturnSuccess else { return r }
        var input = [steps]
        r = IOConnectCallScalarMethod(conn, UInt32(XT_SELECTOR_PUSH_POINTER), &input, 1, nil, nil)
        IOServiceClose(conn)
        return r
    }

    // The Dock's own window spans the display the Dock is on.
    static func dockOnOtherDisplay() -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        // Window names need Screen Recording permission, so match on owner and layer only: the Dock's one window at
        // layer 20 is the Dock itself.
        for w in list where (w[kCGWindowOwnerName as String] as? String) == "Dock"
                         && (w[kCGWindowLayer as String] as? Int) == 20 {
            guard let b = w[kCGWindowBounds as String] as? [String: Any],
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary) else { continue }
            return !CGDisplayBounds(CGMainDisplayID()).intersects(r)
        }
        return false
    }
}
