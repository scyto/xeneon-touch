import AppKit
import OSLog
import UserNotifications

private let log = Logger(subsystem: "com.alexbal.XeneonTouch", category: "updates")

// Looks for a newer version at start and once a day, and says so in the menu and once as a notification.
final class UpdateChecker: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = UpdateChecker()

    private static let enabledKey = "CheckForUpdates", devKey = "CheckForDevBuilds", notifiedKey = "NotifiedUpdate"
    private static let category = "update", updateAction = "update"
    private static let interval: TimeInterval = 24 * 3600, retry: TimeInterval = 3600

    @Published private(set) var available: AvailableUpdate?
    @Published private(set) var installing = false
    @Published private(set) var status = ""
    @Published private(set) var checking = false
    @Published var enabled = UserDefaults.standard.object(forKey: UpdateChecker.enabledKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            if enabled { check() }
        }
    }
    // For testing: looks for builds of the dev branch instead of releases. Five clicks on the version in the menu switch it.
    @Published private(set) var devBuilds = UserDefaults.standard.bool(forKey: UpdateChecker.devKey)

    private var next = Date.distantPast
    private var timer: Timer?
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForResource = 30
        c.httpAdditionalHeaders = ["User-Agent": "XeneonTouch", "Accept": "application/vnd.github+json"]
        return URLSession(configuration: c)
    }()

    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [
            UNNotificationAction(identifier: Self.updateAction, title: "Update")], intentIdentifiers: [])])
        // Every few minutes, because a timer stands still while the Mac sleeps.
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.checkIfDue() }
        checkIfDue()
    }

    private func checkIfDue() { if enabled && !installing && Date() >= next { check() } }

    func toggleDevBuilds() {
        devBuilds.toggle()
        UserDefaults.standard.set(devBuilds, forKey: Self.devKey)
        log.notice("dev build checks \(self.devBuilds ? "on" : "off", privacy: .public)")
        available = nil
        check()
    }

    func check() {
        guard !checking, !installing else { return }
        checking = true
        status = "Checking…"
        let dev = devBuilds
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        Task {
            let result: Result<AvailableUpdate?, Error>
            do { result = .success(try await Updates.find(label: Installer.appLabel, version: version, devBuilds: dev, get: self.get)) }
            catch { result = .failure(error) }
            await MainActor.run { self.finish(result, dev: dev) }
        }
    }

    private func finish(_ result: Result<AvailableUpdate?, Error>, dev: Bool) {
        checking = false
        if dev != devBuilds { return check() }   // switched meanwhile
        switch result {
        case .success(let found):
            next = Date() + Self.interval
            available = found
            status = found.map { "\($0.label) is available." } ?? "No newer \(dev ? "dev build" : "release")."
            if let found { notify(found.label) }
        case .failure(let error):
            next = Date() + Self.retry
            status = "Couldn't check: \(error.localizedDescription)"
        }
        log.notice("update check (\(dev ? "dev builds" : "releases", privacy: .public)): \(self.status, privacy: .public)")
    }

    private func get(_ path: String) async throws -> Data? {
        let (data, response) = try await session.data(from: URL(string: Updates.api + path)!)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 404: return nil
        case let code: throw NSError(domain: "GitHub", code: code ?? 0, userInfo: [NSLocalizedDescriptionKey: "GitHub answered \(code ?? 0)."])
        }
    }

    func openPage() {
        NSWorkspace.shared.open(available?.page ?? Updates.page)
    }

    // Downloads the newer version, replaces this app and restarts it.
    func install() {
        guard let update = available, !installing, !checking, !notNow() else { return }
        installing = true
        status = "Downloading \(update.label)…"
        log.notice("updating to \(update.label, privacy: .public)")
        Task {
            let result: Result<UpdateInstaller.Prepared, Error>
            do { result = .success(try await UpdateInstaller.prepare(update)) } catch { result = .failure(error) }
            await MainActor.run {
                self.installing = false
                do {
                    let new = try result.get()
                    guard !self.notNow() else { try? FileManager.default.removeItem(at: new.folder); return }
                    log.notice("replacing the app with \(update.label, privacy: .public)")
                    try UpdateInstaller.swapAndRestart(new)
                } catch {
                    self.status = "The update didn't work. \(error.localizedDescription)"
                    log.error("update: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    // Restarting the app halfway through these could leave the Xeneon Edge without a picture, or the bridge without firmware.
    private func notNow() -> Bool {
        var recovering = false
        if case .recovering = AppModel.shared.agent.recovery { recovering = true }
        guard recovering || BridgeUpdater.shared.busy else { return false }
        status = "Try again once the \(recovering ? "HDMI recovery" : "bridge update") has finished."
        return true
    }

    // Once per version. macOS asks the user to allow notifications the first time there is one.
    private func notify(_ label: String) {
        guard UserDefaults.standard.string(forKey: Self.notifiedKey) != label else { return }
        UserDefaults.standard.set(label, forKey: Self.notifiedKey)
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { allowed, _ in
            guard allowed else { log.notice("notifications aren't allowed"); return }
            let content = UNMutableNotificationContent()
            content.title = "Xeneon Touch \(label) is available"
            content.body = "Update from the app's menu, or click to see the release."
            content.categoryIdentifier = Self.category
            center.add(UNNotificationRequest(identifier: "update", content: content, trigger: nil)) { error in
                if let error { log.error("notification: \(error.localizedDescription, privacy: .public)") }
            }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) { done([.banner, .list]) }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        DispatchQueue.main.async {
            // A notification from before a restart: nothing has been found yet, so that opens the list of releases.
            if response.actionIdentifier == Self.updateAction, self.available != nil { self.install() }
            else if response.actionIdentifier != UNNotificationDismissActionIdentifier { self.openPage() }
            done()
        }
    }
}
