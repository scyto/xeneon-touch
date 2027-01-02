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
    // Labels stamped at build time: v1.2.3 on main, dev-<sha> on dev. The driver's names the last commit that changed it.
    static let bundledLabel = bundledDext?.object(forInfoDictionaryKey: "XeneonVersion") as? String ?? "dev-local"
    static let appLabel = Bundle.main.object(forInfoDictionaryKey: "XeneonVersion") as? String ?? "dev-local"

    func refreshInstalled() {
        let r = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: driverID, queue: .main)
        r.delegate = self
        OSSystemExtensionManager.shared.submitRequest(r)
    }

    // One state, one next step. Ordered so only the first thing the user must do is shown.
    @Published var step: InstallStep = .none
    @Published var buildInstalled: String?

    static let restartMessage = "An older version is still loaded. Restart the Mac to finish the update."

    func request(_ r: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        let entries = properties.map {
            ExtensionEntry(bundleVersion: $0.bundleVersion,
                           label: Bundle(url: $0.url)?.object(forInfoDictionaryKey: "XeneonVersion") as? String,
                           enabled: $0.isEnabled, awaitingApproval: $0.isAwaitingUserApproval, uninstalling: $0.isUninstalling)
        }
        let (next, label) = installStep(entries: entries, bundledVersion: Self.bundledVersion,
                                        runningLabel: Versions.runningDriver(),
                                        controllerPresent: IOKitLookup.touchControllerPresent)
        step = next
        buildInstalled = next == .install ? nil : label
        switch next {
        case .install: installed = "Not installed."
        case .approve: installed = "Waiting for your approval in System Settings › General › Login Items & Extensions › Driver Extensions."
        case .restart: installed = Self.restartMessage
        case .update: installed = "\(label) installed. Update to \(Self.bundledLabel) is ready."
        case .replug: installed = "\(label) installed but not loaded yet. Click Reconnect."
        case .none: installed = "\(label), up to date."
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
            installed = Self.restartMessage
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
        if let e = Privileged.run(cmd) { return "Couldn't turn it on: \(e)" }
        return enabled ? "Turned on. Restart the Mac to apply." : "Couldn't turn it on."
    }

    static func disable() -> String {
        if let e = Privileged.run("/usr/libexec/PlistBuddy -c 'Delete :SupportExternalTouchscreen' '\(path)'") {
            return "Couldn't turn it off: \(e)"
        }
        return "Turned off. Restart the Mac to apply."
    }
}

// Version labels of the running pieces, read from the IORegistry.
enum Versions {
    // The running driver's label, from its config service (personality key XeneonVersion).
    static func runningDriver() -> String? {
        let s = IOKitLookup.configService()
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        // Builds before version stamping have no label: report that rather than "not running".
        return IOKitLookup.stringProperty(s, "XeneonVersion") ?? "older build (restart to load the new one)"
    }

    // The bridge firmware's label, carried in its USB serial number string, and its build number.
    static func bridgeFirmware() -> BridgeFirmware? {
        let s = IOKitLookup.bridgeDevice()
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        if let port = IOKitLookup.locationID(s), port != BridgeUpdater.lastBridgePort { BridgeUpdater.lastBridgePort = port }
        guard let label = IOKitLookup.stringProperty(s, "USB Serial Number") else { return nil }
        let build = IORegistryEntryCreateCFProperty(s, "bcdDevice" as CFString, nil, 0)?.takeRetainedValue() as? Int ?? 0
        return BridgeFirmware(label: label, build: build)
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
            "DisplayVendorID": Int(XT_DISPLAY_VENDOR),
            "DisplayProductID": Int(XT_DISPLAY_PRODUCT),
            "DisplayIsTV": false,
            "DisplayPixelDimensions": be32([UInt32(XT_PANEL_WIDTH_PX), UInt32(XT_PANEL_HEIGHT_PX)]),
            "default-resolution": be32([UInt32(XT_PANEL_WIDTH_PX), UInt32(XT_PANEL_HEIGHT_PX), 60]),
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    static func install() -> String {
        do {
            // The content travels inside the root command (base64 has no shell metacharacters), never through a file
            // another process could swap, and lands with an atomic rename.
            let b64 = try plistData().base64EncodedString()
            if let e = Privileged.run("mkdir -p '\(dir)' && echo '\(b64)' | /usr/bin/base64 -D > '\(path).new' && " +
                                      "chown root:wheel '\(path).new' && chmod 644 '\(path).new' && mv -f '\(path).new' '\(path)'") {
                return "Display fix failed: \(e)"
            }
            return "Display fix installed. Unplug and replug the Xeneon Edge (or restart), then pick 2560 x 720 in Displays."
        } catch { return "Display fix failed: \(error.localizedDescription)" }
    }

    static func remove() -> String {
        if let e = Privileged.run("rm -f '\(path)'") { return "Remove failed: \(e)" }
        return "Display fix removed. Unplug and replug the Xeneon Edge (or restart)."
    }
}

enum Privileged {
    // Runs a shell command as root after the standard macOS admin password prompt.
    static func run(_ cmd: String) -> String? {
        let escaped = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var err: NSDictionary?
        NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?.executeAndReturnError(&err)
        return err.map { ($0[NSAppleScript.errorMessage] as? String) ?? "failed" }
    }

}

// One shared model for the menu bar item and the settings window, started at launch (the window may never open).
final class AppModel {
    static let shared = AppModel()
    let installer = Installer()
    let agent = XeneonAgent()
    let dockGuard = DockGuard.shared
    private init() {
        BridgeUpdater.shared.onFinish = { [agent] in agent.scheduleRefresh(after: 0.5) }
        DispatchQueue.main.async {
            self.agent.start()
            self.installer.refreshInstalled()
            UpdateChecker.shared.start()
        }
    }
}

@main
struct XeneonTouchApp: App {
    @ObservedObject private var agent = AppModel.shared.agent
    @ObservedObject private var installer = AppModel.shared.installer
    @ObservedObject private var dock = DockGuard.shared
    @ObservedObject private var bridge = BridgeUpdater.shared

    // Worst status of the rows in the menu.
    private var iconHealth: Health {
        let bridgeAttention: Bool = {
            if case .failed = bridge.state { return true }
            return bridge.busy || bridgeOffer(installed: agent.bridgeFirmware, bundled: BridgeUpdater.bundled) == .update
        }()
        return menuHealth(agent.health, driverNeedsAction: installer.step != .none, touchSupportOff: !agent.featureFlagOn,
                          bridgeNeedsAttention: bridgeAttention, dockElsewhere: dock.enabled && dock.dockElsewhere)
    }

    // Menu bar images are monochrome templates unless built as a coloured, non-template image.
    private func icon(_ h: Health) -> NSImage {
        let name = h == .ok ? "hand.point.up.left.fill" : h == .attention ? "hand.point.up.left.and.text" : "hand.point.up.left"
        let base = NSImage(systemSymbolName: name, accessibilityDescription: "Xeneon Touch") ?? NSImage()
        guard h != .off else { base.isTemplate = true; return base }
        let color: NSColor = h == .ok ? .systemGreen : .systemOrange
        let img = base.withSymbolConfiguration(.init(paletteColors: [color])) ?? base
        img.isTemplate = false
        return img
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(agent: agent, installer: installer)
        } label: {
            Image(nsImage: icon(iconHealth))
        }
        .menuBarExtraStyle(.window)

        Window("Xeneon Touch", id: "settings") {
            SettingsView(agent: agent, installer: installer)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("Xeneon Edge Picture", id: "picture") {
            PictureView()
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
    @ObservedObject var bridge = BridgeUpdater.shared
    @ObservedObject var updates = UpdateChecker.shared
    var body: some View {
        let connected = agent.connection.isConnected
        StatusRow(symbol: connected ? "display" : "display.trianglebadge.exclamationmark",
                  color: connected ? .green : (agent.health == .off ? .secondary : .orange),
                  title: "Display", detail: agent.connection.description)
        let touching = agent.touch.isActive
        StatusRow(symbol: touching ? "hand.point.up.left.fill" : "hand.point.up.left",
                  color: touching ? .green : .secondary, title: "Touch", detail: agent.touch.description)
        StatusRow(symbol: installer.step == .none ? "checkmark.seal.fill" : "exclamationmark.triangle",
                  color: installer.step == .none ? .green : .orange,
                  title: "Driver", detail: installer.installed)
        if dock.enabled && dock.dockElsewhere {
            StatusRow(symbol: "dock.rectangle", color: .orange, title: "Dock",
                      detail: "The Dock is on another display.")
            Button("Bring the Dock back") { dock.bringBack() }
        } else {
            StatusRow(symbol: "dock.rectangle", color: dock.enabled ? .green : .secondary, title: "Dock",
                      detail: dock.enabled ? "On the main display." : "Not kept on the main display (off in Settings).")
        }
        if bridge.busy || bridge.state != .idle {
            let ok: Bool = { if case .done = bridge.state { return true }; return false }()
            StatusRow(symbol: ok ? "checkmark.circle" : "arrow.down.circle", color: ok ? .green : .orange,
                      title: "Bridge firmware", detail: bridge.state.message)
        } else if bridgeOffer(installed: agent.bridgeFirmware, bundled: BridgeUpdater.bundled) == .update {
            StatusRow(symbol: "arrow.down.circle", color: .orange, title: "Bridge firmware",
                      detail: "\(agent.bridgeFirmware?.label ?? "") installed, \(BridgeUpdater.bundledVersion ?? "") available. Update it in Settings.")
        }
        if !agent.featureFlagOn {
            StatusRow(symbol: "exclamationmark.triangle", color: .orange, title: "macOS touch support",
                      detail: "Off. Turn it on in Settings, then restart.")
        }
        if agent.recovery == .idle {
            StatusRow(symbol: "checkmark.circle", color: connected ? .green : .secondary, title: "HDMI recovery", detail: "Not needed.")
        } else {
            let done = !agent.recovery.needsAttention
            StatusRow(symbol: done ? "checkmark.circle" : "arrow.triangle.2.circlepath", color: done ? .green : .orange,
                      title: "HDMI recovery", detail: agent.recovery.description)
        }
        if let update = updates.available {
            StatusRow(symbol: "arrow.down.circle", color: .blue, title: "Xeneon Touch \(update.label)", detail: updates.status)
            HStack {
                Button("Update") { updates.install() }.disabled(updates.installing || updates.checking)
                Button("See the release") { updates.openPage() }
            }
        } else if updates.devBuilds {
            StatusRow(symbol: "hammer", color: .secondary, title: "Dev build checks are on", detail: updates.status)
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
                    .contentShape(Rectangle())
                    .onTapGesture(count: 5) { UpdateChecker.shared.toggleDevBuilds() }
            }
            StatusRows(agent: agent, installer: installer)
            Divider()
            HStack {
                Button("Test Touch") { TouchTest.shared.show() }
                Button("Picture…") {
                    openWindow(id: "picture")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Button("Settings…") {
                    openWindow(id: "settings")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 350)
    }
}

private struct PictureView: View {
    @ObservedObject var controls = ScreenControlAgent.shared
    var body: some View {
        Form {
            Section {
                ForEach(ScreenSetting.allCases, id: \.self) { s in
                    LabeledContent(s.name) {
                        HStack {
                            Slider(value: Binding(get: { Double(controls.values[s] ?? s.defaultValue) },
                                                  set: { controls.set(s, Int($0.rounded())) }),
                                   in: Double(s.range.lowerBound)...Double(s.range.upperBound))
                                .accessibilityLabel(s.name)
                            Text(controls.ready ? "\(controls.values[s] ?? 0)" : "–").monospacedDigit().frame(width: 32, alignment: .trailing)
                        }
                    }
                }
                HStack {
                    if !controls.status.isEmpty { Text(controls.status).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Restore Defaults") { controls.restoreDefaults() }
                }
            }
            .disabled(!controls.ready)
            if DisplayRotation.available {
                Section {
                    Toggle("Auto rotation", isOn: $controls.autoRotate)
                    Text("Turns the picture when you turn the Xeneon Edge.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { controls.windowOpened() }
        .onDisappear { controls.windowClosed() }
    }
}

private struct BridgeUpdateRow: View {
    @ObservedObject var agent: XeneonAgent
    @ObservedObject var bridge = BridgeUpdater.shared
    var body: some View {
        if agent.touch == .bridgeUpdating && !bridge.busy && BridgeUpdater.canInstallNow {
            HStack {
                Button("Install \(BridgeUpdater.bundledVersion ?? "")") { bridge.installNow() }
                Spacer()
            }
            Text("The bridge is in firmware update mode. This installs the firmware bundled with the app.")
                .font(.caption).foregroundStyle(.secondary)
        } else if bridgeOffer(installed: agent.bridgeFirmware, bundled: BridgeUpdater.bundled) == .update || bridge.busy {
            HStack {
                Button("Update to \(BridgeUpdater.bundledVersion ?? "")") { bridge.start() }.disabled(bridge.busy)
                Spacer()
            }
            Text("Touch pauses, then the Xeneon Edge asks you to hold several fingers still for 3 seconds. That confirms the update in person.")
                .font(.caption).foregroundStyle(.secondary)
        } else if bridgeOffer(installed: agent.bridgeFirmware, bundled: BridgeUpdater.bundled) == .bridgeIsNewer {
            Text("The bridge has newer firmware than this app includes. You don't need to do anything.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if bridge.state != .idle { Text(bridge.state.message).font(.caption).foregroundStyle(.secondary) }
    }
}

private struct SettingsView: View {
    @ObservedObject var agent: XeneonAgent
    @ObservedObject var installer: Installer
    @ObservedObject var dock = DockGuard.shared
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var updates = UpdateChecker.shared
    @State private var fixInstalled = DisplayFix.installed
    @State private var fixMessage = ""
    @State private var flagMessage = ""

    var body: some View {
        Form {
            Section {
                StatusRows(agent: agent, installer: installer)
                HStack {
                    Button("Test Touch…") { TouchTest.shared.show() }
                    Button("Picture and auto rotation…") { openWindow(id: "picture") }
                }
            } header: {
                Text("Status")
            } footer: {
                Text("Opens a full-screen test on the Xeneon Edge: rings show each finger, a crosshair shows where taps click, and the top line names the gesture macOS sees.").font(.caption)
            }
            Section {
                LabeledContent("External touchscreen support", value: agent.featureFlagOn ? "On" : "Off")
                HStack {
                    Button("Turn On") { flagMessage = TouchFeatureFlag.enable(); agent.refreshFeatureFlag() }.disabled(agent.featureFlagOn)
                    Button("Turn Off") { flagMessage = TouchFeatureFlag.disable(); agent.refreshFeatureFlag() }.disabled(!agent.featureFlagOn)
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
                LabeledContent("Driver (running)", value: agent.runningDriver ?? "not running")
                LabeledContent("Bridge firmware", value: agent.bridgeFirmware?.label ?? "not connected")
                BridgeUpdateRow(agent: agent)
                Toggle("Check for updates every day", isOn: $updates.enabled)
                HStack {
                    Text(updates.status).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Now") { updates.check() }.disabled(updates.checking)
                }
            }
            Section("General") {
                Toggle("Start at login", isOn: Binding(get: { agent.startAtLogin }, set: { agent.setStartAtLogin($0) }))
                if !agent.loginItemError.isEmpty { Text(agent.loginItemError).font(.caption).foregroundStyle(.secondary) }
                Toggle("Keep the Dock on the main display", isOn: $dock.enabled)
                Text("Stops the Dock jumping to the Xeneon Edge when the pointer reaches its bottom edge. If macOS moves it there anyway (after sleep), the app briefly moves the pointer to bring it back once the mouse is idle.").font(.caption).foregroundStyle(.secondary)
                Text("Keeps touch configured and recovers the Xeneon Edge's HDMI input automatically.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { agent.refresh(); installer.refreshInstalled(); fixInstalled = DisplayFix.installed }
    }
}
