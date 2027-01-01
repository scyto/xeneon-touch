import AppKit
import IOKit
import IOKit.serial

// Installs the bridge firmware bundled with the app (issues 6 and 7):
//  1. sends BOOT then UPDATE to the bridge's serial port, which arms an update and pauses touch (firmware before
//     UPDATE existed only knows BOOT and enters the bootloader with its drive; newer firmware enters it without);
//  2. asks, on the Xeneon Edge itself, for four fingers held still for 3 s (the bridge sees them, the Mac can't fake
//     them) within 15 s;
//  3. writes the firmware over the bootloader's PICOBOOT interface, verifies it and restarts the board (falls back to
//     copying onto the RP2350 drive if PICOBOOT fails and a drive is there);
//  4. waits for the bridge to come back with the new version.
final class BridgeUpdater: ObservableObject {
    static let shared = BridgeUpdater()

    enum State: Equatable {
        case idle
        case waitingForHold(secondsLeft: Int)
        case installing
        case restarting
        case done(String)
        case failed(String)

        var message: String {
            switch self {
            case .idle: return ""
            case .waitingForHold(let s): return "Hold \(BridgeUpdater.fingers) fingers still on the Xeneon Edge for 3 s (\(s) s left)."
            case .installing: return "Installing the firmware…"
            case .restarting: return "Waiting for the bridge to restart…"
            case .done(let v): return "Bridge firmware updated to \(v)."
            case .failed(let m): return m
            }
        }
    }

    @Published private(set) var state: State = .idle
    var busy: Bool { switch state { case .waitingForHold, .installing, .restarting: return true; default: return false } }

    static let bundledFirmware = Bundle.main.url(forResource: "xeneon_bridge", withExtension: "uf2")
    // Its label and build number, one per line (bridge/build.sh).
    static let bundled: BridgeFirmware? = {
        guard let url = Bundle.main.url(forResource: "xeneon_bridge", withExtension: "version"),
              let lines = (try? String(contentsOf: url, encoding: .utf8))?.split(whereSeparator: \.isNewline), let label = lines.first else { return nil }
        return BridgeFirmware(label: String(label), build: lines.count > 1 ? Int(lines[1]) ?? 0 : 0)
    }()
    static var bundledVersion: String? { bundled?.label }

    // How many fingers the connected bridge asks for: its firmware counts them, and older firmware wants five. Kept for
    // when the bridge has gone to its bootloader.
    static private(set) var fingers = "four"
    static func readFingers() {
        guard let bridge = Versions.bridgeFirmware() else { return }
        fingers = bridge.build >= Int(XT_BRIDGE_REVISION) ? "four" : "five"
    }

    private static let armSeconds = 15.0          // matches BOOT_ARM_MS in the firmware
    private var timer: Timer?
    private var startedAt = Date()
    private var phaseStarted = Date()
    private let prompt = HoldPrompt()
    private var existingBootloaders: Set<UInt64> = []   // boards already in their bootloader: never written to

    func start() {
        guard !busy else { return }
        guard let firmware = Self.bundledFirmware, let version = Self.bundledVersion else {
            state = .failed("This build of the app has no bridge firmware bundled."); return
        }
        guard let port = Self.bridgeSerialPort() else { state = .failed("Couldn't find the bridge's serial port. Is it connected?"); return }
        guard Self.write("BOOT\nUPDATE\n", to: port) else { state = .failed("Couldn't write to \(port).") ; return }
        // Anything already in its bootloader now isn't the bridge's response to this update; ignore it.
        existingBootloaders = Picoboot.bootloaderIDs()
        Self.readFingers()
        startedAt = Date()
        state = .waitingForHold(secondsLeft: Int(Self.armSeconds))
        prompt.show(onCancel: { [weak self] in
            guard let self, case .waitingForHold = self.state else { return }   // never stop half way through flashing
            self.finish(.failed("Cancelled. Touch comes back within 15 s."))
        })
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick(firmware, version) }
    }

    // The bridge is already in its bootloader (someone held BOOT, or an earlier update stopped half way): install
    // straight away. Getting there needed a person, so no hold is asked for.
    // Offered only when exactly one board is in its bootloader and the bridge isn't connected as itself, so the
    // board in update mode is the bridge.
    // It must also be on the USB port where the bridge was last seen, so an unrelated RP2350 board someone plugged in
    // with BOOTSEL held is never offered.
    static var canInstallNow: Bool {
        guard bundledVersion != nil, !IOKitLookup.bridgePresent, let known = lastBridgePort else { return false }
        let boards = Picoboot.bootloaderDevices()
        defer { boards.forEach { IOObjectRelease($0) } }
        return boards.count == 1 && IOKitLookup.locationID(boards[0]) == known
    }

    // The bridge's USB port, remembered whenever it is seen (Versions.bridgeFirmware() records it).
    private static let portKey = "BridgeUSBLocationID"
    static var lastBridgePort: Int? {
        get { UserDefaults.standard.object(forKey: portKey) as? Int }
        set { UserDefaults.standard.set(newValue, forKey: portKey) }
    }

    func installNow() {
        guard !busy, Self.canInstallNow, let firmware = Self.bundledFirmware, let version = Self.bundledVersion else { return }
        state = .installing
        DispatchQueue.global().async {
            let err = Self.install(firmware, excluding: [], progress: { _ in })
            DispatchQueue.main.async {
                if let err { self.state = .failed(err); return }
                self.startRestartWatch(firmware, version)
            }
        }
    }

    private func startRestartWatch(_ firmware: URL, _ version: String) {
        phaseStarted = Date()
        state = .restarting
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in self.tick(firmware, version) }   // shared instance
    }

    // Called after an update ends, so the app refreshes its status (set by the app model).
    var onFinish: (() -> Void)?

    private func tick(_ firmware: URL, _ version: String) {
        switch state {
        case .waitingForHold:
            let excluded = existingBootloaders
            if Self.picobootPresent(excluding: excluded) || (excluded.isEmpty && Self.bootloaderVolume() != nil) {
                state = .installing
                timer?.invalidate(); timer = nil   // nothing to poll while installing
                prompt.update("Installing the firmware…", detail: "Don't unplug the bridge.")
                prompt.setCancelEnabled(false)
                DispatchQueue.global().async {
                    let err = Self.install(firmware, excluding: excluded, progress: { p in
                        DispatchQueue.main.async { self.prompt.update("Installing the firmware…", detail: "\(Int(p * 100))%  Don't unplug the bridge.") }
                    })
                    DispatchQueue.main.async {
                        if let err { self.finish(.failed(err)); return }
                        self.prompt.update("Restarting the bridge…", detail: "")
                        self.startRestartWatch(firmware, version)
                    }
                }
                return
            }
            let elapsed = Date().timeIntervalSince(startedAt)
            // Allow a few seconds past the window for the drive to mount after a hold that finished at the end.
            let bootloaderUp = !Picoboot.bootloaderIDs().subtracting(existingBootloaders).isEmpty
            if elapsed > Self.armSeconds + (bootloaderUp ? 15 : 1) {
                finish(.failed(bootloaderUp ? "The bridge is in update mode but the firmware couldn't be installed. Click Install to try again."
                                            : "The hold wasn't seen in time. Touch is back; try again."))
                return
            }
            let left = max(0, Int((Self.armSeconds - elapsed).rounded(.up)))
            state = bootloaderUp ? .waitingForHold(secondsLeft: 0) : .waitingForHold(secondsLeft: left)
            prompt.update("Hold \(Self.fingers) fingers still on this screen for 3 seconds",
                          detail: bootloaderUp ? "Got it. Waiting for the bridge's drive…" : "Touch is paused while the bridge waits. \(left) s left.")
        case .restarting:
            if Versions.bridgeFirmware()?.label == version { finish(.done(version)); return }
            if Date().timeIntervalSince(phaseStarted) > 30 {
                finish(.failed("The bridge didn't come back with \(version). Check it's plugged in, or copy xeneon_bridge.uf2 by hand."))
            }
        default:
            break
        }
    }

    static func picobootPresent(excluding: Set<UInt64> = []) -> Bool {
        let s = Picoboot.interfaceService(excluding: excluding)
        if s != 0 { IOObjectRelease(s) }
        return s != 0
    }

    // PICOBOOT first; the drive copy only as a fallback. Returns an error message, or nil on success.
    private static func install(_ firmware: URL, excluding: Set<UInt64>, progress: @escaping (Double) -> Void) -> String? {
        var picobootError = ""
        // The interface can take a moment to appear after the bootloader's USB device does.
        for _ in 0..<20 where !picobootPresent(excluding: excluding) { Thread.sleep(forTimeInterval: 0.25) }
        do {
            let pages = try UF2.pages(try Data(contentsOf: firmware))
            try Picoboot(excluding: excluding).install(pages, progress: progress)
            return nil
        } catch {
            picobootError = "\(error)"
        }
        // The drive can't be tied to a particular board, so only fall back to it when no other board was in its
        // bootloader before the update started.
        guard excluding.isEmpty, let volume = bootloaderVolume() else { return "Install failed: \(picobootError)" }
        do {
            try FileManager.default.copyItem(at: firmware, to: volume.appendingPathComponent(firmware.lastPathComponent))
        } catch {
            // The bootloader restarts the board as soon as the file is written, which can surface as an error.
            if bootloaderVolume() != nil { return "Install failed: \(picobootError); copy failed: \(error.localizedDescription)" }
        }
        return nil
    }

    private func finish(_ s: State) {
        timer?.invalidate(); timer = nil
        prompt.close()
        state = s
        onFinish?()
    }

    // The bridge's CDC serial port (/dev/cu.usbmodem…), found under its USB device.
    static func bridgeSerialPort() -> String? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOSerialBSDServiceValue), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            let opts = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
            let vid = IORegistryEntrySearchCFProperty(s, kIOServicePlane, "idVendor" as CFString, nil, opts) as? Int
            let pid = IORegistryEntrySearchCFProperty(s, kIOServicePlane, "idProduct" as CFString, nil, opts) as? Int
            guard IOKitLookup.isBridge(vid: vid, pid: pid) else { continue }
            if let path = IOKitLookup.stringProperty(s, kIOCalloutDeviceKey) { return path }
        }
        return nil
    }

    static func write(_ text: String, to path: String) -> Bool {
        let fd = open(path, O_WRONLY | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let bytes = Array(text.utf8)
        return Darwin.write(fd, bytes, bytes.count) == bytes.count
    }

    // The RP2350 bootloader's drive: a volume named RP2350 with INFO_UF2.TXT naming an RP2350. Only that volume is
    // opened, so other removable drives are never read.
    static func bootloaderVolume() -> URL? {
        let keys: [URLResourceKey] = [.volumeNameKey]
        for v in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [] {
            guard (try? v.resourceValues(forKeys: Set(keys)))?.volumeName == "RP2350" else { continue }
            let info = v.appendingPathComponent("INFO_UF2.TXT")
            if let text = try? String(contentsOf: info, encoding: .utf8), text.contains("RP2350") { return v }
        }
        return nil
    }
}

// Full-screen prompt on the Xeneon Edge while the bridge waits for the hold. Touch is paused then, so it is read
// and dismissed with the mouse.
private final class HoldPrompt {
    private var window: NSWindow?
    private var title = NSTextField(labelWithString: "")
    private var detail = NSTextField(labelWithString: "")
    private var onCancel: (() -> Void)?
    private var cancelButton: NSButton?

    func show(onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
        let screen = TouchTest.xeneonScreen() ?? NSScreen.main!
        let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
        w.level = .floating
        w.isReleasedWhenClosed = false
        w.backgroundColor = .black
        let v = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        title.font = .systemFont(ofSize: 34, weight: .semibold); title.textColor = .white; title.alignment = .center
        detail.font = .systemFont(ofSize: 20); detail.textColor = .lightGray; detail.alignment = .center
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelled))
        cancelButton = cancel
        let stack = NSStackView(views: [title, detail, cancel])
        stack.orientation = .vertical; stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: v.centerXAnchor),
                                     stack.centerYAnchor.constraint(equalTo: v.centerYAnchor)])
        w.contentView = v
        w.setFrame(screen.frame, display: true)
        w.orderFrontRegardless()
        window = w
    }

    func update(_ t: String, detail d: String) { title.stringValue = t; detail.stringValue = d }
    // Once flashing starts, stopping half way would leave the bridge without firmware.
    func setCancelEnabled(_ on: Bool) { cancelButton?.isHidden = !on }
    func close() { window?.orderOut(nil); window = nil }
    @objc private func cancelled() { onCancel?() }
}
