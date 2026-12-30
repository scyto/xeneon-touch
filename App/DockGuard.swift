import AppKit
import IOKit
import os

private let log = Logger(subsystem: "com.alexbal.XeneonTouch", category: "DockGuard")

// Keeps the Dock on the main display, and brings it back when macOS moves it anyway (after sleep, display changes).
// With "Displays have separate Spaces" on, macOS moves a bottom Dock to whichever display the pointer rests on the
// bottom edge of. There's no API to pin it. This watches pointer moves and, when the pointer reaches the bottom edge
// of any other display, nudges it a few pixels up, so the Dock never gets summoned there. Mouse-move monitors need no
// permissions. (Touch doesn't move the pointer, so only mouse and trackpad matter here.)
//
// Bringing the Dock back once it has moved: the only way is what a person does, pushing the pointer against the main
// display's bottom edge where no other display is below. The touch driver does the push (posting mouse events from the
// app would need Accessibility permission). Part of the same setting.
final class DockGuard: ObservableObject {
    static let shared = DockGuard()
    static let defaultsKey = "KeepDockOnMainDisplay"

    // Timings
    private static let slowCheckInterval = 5.0      // Dock position check
    private static let closeWatchSeconds = 45.0     // after displays come back: check every second for this long
    private static let idleSeconds = 2.0            // (kept for the decision state; returns no longer wait for idle)
    private static let retryGap = 10.0              // between automatic returns
    private static let maxFailures = 3              // automatic returns that left the Dock elsewhere, before giving up
    private static let pushSteps: UInt64 = 40       // driver push; see XT_PUSH_POINTER_* in XeneonProtocol.h
    private static let settleSeconds = 0.3          // after the push, before putting the pointer back

    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.defaultsKey)
            failures = 0
            update()
            if enabled && dockAtBottom && Self.dockOnOtherDisplay() { bringBack() }   // act now, not at the next check
        }
    }
    @Published private(set) var dockElsewhere = false   // the Dock is currently on another display

    private var pushing = false                    // a bring-back is in progress; the edge guard stands aside
    private var lastReturn = Date.distantPast
    private var failures = 0
    private var closeWatchUntil = Date.distantPast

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
        // macOS often moves the Dock while displays come back. Watch closely after a wake, and as soon as macOS reports
        // the main display back (added, enabled or reconfigured), which can come before or without a wake notification.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification,
                                                                         object: nil, queue: .main) { [weak self] _ in
            self?.watchClosely()
        }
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
            let t = Timer(timeInterval: Self.slowCheckInterval, repeats: true) { [weak self] _ in self?.slowCheck() }
            t.tolerance = 1
            RunLoop.main.add(t, forMode: .common)
            slowTimer = t
        } else if !wanted {
            slowTimer?.invalidate(); slowTimer = nil
        }
        slowCheck()
    }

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
        if !elsewhere { failures = 0 }
        guard !pushing else { return }
        let state = DockReturnState(dockElsewhere: elsewhere, dockAtBottom: dockAtBottom,
                                    secondsSinceLastTry: Date().timeIntervalSince(lastReturn),
                                    closeWatch: closeWatchUntil > Date(), buttonHeld: Self.buttonHeld,
                                    mouseIdle: Self.mouseIdle(seconds: Self.idleSeconds), failures: failures)
        if shouldBringDockBack(state, retryGap: Self.retryGap, maxFailures: Self.maxFailures) { bringBack(automatic: true) }
    }

    private func check() {
        if pushing { return }
        let p = NSEvent.mouseLocation                     // global, bottom-left origin
        guard let band = bands.first(where: { $0.contains(p) }) else { return }
        // CoreGraphics uses a top-left origin measured from the main display's top.
        CGWarpMouseCursorPosition(CGPoint(x: p.x, y: mainTop - (band.minY + 1 + 6)))
        CGAssociateMouseAndMouseCursorPosition(1)       // keep the pointer responsive right after the warp
    }

    // Check now, then every second for a while: the Dock usually moves while displays are coming back. Also gives
    // automatic returns a fresh start.
    private func watchClosely() {
        lastReturn = .distantPast
        failures = 0
        let already = closeWatchUntil > Date()
        closeWatchUntil = Date().addingTimeInterval(Self.closeWatchSeconds)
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

    // No pointer movement, drag or click for `seconds`, and no mouse button held.
    private static func mouseIdle(seconds: Double) -> Bool {
        let kinds: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                    .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let quiet = kinds.allSatisfy { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) > seconds }
        return quiet && !buttonHeld
    }

    // Puts the pointer on the main display's free bottom edge, has the touch driver push it down as a mouse would, then
    // puts the pointer back (unless the user moved it meanwhile). The push runs off the main thread. Automatic attempts
    // that leave the Dock where it was count towards giving up.
    func bringBack(automatic: Bool = false) {
        lastReturn = Date()
        if !automatic { failures = 0 }
        guard !pushing, let main = NSScreen.screens.first,
              let free = freeBottomEdge(main: main.frame, others: NSScreen.screens.dropFirst().map(\.frame)) else {
            if automatic { failures += 1 }
            log.info("bring-back skipped: \(self.pushing ? "already pushing" : "no free bottom edge", privacy: .public)")
            return
        }
        let f = main.frame
        let home = CGPoint(x: NSEvent.mouseLocation.x, y: f.maxY - NSEvent.mouseLocation.y)   // CoreGraphics: top-left origin
        let edge = CGPoint(x: (free.lowerBound + free.upperBound) / 2, y: f.maxY - f.minY - 2)
        pushing = true
        CGWarpMouseCursorPosition(edge)
        // Freeze the pointer against the user's mouse for the push, so moving the mouse can't drag it off the edge.
        CGAssociateMouseAndMouseCursorPosition(0)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = IOKitLookup.withConfigConnection { conn in
                var input = [Self.pushSteps]
                return IOConnectCallScalarMethod(conn, UInt32(XT_SELECTOR_PUSH_POINTER), &input, 1, nil, nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleSeconds) {
                guard let self else { return }
                // Put the pointer back only if it is still where we left it. If the user moved it, the push was most
                // likely pulled off the edge: that doesn't count as a failure, and the next check soon tries again.
                let now = CGEvent(source: nil)?.location ?? edge
                let interrupted = abs(now.x - edge.x) >= 3 || abs(now.y - edge.y) >= 3
                if !interrupted { CGWarpMouseCursorPosition(home) }
                CGAssociateMouseAndMouseCursorPosition(1)   // unfreeze
                self.pushing = false
                // The Dock takes a moment to slide over; look after it has had time to.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    let stillElsewhere = Self.dockOnOtherDisplay()
                    if stillElsewhere && interrupted { self.lastReturn = Date().addingTimeInterval(-Self.retryGap + 2) }
                    else if automatic && (result != kIOReturnSuccess || stillElsewhere) { self.failures += 1 }
                    if !stillElsewhere { self.failures = 0 }
                    log.info("bring-back \(automatic ? "automatic" : "manual", privacy: .public): driver 0x\(String(result, radix: 16), privacy: .public), \(interrupted ? "pointer moved during push" : "pointer untouched", privacy: .public), Dock \(stillElsewhere ? "still elsewhere" : "back on main display", privacy: .public), failures \(self.failures)")
                    self.slowCheck()
                }
            }
        }
    }

    // The Dock's own window spans the display the Dock is on. Window names need Screen Recording permission, so match
    // the Dock process (by bundle ID, not just its name) and its window layer.
    static func dockOnOtherDisplay() -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list where (w[kCGWindowLayer as String] as? Int) == 20 {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.dock",
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary) else { continue }
            return !CGDisplayBounds(CGMainDisplayID()).intersects(r)
        }
        return false
    }
}
