// Tests for App/Logic.swift. Build: see scripts/test.sh.
import Foundation
import CoreGraphics

var failures = 0
func check(_ c: Bool, _ what: String, line: Int = #line) { if !c { print("FAIL line \(line): \(what)"); failures += 1 } }

// Touch scale
check(TouchScale.permille(nativeW: 2560, nativeH: 720) == (1000, 1000), "native panel is 1:1")
check(TouchScale.permille(nativeW: 1920, nativeH: 1080) == (1333, 667), "USB-C EDID 1920x1080")
check(TouchScale.permille(nativeW: 0, nativeH: 0) == (1000, 1000), "unknown native mode")
check(TouchScale.permille(nativeW: 100_000, nativeH: 100) == (UInt64(XT_SCALE_MIN), UInt64(XT_SCALE_MAX)), "clamped to driver limits")

// Install step
func e(_ v: String, label: String? = nil, enabled: Bool = true, approval: Bool = false, uninstalling: Bool = false) -> ExtensionEntry {
    ExtensionEntry(bundleVersion: v, label: label, enabled: enabled, awaitingApproval: approval, uninstalling: uninstalling)
}
check(installStep(entries: [], bundledVersion: "10", runningLabel: nil, controllerPresent: true).step == .install, "nothing installed")
check(installStep(entries: [e("10", approval: true)], bundledVersion: "10", runningLabel: nil, controllerPresent: true).step == .approve, "awaiting approval")
check(installStep(entries: [e("9", label: "v1"), e("10", label: "v2")], bundledVersion: "10", runningLabel: "v2", controllerPresent: true).step == .restart, "two entries")
check(installStep(entries: [e("10"), e("9", uninstalling: true)], bundledVersion: "10", runningLabel: nil, controllerPresent: true).step == .restart, "old one uninstalling")
check(installStep(entries: [e("9", label: "v1")], bundledVersion: "10", runningLabel: "v1", controllerPresent: true).step == .update, "older installed")
check(installStep(entries: [e("10", label: "v2")], bundledVersion: "10", runningLabel: "v1", controllerPresent: true).step == .replug, "installed, old one running")
check(installStep(entries: [e("10", label: "v2")], bundledVersion: "10", runningLabel: nil, controllerPresent: false).step == .none, "no device to reconnect")
let ok = installStep(entries: [e("10", label: "v2")], bundledVersion: "10", runningLabel: "v2", controllerPresent: true)
check(ok.step == .none && ok.installedLabel == "v2", "up to date")
check(installStep(entries: [e("10")], bundledVersion: "10", runningLabel: "build 10", controllerPresent: true).installedLabel == "build 10", "unlabelled build")

// Health
check(overallHealth(recovery: .recovering(attempt: 1), xeneonPresent: true, placeholder: false, configured: true, touch: .multiTouch) == .attention, "recovering")
check(overallHealth(recovery: .idle, xeneonPresent: false, placeholder: false, configured: false, touch: .none) == .off, "nothing connected")
check(overallHealth(recovery: .idle, xeneonPresent: false, placeholder: true, configured: false, touch: .none) == .attention, "placeholder")
check(overallHealth(recovery: .recovered(at: Date()), xeneonPresent: true, placeholder: false, configured: true, touch: .singleTouch) == .ok, "all good")
check(overallHealth(recovery: .idle, xeneonPresent: true, placeholder: false, configured: true, touch: .waitingForDisplay) == .attention, "touch waiting")

// Bridge update
func offer(_ installed: String?, _ a: Int, _ bundled: String?, _ b: Int) -> BridgeOffer {
    bridgeOffer(installed: installed.map { BridgeFirmware(label: $0, build: a) }, bundled: bundled.map { BridgeFirmware(label: $0, build: b) })
}
check(offer("v0.2.2", 5000, "v0.2.3", 5000) == .update, "older release")
check(offer("v0.2.3", 5000, "v0.2.3", 5000) == .none, "same release")
check(offer("v0.3.0", 5000, "v0.2.9", 6000) == .bridgeIsNewer, "bridge newer than the app's")
check(offer("v0.2.10", 5000, "v0.10.0", 5000) == .update, "numeric, not text, comparison")
check(offer("dev-1234567", 5000, "dev-89abcde", 5001) == .update, "older dev build")
check(offer("dev-1234567", 5000, "dev-89abcde", 5000) == .update, "dev builds of the same hour")
check(offer("dev-1234567", 5001, "dev-89abcde", 5000) == .bridgeIsNewer, "newer dev build")
check(offer("dev-751cd59", 0x0102, "dev-89abcde", 5000) == .update, "before build numbers")
check(offer("v0.3.0", 5001, "dev-89abcde", 5000) == .bridgeIsNewer, "release newer than the dev app's")
check(offer(nil, 0, "v0.2.3", 5000) == .none, "no bridge")
check(offer("v0.2.3", 5000, nil, 0) == .none, "no bundled firmware")

// Menu bar icon
check(menuHealth(.ok, driverNeedsAction: false, touchSupportOff: false, bridgeNeedsAttention: false, dockElsewhere: false) == .ok, "all fine")
check(menuHealth(.ok, driverNeedsAction: true, touchSupportOff: false, bridgeNeedsAttention: false, dockElsewhere: false) == .attention, "driver update")
check(menuHealth(.ok, driverNeedsAction: false, touchSupportOff: false, bridgeNeedsAttention: true, dockElsewhere: false) == .attention, "bridge update")
check(menuHealth(.attention, driverNeedsAction: false, touchSupportOff: false, bridgeNeedsAttention: false, dockElsewhere: false) == .attention, "base attention")
check(menuHealth(.off, driverNeedsAction: false, touchSupportOff: true, bridgeNeedsAttention: false, dockElsewhere: false) == .off, "nothing connected")
check(menuHealth(.off, driverNeedsAction: true, touchSupportOff: false, bridgeNeedsAttention: false, dockElsewhere: false) == .attention, "driver to install, nothing connected")

// UF2
func uf2Block(_ addr: UInt32, family: UInt32 = UF2.rp2350ArmS, flags: UInt32 = 0x2000, fill: UInt8 = 0xAB) -> Data {
    var d = Data(count: 512)
    func put(_ v: UInt32, _ at: Int) { withUnsafeBytes(of: v.littleEndian) { d.replaceSubrange(at..<(at + 4), with: $0) } }
    put(0x0A32_4655, 0); put(0x9E5D_5157, 4); put(flags, 8); put(addr, 12); put(256, 16); put(family, 28); put(0x0AB1_6F30, 508)
    for i in 32..<288 { d[i] = fill }
    return d
}
let uf2File = uf2Block(0x10FF_FF00, family: 0xE48B_FF57, flags: 0xA000) + uf2Block(0x1000_1000, fill: 2) + uf2Block(0x1000_0000, fill: 1) + uf2Block(0x1000_0100)
let pages = try! UF2.pages(uf2File)
check(pages.map(\.address) == [0x1000_0000, 0x1000_0100, 0x1000_1000], "skips the absolute block, sorts by address")
check(pages[0].data == Data(repeating: 1, count: 256), "page data")
check(UF2.sectors(pages) == [0x1000_0000, 0x1000_1000], "sectors to erase")
check((try? UF2.pages(Data(count: 100))) == nil, "rejects non-UF2")
check((try? UF2.pages(uf2Block(0x2000_0000))) == nil, "rejects a block outside flash")
check((try? UF2.pages(uf2Block(0x1000_0000, family: 0x1234))) == nil, "no pages for another chip")

// Dock: free stretch of the main display's bottom edge (Cocoa coordinates: main at 0,0; Xeneon Edge below it)
let mainFrame = CGRect(x: 0, y: 0, width: 3840, height: 1620)
check(freeBottomEdge(main: mainFrame, others: []) == 0...3840, "nothing below")
check(freeBottomEdge(main: mainFrame, others: [CGRect(x: 795, y: -720, width: 2560, height: 720)]) == 0...795, "Xeneon Edge below, left gap wider")
check(freeBottomEdge(main: mainFrame, others: [CGRect(x: 0, y: -720, width: 3820, height: 720)]) == nil, "gap under 40 pt")
check(freeBottomEdge(main: mainFrame, others: [CGRect(x: 0, y: -720, width: 1000, height: 720), CGRect(x: 1500, y: -720, width: 2340, height: 720)]) == 1000...1500, "two below")
check(freeBottomEdge(main: mainFrame, others: [CGRect(x: 3840, y: 0, width: 1920, height: 1080)]) == 0...3840, "display beside, not below")
check(freeBottomEdge(main: mainFrame, others: [CGRect(x: 4000, y: -720, width: 2560, height: 720)]) == 0...3840, "below but not overlapping")

// Dock: when to bring it back
let base = DockReturnState(dockElsewhere: true, dockAtBottom: true, secondsSinceLastTry: 60, closeWatch: false,
                           buttonHeld: false, mouseIdle: true, failures: 0)
check(shouldBringDockBack(base), "idle, elsewhere")
var st = base; st.dockElsewhere = false; check(!shouldBringDockBack(st), "Dock already home")
st = base; st.dockAtBottom = false; check(!shouldBringDockBack(st), "Dock on the side")
st = base; st.mouseIdle = false; check(!shouldBringDockBack(st), "mouse in use")
st = base; st.mouseIdle = false; st.closeWatch = true; check(shouldBringDockBack(st), "close watch ignores movement")
st = base; st.closeWatch = true; st.buttonHeld = true; check(!shouldBringDockBack(st), "never during a drag")
st = base; st.secondsSinceLastTry = 5; check(!shouldBringDockBack(st), "retry gap")
st = base; st.failures = 3; check(!shouldBringDockBack(st), "gives up after 3 failures")

// Display registry names
check(displayIDPrefix(vendor: 0x0E58, product: 0xED00) == "0E5800ED", "Xeneon Edge prefix")
check(displayIDPrefix(vendor: 0x4F2E, product: 0x3000) == "4F2E0030", "placeholder prefix")
check(displayIDPrefix(vendor: 0x1E6D, product: 0x7861) == "1E6D6178", "LG prefix")
check(controllerName(fromServiceParent: "dispext2:dcpav-service-epic:0") == "dispext2", "AV service parent")
check(controllerName(fromServiceParent: "AFKEPInterfaceServiceKextV2") == nil, "other parent")
check(controllerName(fromRegistryPath: "IOService:/AppleARMPE/arm-io@10F00000/AppleSoCIO/dispext2@0/IOMobileFramebufferShim") == "dispext2", "framebuffer path")
check(controllerName(fromRegistryPath: "IOService:/AppleARMPE/arm-io@10F00000/AppleSoCIO/disp0@88000000/IOMobileFramebufferShim") == "disp0", "built-in path")
check(controllerName(fromRegistryPath: "IOService:/AppleARMPE/arm-io@10F00000/AppleSoCIO/dispext0-expert@B23AC058/x") == nil, "not a controller node")

// More bridge update and UF2 cases
check(offer("v0.2.9", 0, "v0.2.10", 0) == .update, "v0.2.10 newer than v0.2.9")
check(offer("v0.2.10", 0, "v0.2.9", 0) == .bridgeIsNewer, "v0.2.9 older than v0.2.10")
check((try? UF2.pages(uf2Block(0x1000_0000, flags: 0x2001))) == nil, "not-main-flash block only: no pages")
check((try? UF2.pages(Data(count: 513))) == nil, "size not a multiple of 512")
check((try? UF2.pages(uf2Block(0x10FF_FF80))) == nil, "page running past the end of flash")

// Screen controls: requests and reports as in the USB recording of iCUE
func report(_ start: [UInt8]) -> [UInt8] { start + [UInt8](repeating: 0, count: 64 - start.count) }
let defaults = Dictionary(uniqueKeysWithValues: ScreenSetting.allCases.map { ($0, $0.defaultValue) })
check(ControlRequest.readSettings.bytes == report([1, 0x0E]), "read settings")
check(ControlRequest.readPosition.bytes == report([1, 0x11]), "read position")
check(ControlRequest.write(.backlight, 60).bytes == report([1, 0x0F, 0, 0, 0, 0, 2, 0, 60]), "write backlight")
check(ControlRequest.write(.contrast, 50).bytes == report([1, 0x0F, 0, 0, 0, 0, 2, 1, 50]), "write contrast")
check(ControlRequest.write(.brightness, 50).bytes == report([1, 0x0F, 0, 0, 0, 0, 2, 2, 50]), "write brightness")
check(ControlRequest.write(.red, 151).bytes == report([1, 0x0F, 0, 0, 0, 0, 3, 1, 151]), "write red")
check(ControlRequest.write(.blue, 999).bytes[8] == 255, "clamped")
check(ControlRequest.write(.backlight, 0).bytes[8] == 10, "never too dark to see")
check(ControlReport(report([1, 0x0E, 0, 0, 0, 0x1D, 50, 95, 50, 151, 127, 139])) == .settings(defaults), "settings reply")
check(ControlReport(report([1, 0x0E, 0, 0, 0, 0x1D, 200, 95, 50, 151, 127, 139])) == nil, "setting out of range")
check(ControlReport([1, 0x0E]) == nil, "short report")
check(ControlReport(report([1, 0x11, 0, 0, 0, 2, 0, 3])) == .position(3), "position")
check(ControlReport(report([1, 0x11, 0, 0, 0, 2, 0, 4])) == nil, "unknown position")
let written = ControlReport(report([1, 0x0F, 0x0F, 0, 0, 2, 2, 1, 60]))!
check(ControlRequest.write(.backlight, 60).isAnswered(by: written), "write answered")
check(!ControlRequest.write(.backlight, 61).isAnswered(by: written), "another value")
check(!ControlRequest.write(.red, 60).isAnswered(by: written), "another group")

var q = ControlQueue()
q.add(.write(.red, 1))
check(q.next() == .write(.red, 1), "first value at once")
for v in 2...90 { q.add(.write(.red, v)) }
q.add(.readSettings); q.add(.readSettings)
check(q.next() == nil, "one request at a time")
q.finish(); check(q.next() == .write(.red, 90), "only the newest value")
q.finish(); check(q.next() == .readSettings, "reads after writes")
q.finish(); check(q.next() == nil, "same read once")

// Update check
func release(_ tag: String, _ asset: String, draft: Bool = false, published: String = "2027-01-01T00:00:00Z") -> String {
    #"{"tag_name":"\#(tag)","draft":\#(draft),"published_at":"\#(published)","assets":[{"name":"xeneon_bridge.uf2","digest":null},{"name":"\#(asset)","digest":"sha256:ab12"}]}"#
}
func newest(_ releases: String..., dev: Bool = false) -> AvailableUpdate? { try! Updates.newest(Data("[\(releases.joined(separator: ","))]".utf8), devBuilds: dev) }
let found = newest(release("v0.2.9", "XeneonTouch-0.2.9.zip"), release("v0.2.10", "XeneonTouch-0.2.10.zip"), release("mac-dev-1a2b3c4", "XeneonTouch-dev-1a2b3c4.zip"))
check(found == AvailableUpdate(label: "v0.2.10", tag: "v0.2.10", asset: "XeneonTouch-0.2.10.zip", sha256: "ab12"), "newest release by number")
check(found?.download.absoluteString == "https://github.com/scyto/xeneon-touch/releases/download/v0.2.10/XeneonTouch-0.2.10.zip", "where to get it")
check(newest(release("v0.3.0", "XeneonTouch-Windows-0.3.0.zip")) == nil, "release without the Mac app")
check(newest(release("v0.3.0", "XeneonTouch-0.3.0.zip", draft: true)) == nil, "drafts don't count")
check(newest(release("mac-dev-1a2b3c4", "XeneonTouch-dev-1a2b3c4.zip"),
             release("mac-dev-2222222", "XeneonTouch-dev-2222222.zip", published: "2027-01-02T00:00:00Z"),
             release("windows-dev-3333333", "XeneonTouch-Windows-dev-3333333.zip", published: "2027-01-03T00:00:00Z"),
             release("v0.3.0", "XeneonTouch-0.3.0.zip", published: "2027-01-04T00:00:00Z"), dev: true)?.label == "dev-2222222", "newest dev build of the Mac app")
check(newest(release("mac-dev-../../x", "XeneonTouch-dev-../../x.zip"), dev: true) == nil, "not a commit")
check(Updates.gitRef("dev-1a2b3c4-dirty") == "1a2b3c4" && Updates.gitRef("v0.2.10") == "v0.2.10", "what to compare")
check(try! Updates.hasCommit(Data(#"{"status":"behind"}"#.utf8)) && !Updates.hasCommit(Data(#"{"status":"ahead"}"#.utf8)), "comparison")
check(releaseVersion("v1.2") == nil && releaseVersion("v1..2.3") == nil && releaseVersion("dev-1a2b3c4") == nil, "not a release")

print("app logic: \(failures == 0 ? "ok" : "FAILED")")
exit(failures == 0 ? 0 : 1)
