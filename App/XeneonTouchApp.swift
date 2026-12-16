import SwiftUI
import SystemExtensions

let driverID = "com.alexbal.XeneonTouch.Driver"

final class Installer: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    @Published var status = "Idle"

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
        status = result == .completed ? "Done" : "Done, reboot needed"
    }
    func request(_ r: OSSystemExtensionRequest, didFailWithError error: Error) {
        status = "Failed: \(error.localizedDescription)"
    }
}

@main
struct XeneonTouchApp: App {
    @StateObject private var installer = Installer()
    var body: some Scene {
        WindowGroup("Xeneon Touch") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Xeneon Edge touch driver").font(.headline)
                HStack {
                    Button("Install driver") { installer.activate() }
                    Button("Remove driver") { installer.deactivate() }
                }
                Text(installer.status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            .padding(20)
            .frame(minWidth: 420)
        }
    }
}
