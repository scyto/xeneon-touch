import Foundation
import CoreGraphics

// Decisions with no system calls, so tests/swift can check them. Constants come from Shared/XeneonProtocol.h.

enum TouchScale {
    // macOS maps touch onto the display's native mode. When that isn't the 2560x720 panel (USB-C without the
    // display fix reports 1920x1080), scale touch by panel / native, in per mille, within what the driver accepts.
    static func permille(nativeW: Int, nativeH: Int) -> (x: UInt64, y: UInt64) {
        guard nativeW > 0 && nativeH > 0 else { return (1000, 1000) }
        func clamp(_ v: Double) -> UInt64 { UInt64(min(max(v.rounded(), Double(XT_SCALE_MIN)), Double(XT_SCALE_MAX))) }
        return (clamp(Double(XT_PANEL_WIDTH_PX) / Double(nativeW) * 1000),
                clamp(Double(XT_PANEL_HEIGHT_PX) / Double(nativeH) * 1000))
    }
}

enum ConnectionState: Equatable, CustomStringConvertible {
    case searching, notConnected, placeholder, driverNotRunning
    case configFailed(Int32)
    case connected(nativeW: Int, nativeH: Int, scaleX: UInt64, scaleY: UInt64, display: String)

    var isConnected: Bool { if case .connected = self { return true }; return false }
    var description: String {
        switch self {
        case .searching: return "Looking for the Xeneon Edge…"
        case .notConnected: return "Not connected."
        case .placeholder: return "Connected with a placeholder EDID (recovering)."
        case .driverNotRunning: return "Connected, but the touch driver isn't running."
        case .configFailed(let r): return String(format: "Could not configure the driver (0x%x).", r)
        case let .connected(w, h, sx, sy, d): return "Connected, \(w) × \(h) native, touch scale \(sx)/\(sy) (display \(d))."
        }
    }
}

enum TouchMode: Equatable, CustomStringConvertible {
    case unknown, multiTouch, singleTouch, waitingForDisplay, bridgeUpdating, none
    var isActive: Bool { self == .multiTouch || self == .singleTouch }
    var description: String {
        switch self {
        case .unknown: return "…"
        case .multiTouch: return "Multi-touch through the Pico bridge"
        case .singleTouch: return "Single touch over the direct cable"
        case .waitingForDisplay: return "Driver waiting for the display ID"
        case .bridgeUpdating: return "An RP2350 board (the bridge?) is in firmware update mode"
        case .none: return "No touch controller connected"
        }
    }
}

enum RecoveryState: Equatable, CustomStringConvertible {
    case idle
    case recovering(attempt: Int)   // 0 = waiting for the Xeneon Edge to finish booting
    case recovered(at: Date)
    case failed(attempts: Int)

    var needsAttention: Bool { switch self { case .recovering, .failed: return true; default: return false } }
    var description: String {
        switch self {
        case .idle: return ""
        case .recovering(0): return "Xeneon Edge came up with a placeholder EDID: re-initialising its HDMI input…"
        case .recovering(let n): return "Placeholder EDID: re-initialising the Xeneon Edge's HDMI input (attempt \(n))…"
        case .recovered(let d):
            return "Recovered the Xeneon Edge's HDMI EDID at \(DateFormatter.localizedString(from: d, dateStyle: .none, timeStyle: .short))."
        case .failed(let n): return "Recovery didn't take after \(n) attempts. Replug the HDMI cable."
        }
    }
}

enum Health { case ok, attention, off }

func overallHealth(recovery: RecoveryState, xeneonPresent: Bool, placeholder: Bool, configured: Bool, touch: TouchMode) -> Health {
    if recovery.needsAttention { return .attention }
    guard xeneonPresent else { return placeholder ? .attention : .off }
    return configured && touch.isActive ? .ok : .attention
}

// The driver installer's single next step, from the system extension entries macOS reports.
enum InstallStep { case none, install, approve, restart, update, replug }

struct ExtensionEntry {
    let bundleVersion: String
    let label: String?        // XeneonVersion from the installed bundle
    let enabled: Bool
    let awaitingApproval: Bool
    let uninstalling: Bool
}

func installStep(entries: [ExtensionEntry], bundledVersion: String, runningLabel: String?,
                 controllerPresent: Bool) -> (step: InstallStep, installedLabel: String) {
    let active = entries.filter { $0.enabled && !$0.uninstalling }
    guard let p = active.max(by: { (Int($0.bundleVersion) ?? 0) < (Int($1.bundleVersion) ?? 0) }) else { return (.install, "") }
    let label = p.label ?? "build \(p.bundleVersion)"
    if p.awaitingApproval { return (.approve, label) }
    // An old version being replaced ("terminating for upgrade") still counts as an entry.
    if entries.contains(where: { $0.uninstalling }) || entries.count > 1 { return (.restart, label) }
    if p.bundleVersion != bundledVersion { return (.update, label) }
    if runningLabel != label && controllerPresent { return (.replug, label) }
    return (.none, label)
}

// Whether the bundled bridge firmware is an update for the connected bridge, or the bridge's is newer. Release labels
// (v1.2.3) compare by version, anything else (dev-<sha>) by build number. Firmware from before build numbers is older; two
// builds of the same hour are offered. A bundle without firmware, or a bridge that doesn't report a version, offers none.
enum BridgeOffer { case none, update, bridgeIsNewer }

struct BridgeFirmware: Equatable {
    let label: String
    let build: Int   // the bridge's USB device version
}

func bridgeOffer(installed: BridgeFirmware?, bundled: BridgeFirmware?) -> BridgeOffer {
    guard let installed, let bundled, !installed.label.isEmpty, !bundled.label.isEmpty, installed.label != bundled.label else { return .none }
    func release(_ s: String) -> [Int]? {
        guard s.hasPrefix("v") else { return nil }
        let parts = s.dropFirst().split(separator: ".").map { Int($0) }
        return parts.count == 3 && !parts.contains(nil) ? parts.map { $0! } : nil
    }
    if let a = release(installed.label), let b = release(bundled.label) { return a.lexicographicallyPrecedes(b) ? .update : .bridgeIsNewer }
    return installed.build < Int(XT_BRIDGE_FIRST_BUILD) || installed.build <= bundled.build ? .update : .bridgeIsNewer
}

// The menu bar icon's state: the worst of the status rows. Off (grey) only when nothing is connected and nothing else
// needs doing.
func menuHealth(_ base: Health, driverNeedsAction: Bool, touchSupportOff: Bool, bridgeNeedsAttention: Bool,
                dockElsewhere: Bool) -> Health {
    let other = driverNeedsAction || touchSupportOff || bridgeNeedsAttention || dockElsewhere
    if base == .attention || (other && base == .ok) { return .attention }
    if base == .off { return driverNeedsAction ? .attention : .off }
    return .ok
}

// MARK: - Dock guard

// The widest stretch of the main display's bottom edge with no display directly below it (Cocoa coordinates), or nil
// if none is at least `minWidth` wide. A display counts as below when its top edge meets the main display's bottom
// edge and it overlaps horizontally.
func freeBottomEdge(main f: CGRect, others: [CGRect], minWidth: CGFloat = 40) -> ClosedRange<CGFloat>? {
    let below = others.filter { abs($0.maxY - f.minY) < 2 && $0.maxX > f.minX && $0.minX < f.maxX }
        .map { max($0.minX, f.minX)...min($0.maxX, f.maxX) }
        .sorted { $0.lowerBound < $1.lowerBound }
    var best: ClosedRange<CGFloat>? = nil, x = f.minX
    for r in below + [f.maxX...f.maxX] {
        if r.lowerBound - x > (best.map { $0.upperBound - $0.lowerBound } ?? 0) { best = x...r.lowerBound }
        x = max(x, r.upperBound)
    }
    guard let b = best, b.upperBound - b.lowerBound >= minWidth else { return nil }
    return b
}

// Whether to bring the Dock back now. Right after the displays come back (close watch) it acts even while the mouse
// moves, never while a button is held; otherwise only once the mouse is idle. Retries are spaced out and stop after
// `maxFailures` attempts that left the Dock where it was, until the next wake, display change or toggle.
struct DockReturnState {
    var dockElsewhere: Bool
    var dockAtBottom: Bool
    var secondsSinceLastTry: Double
    var closeWatch: Bool
    var buttonHeld: Bool
    var mouseIdle: Bool
    var failures: Int
}

func shouldBringDockBack(_ s: DockReturnState, retryGap: Double = 10, maxFailures: Int = 3) -> Bool {
    guard s.dockElsewhere, s.dockAtBottom, s.failures < maxFailures, s.secondsSinceLastTry > retryGap else { return false }
    return s.closeWatch ? !s.buttonHeld : s.mouseIdle
}

// MARK: - Display registry names

// A framebuffer's IOMFBUUID starts with the EDID vendor code and the byte-swapped product code ("0E5800ED" for vendor
// 0E58, product ED00).
func displayIDPrefix(vendor: UInt32, product: UInt32) -> String {
    String(format: "%04X%02X%02X", vendor & 0xFFFF, product & 0xFF, (product >> 8) & 0xFF)
}

// "dispext2:dcpav-service-epic:0" -> "dispext2"
func controllerName(fromServiceParent name: String) -> String? {
    guard let head = name.split(separator: ":").first, head.hasPrefix("disp"), name.contains(":") else { return nil }
    return String(head)
}

// ".../dispext2@0/.../IOMobileFramebufferShim" -> "dispext2": the first path component that is a display controller
// node ("disp0@…" or "dispextN@…").
func controllerName(fromRegistryPath path: String) -> String? {
    for part in path.split(separator: "/") {
        let name = part.split(separator: "@").first.map(String.init) ?? ""
        if part.contains("@"), name == "disp0" || (name.hasPrefix("dispext") && Int(name.dropFirst(7)) != nil) { return name }
    }
    return nil
}
