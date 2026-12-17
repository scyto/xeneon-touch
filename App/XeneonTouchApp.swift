import SwiftUI
import SystemExtensions

let driverID = "com.alexbal.XeneonTouch.Driver"

final class Installer: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    @Published var status = ""
    @Published var installed = "Checking…"

    // Version bundled in this app, to compare with what's active.
    static let bundledVersion: String = {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/SystemExtensions/\(driverID).dext")
        return Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }()

    func refreshInstalled() {
        let r = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: driverID, queue: .main)
        r.delegate = self
        OSSystemExtensionManager.shared.submitRequest(r)
    }

    func request(_ r: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        let active = properties.filter { $0.isEnabled && !$0.isUninstalling }
        guard let p = active.max(by: { (Int($0.bundleVersion) ?? 0) < (Int($1.bundleVersion) ?? 0) }) else {
            installed = "Not installed (this app contains version \(Self.bundledVersion))."
            return
        }
        let waiting = p.isAwaitingUserApproval ? ", waiting for approval in System Settings" : ""
        let note = p.bundleVersion == Self.bundledVersion ? "up to date"
                 : "this app contains version \(Self.bundledVersion), click Install driver to update"
        installed = "Installed: version \(p.bundleShortVersion) (\(p.bundleVersion))\(waiting), \(note)."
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
        status = result == .completed ? "Installed. Replug the touch cable or the Pico." : "Done, reboot needed"
        refreshInstalled()
    }
    func request(_ r: OSSystemExtensionRequest, didFailWithError error: Error) {
        if r.identifier == driverID, (error as NSError).code == OSSystemExtensionError.Code.unsupportedParentBundleLocation.rawValue {
            status = "Move XeneonTouch to the Applications folder first."
        } else { status = "Failed: \(error.localizedDescription)" }
    }
}

// Display override that makes macOS treat 2560x720 as the Xeneon Edge's native and default mode
// (the Edge's USB-C EDID claims 1920x1080). Same keys BetterDisplay writes.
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
            return "Display fix installed. Unplug and replug the Xeneon (or restart), then pick 2560 x 720 in Displays."
        } catch { return "Display fix failed: \(error.localizedDescription)" }
    }

    static func remove() -> String {
        if let e = runAsAdmin("rm -f '\(path)'") { return "Remove failed: \(e)" }
        return "Display fix removed. Unplug and replug the Xeneon (or restart)."
    }
}

@main
struct XeneonTouchApp: App {
    @StateObject private var installer = Installer()
    @StateObject private var agent = XeneonAgent()
    @State private var displayStatus = DisplayFix.installed ? "Display fix is installed." : "Display fix is not installed."
    var body: some Scene {
        WindowGroup("Xeneon Touch") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Xeneon Edge").font(.headline)
                Text(agent.status).font(.callout).textSelection(.enabled)
                if !agent.touch.isEmpty { Text(agent.touch).font(.callout) }
                if !agent.recoveryStatus.isEmpty { Text(agent.recoveryStatus).font(.callout).foregroundStyle(.orange) }
                Toggle("Start at login (keeps touch configured)", isOn: Binding(get: { agent.startAtLogin },
                                                                             set: { agent.setStartAtLogin($0) }))
                Divider()
                Text("Touch driver").font(.headline).padding(.top, 4)
                Text(installer.installed).font(.callout)
                HStack {
                    Button("Install driver") { installer.activate() }
                    Button("Remove driver") { installer.deactivate() }
                }
                Text("Xeneon Edge resolution fix (USB-C)").font(.headline).padding(.top, 8)
                Text(displayStatus).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Install display fix") { displayStatus = DisplayFix.install() }
                    Button("Remove display fix") { displayStatus = DisplayFix.remove() }
                }
                Text(installer.status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            .padding(20)
            .frame(minWidth: 460)
            .onAppear { agent.start(); installer.refreshInstalled() }
        }
    }
}
