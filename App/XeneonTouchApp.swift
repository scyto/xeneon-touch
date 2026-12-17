import SwiftUI
import SystemExtensions
import IOKit
import Security

let driverID = "com.alexbal.XeneonTouch.Driver"

final class Installer: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    @Published var status = ""
    @Published var installed = "Checking…"

    // Version bundled in this app, to compare with what's active.
    static let bundledDext = Bundle(url: Bundle.main.bundleURL.appendingPathComponent("Contents/Library/SystemExtensions/\(driverID).dext"))
    static let bundledVersion = bundledDext?.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    // Release label stamped at build time: v1.2.3 on main, dev-<sha> on dev.
    static let appLabel = bundledDext?.object(forInfoDictionaryKey: "XeneonVersion") as? String ?? "dev-local"

    // What to unplug and plug back in so the new driver loads: the Pico bridge if one is attached,
    // otherwise the Xeneon Edge's own USB-C cable.
    static func replugHint(prefix: String) -> String {
        let m = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
        m["idVendor"] = 0xCAFE; m["idProduct"] = 0x4E58
        let s = IOServiceGetMatchingService(kIOMainPortDefault, m)
        if s != 0 { IOObjectRelease(s); return "\(prefix) Unplug the Pico bridge from the Mac and plug it back in." }
        return "\(prefix) Unplug the Xeneon Edge's USB-C cable and plug it back in."
    }

    func refreshInstalled() {
        let r = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: driverID, queue: .main)
        r.delegate = self
        OSSystemExtensionManager.shared.submitRequest(r)
    }

    // One state, one next step. Ordered so only the first thing the user must do is shown.
    enum Step { case none, install, approve, restart, update, replug }
    @Published var step: Step = .none
    @Published var buildInstalled: String?

    func request(_ r: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        let active = properties.filter { $0.isEnabled && !$0.isUninstalling }
        let p = active.max(by: { (Int($0.bundleVersion) ?? 0) < (Int($1.bundleVersion) ?? 0) })
        buildInstalled = p?.bundleVersion
        let running = Versions.runningBuild()
        if p == nil {
            step = .install
            installed = "Not installed."
        } else if p!.isAwaitingUserApproval {
            step = .approve
            installed = "Waiting for your approval in System Settings › General › Login Items & Extensions › Driver Extensions."
        } else if properties.contains(where: { $0.isUninstalling }) || properties.count > 1 {
            // An old version that is being replaced ("terminating for upgrade") still counts as an entry.
            step = .restart
            installed = "An older version is still loaded. Restart the Mac to finish the update."
        } else if p!.bundleVersion != Self.bundledVersion {
            step = .update
            installed = "Build \(p!.bundleVersion). An update (build \(Self.bundledVersion)) is ready."
        } else if running != p!.bundleVersion && XeneonAgent.touchControllerPresent() {
            // Installed but not serving the connected touch controller yet (just installed, or an older build).
            step = .replug
            installed = "Build \(p!.bundleVersion) installed but not loaded yet. Click Reconnect (or unplug the touch device and plug it back in)."
        } else {
            step = .none
            installed = "Build \(p!.bundleVersion), up to date."
        }
    }

    func activate() { submit(.activationRequest(forExtensionWithIdentifier: driverID, queue: .main), "Activating") }
    func deactivate() { submit(.deactivationRequest(forExtensionWithIdentifier: driverID, queue: .main), "Deactivating") }

    private func submit(_ r: OSSystemExtensionRequest, _ label: String) {
        status = "\(label)…"
        r.delegate = self
        OSSystemExtensionManager.shared.submitRequest(r)
    }

    func request(_ r: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction { .replace }
    func requestNeedsUserApproval(_ r: OSSystemExtensionRequest) {
        status = "Approve it in System Settings > General > Login Items & Extensions > Driver Extensions"
    }
    func request(_ r: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        status = ""
        // Load the new driver now: reconnect the touch device in software instead of asking for a replug.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            USBReconnect.touchDevice()
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.refreshInstalled() }
        }
        refreshInstalled()
    }
    func request(_ r: OSSystemExtensionRequest, didFailWithError error: Error) {
        if r.identifier == driverID, (error as NSError).code == OSSystemExtensionError.Code.unsupportedParentBundleLocation.rawValue {
            status = "Move XeneonTouch to the Applications folder first."
        } else if (error as NSError).code == OSSystemExtensionError.Code.extensionNotFound.rawValue {
            // macOS refuses while an older version is still being replaced; only a restart clears it.
            status = ""
            step = .restart
            installed = "An older version is still loaded. Restart the Mac to finish the update."
        } else { status = "Failed: \(error.localizedDescription)" }
    }
}

// macOS 27's hidden switch for external touchscreens (backboardd feature flag). Needs a restart to take effect.
enum TouchFeatureFlag {
    static let dir = "/Library/Preferences/FeatureFlags/Domain"
    static let path = dir + "/backboardd.plist"

    static var enabled: Bool {
        let d = NSDictionary(contentsOfFile: path) as? [String: Any]
        return ((d?["SupportExternalTouchscreen"] as? [String: Any])?["Enabled"] as? Bool) == true
    }

    static func enable() -> String {
        let pb = "/usr/libexec/PlistBuddy"
        let cmd = "mkdir -p '\(dir)'; \(pb) -c 'Delete :SupportExternalTouchscreen' '\(path)' 2>/dev/null; " +
                  "\(pb) -c 'Add :SupportExternalTouchscreen dict' -c 'Add :SupportExternalTouchscreen:Enabled bool true' '\(path)'"
        if let e = DisplayFix.runAsAdmin(cmd) { return "Couldn't turn it on: \(e)" }
        return enabled ? "Turned on. Restart the Mac to apply." : "Couldn't turn it on."
    }

    static func disable() -> String {
        if let e = DisplayFix.runAsAdmin("/usr/libexec/PlistBuddy -c 'Delete :SupportExternalTouchscreen' '\(path)'") {
            return "Couldn't turn it off: \(e)"
        }
        return "Turned off. Restart the Mac to apply."
    }
}

// Version labels of the running pieces, read from the IORegistry.
enum Versions {
    // The running driver's label, from its config service (personality key XeneonVersion).
    static func runningDriver() -> String? {
        let m = IOServiceMatching("IOUserService") as NSMutableDictionary
        m["IOPropertyMatch"] = ["IOUserClass": "XeneonConfig"]
        let s = IOServiceGetMatchingService(kIOMainPortDefault, m)
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        // Builds before version stamping have no label: report that rather than "not running".
        return IORegistryEntryCreateCFProperty(s, "XeneonVersion" as CFString, nil, 0)?.takeRetainedValue() as? String
            ?? "older build (restart to load the new one)"
    }

    // Build number (CFBundleVersion) of the driver code that is actually running: the dext bundle whose
    // code hash matches the running touch service's IOUserServerCDHash.
    static func runningBuild() -> String? {
        let m = IOServiceMatching("IOUserService") as NSMutableDictionary
        m["IOPropertyMatch"] = ["IOUserClass": "XeneonConfig"]
        let s = IOServiceGetMatchingService(kIOMainPortDefault, m)
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        let props = IORegistryEntryCreateCFProperty(s, "IOMatchedPersonality" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any]
        guard let hash = props?["IOUserServerCDHash"] as? String else { return nil }
        // Installed copies live under /Library/SystemExtensions/<uuid>/<id>.dext; find the one with this hash.
        let root = URL(fileURLWithPath: "/Library/SystemExtensions")
        for dir in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            let dext = dir.appendingPathComponent("\(driverID).dext")
            var code: SecStaticCode?
            guard SecStaticCodeCreateWithPath(dext as CFURL, [], &code) == errSecSuccess, let code else { continue }
            var info: CFDictionary?
            guard SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
                  let d = info as? [String: Any], let cd = d[kSecCodeInfoUnique as String] as? Data else { continue }
            if cd.map({ String(format: "%02x", $0) }).joined() == hash {
                return Bundle(url: dext)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            }
        }
        return nil
    }

    // The bridge firmware's label, carried in its USB serial number string.
    static func bridgeFirmware() -> String? {
        let m = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
        m["idVendor"] = 0xCAFE; m["idProduct"] = 0x4E58
        let s = IOServiceGetMatchingService(kIOMainPortDefault, m)
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        return IORegistryEntryCreateCFProperty(s, "USB Serial Number" as CFString, nil, 0)?.takeRetainedValue() as? String
    }
}

// Display override that makes macOS treat 2560x720 as the Xeneon Edge's native and default mode
// (the Xeneon Edge's USB-C EDID claims 1920x1080). Same keys BetterDisplay writes.
enum DisplayFix {
    static let dir = "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-e58"
    static let path = dir + "/DisplayProductID-ed00"

    static var installed: Bool { FileManager.default.fileExists(atPath: path) }

    static func plistData() throws -> Data {
        func be32(_ v: [UInt32]) -> Data { Data(v.flatMap { withUnsafeBytes(of: $0.bigEndian, Array.init) }) }
        let dict: [String: Any] = [
            "DisplayVendorID": 0x0E58,
            "DisplayProductID": 0xED00,
            "DisplayIsTV": false,
            "DisplayPixelDimensions": be32([2560, 720]),
            "default-resolution": be32([2560, 720, 60]),
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    // Runs a shell command as root after the standard macOS admin password prompt.
    static func runAsAdmin(_ cmd: String) -> String? {
        let escaped = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var err: NSDictionary?
        NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?.executeAndReturnError(&err)
        return err.map { ($0[NSAppleScript.errorMessage] as? String) ?? "failed" }
    }

    static func install() -> String {
        do {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xeneon-override.plist")
            try plistData().write(to: tmp)
            if let e = runAsAdmin("mkdir -p '\(dir)' && cp '\(tmp.path)' '\(path)' && chown root:wheel '\(path)' && chmod 644 '\(path)'") {
                return "Display fix failed: \(e)"
            }
            return "Display fix installed. Unplug and replug the Xeneon Edge (or restart), then pick 2560 x 720 in Displays."
        } catch { return "Display fix failed: \(error.localizedDescription)" }
    }

    static func remove() -> String {
        if let e = runAsAdmin("rm -f '\(path)'") { return "Remove failed: \(e)" }
        return "Display fix removed. Unplug and replug the Xeneon Edge (or restart)."
    }
}

// One shared model for the menu bar item and the settings window, started at launch (the window may never open).
final class AppModel {
    static let shared = AppModel()
    let installer = Installer()
    let agent = XeneonAgent()
    let dockGuard = DockGuard.shared
    private init() {
        DispatchQueue.main.async {
            self.agent.start()
            self.installer.refreshInstalled()
        }
    }
}

@main
struct XeneonTouchApp: App {
    @ObservedObject private var agent = AppModel.shared.agent
    @ObservedObject private var installer = AppModel.shared.installer

    var body: some Scene {
        MenuBarExtra {
            MenuContent(agent: agent, installer: installer)
        } label: {
            Image(systemName: agent.health == .ok ? "hand.point.up.left.fill"
                              : agent.health == .attention ? "hand.point.up.left.and.text" : "hand.point.up.left")
        }
        .menuBarExtraStyle(.window)

        Window("Xeneon Touch", id: "settings") {
            SettingsView(agent: agent, installer: installer)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }
}

private struct StatusRow: View {
    let symbol: String, color: Color, title: String, detail: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct StatusRows: View {
    @ObservedObject var agent: XeneonAgent
    @ObservedObject var installer: Installer
    @ObservedObject var dock = DockGuard.shared
    var body: some View {
        let connected = agent.status.hasPrefix("Connected,")
        StatusRow(symbol: connected ? "display" : "display.trianglebadge.exclamationmark",
                  color: connected ? .green : (agent.health == .off ? .secondary : .orange),
                  title: "Display", detail: agent.status)
        let touching = agent.touch.hasPrefix("Multi-touch") || agent.touch.hasPrefix("Single touch")
        StatusRow(symbol: touching ? "hand.point.up.left.fill" : "hand.point.up.left",
                  color: touching ? .green : .secondary, title: "Touch", detail: agent.touch.isEmpty ? "…" : agent.touch)
        StatusRow(symbol: installer.step == .none ? "checkmark.seal.fill" : "exclamationmark.triangle",
                  color: installer.step == .none ? .green : .orange,
                  title: "Driver", detail: installer.installed)
        if dock.enabled && dock.dockElsewhere {
            StatusRow(symbol: "dock.rectangle", color: .orange, title: "Dock",
                      detail: "The Dock is on another display. Push the pointer down at a part of the main display's bottom edge with no screen below it to bring it back.")
        }
        if !TouchFeatureFlag.enabled {
            StatusRow(symbol: "exclamationmark.triangle", color: .orange, title: "macOS touch support",
                      detail: "Off. Turn it on in Settings, then restart.")
        }
        if !agent.recoveryStatus.isEmpty {
            StatusRow(symbol: agent.recoveryStatus.hasPrefix("Recovered") ? "checkmark.circle" : "arrow.triangle.2.circlepath",
                      color: agent.recoveryStatus.hasPrefix("Recovered") ? .green : .orange,
                      title: "HDMI recovery", detail: agent.recoveryStatus)
        }
    }
}

private struct MenuContent: View {
    @ObservedObject var agent: XeneonAgent
    @ObservedObject var installer: Installer
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Xeneon Touch").font(.headline)
                Spacer()
                Text(Installer.appLabel).font(.caption).foregroundStyle(.secondary)
            }
            StatusRows(agent: agent, installer: installer)
            Divider()
            HStack {
                Button("Test Touch") { TouchTest.shared.show() }
                Button("Settings…") {
                    openWindow(id: "settings")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 320)
    }
}

private struct SettingsView: View {
    @ObservedObject var agent: XeneonAgent
    @ObservedObject var installer: Installer
    @ObservedObject var dock = DockGuard.shared
    @State private var fixInstalled = DisplayFix.installed
    @State private var fixMessage = ""
    @State private var flagOn = TouchFeatureFlag.enabled
    @State private var flagMessage = ""

    var body: some View {
        Form {
            Section {
                StatusRows(agent: agent, installer: installer)
                Button("Test Touch…") { TouchTest.shared.show() }
            } header: {
                Text("Status")
            } footer: {
                Text("Opens a full-screen test on the Xeneon Edge: rings show each finger, a crosshair shows where taps click, and the top line names the gesture macOS sees.").font(.caption)
            }
            Section {
                LabeledContent("External touchscreen support", value: flagOn ? "On" : "Off")
                HStack {
                    Button("Turn On") { flagMessage = TouchFeatureFlag.enable(); flagOn = TouchFeatureFlag.enabled }.disabled(flagOn)
                    Button("Turn Off") { flagMessage = TouchFeatureFlag.disable(); flagOn = TouchFeatureFlag.enabled }.disabled(!flagOn)
                }
                if !flagMessage.isEmpty { Text(flagMessage).font(.caption).foregroundStyle(.secondary) }
            } header: {
                Text("macOS")
            } footer: {
                Text("A hidden macOS 27 setting that lets external screens act as touchscreens. Required. Asks for your password; takes effect after a restart.").font(.caption)
            }
            Section {
                Text(installer.installed)
                HStack {
                    switch installer.step {
                    case .install: Button("Install") { installer.activate() }
                    case .update: Button("Update") { installer.activate() }
                    case .replug: Button("Reconnect") {
                        USBReconnect.touchDevice()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { installer.refreshInstalled() }
                    }
                    default: EmptyView()
                    }
                    Spacer()
                    if installer.buildInstalled != nil { Button("Remove") { installer.deactivate() } }
                }
                if !installer.status.isEmpty { Text(installer.status).font(.caption).foregroundStyle(.secondary) }
            } header: {
                Text("Touch driver")
            }
            Section {
                LabeledContent("Resolution fix", value: fixInstalled ? "Installed" : "Not installed")
                HStack {
                    Button(fixInstalled ? "Reinstall" : "Install") { fixMessage = DisplayFix.install(); fixInstalled = DisplayFix.installed }
                    Button("Remove") { fixMessage = DisplayFix.remove(); fixInstalled = DisplayFix.installed }.disabled(!fixInstalled)
                }
                if !fixMessage.isEmpty { Text(fixMessage).font(.caption).foregroundStyle(.secondary) }
            } header: {
                Text("Display")
            } footer: {
                Text("Over USB-C the Xeneon Edge tells macOS it is 1920 × 1080. The fix makes 2560 × 720 its native and default mode. Not needed over HDMI. Asks for your password.").font(.caption)
            }
            Section("Versions") {
                LabeledContent("App", value: Installer.appLabel)
                LabeledContent("Driver (running)", value: Versions.runningDriver() ?? "not running")
                LabeledContent("Bridge firmware", value: Versions.bridgeFirmware() ?? "not connected")
            }
            Section("General") {
                Toggle("Start at login", isOn: Binding(get: { agent.startAtLogin }, set: { agent.setStartAtLogin($0) }))
                Toggle("Keep the Dock on the main display", isOn: $dock.enabled)
                Text("Stops the Dock jumping to the Xeneon Edge when the pointer or a touch reaches its bottom edge.").font(.caption).foregroundStyle(.secondary)
                Text("Keeps touch configured and recovers the Xeneon Edge's HDMI input automatically.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { agent.refresh(); installer.refreshInstalled(); fixInstalled = DisplayFix.installed; flagOn = TouchFeatureFlag.enabled }
    }
}
