// Tests for App/Logic.swift. Build: see scripts/test.sh.
import Foundation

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
check(bridgeUpdateAvailable(installed: "v0.2.2", bundled: "v0.2.3"), "older release")
check(!bridgeUpdateAvailable(installed: "v0.2.3", bundled: "v0.2.3"), "same release")
check(!bridgeUpdateAvailable(installed: "v0.3.0", bundled: "v0.2.9"), "bridge newer than the app's")
check(bridgeUpdateAvailable(installed: "v0.2.10", bundled: "v0.10.0"), "numeric, not text, comparison")
check(bridgeUpdateAvailable(installed: "dev-1234567", bundled: "dev-89abcde"), "dev builds differ")
check(bridgeUpdateAvailable(installed: "v0.2.3", bundled: "dev-89abcde"), "dev app, release bridge")
check(!bridgeUpdateAvailable(installed: nil, bundled: "v0.2.3"), "no bridge")
check(!bridgeUpdateAvailable(installed: "v0.2.3", bundled: nil), "no bundled firmware")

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

print("app logic: \(failures == 0 ? "ok" : "FAILED")")
exit(failures == 0 ? 0 : 1)
