// Prints which HID input reports the Xeneon touch controller (27c0:0859) sends.
// Usage: hidwatch <seconds>
import Foundation
import IOKit.hid

let seconds = Double(CommandLine.arguments.dropFirst().first ?? "20") ?? 20
let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: 0x27c0, kIOHIDProductIDKey: 0x0859] as CFDictionary)
let openRet = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
print("open: 0x\(String(openRet, radix: 16))")

var counts: [String: Int] = [:]
var shown: [String: Int] = [:]
var buffers: [UnsafeMutablePointer<UInt8>] = []

if let devs = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> {
    for d in devs {
        let page = IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsagePageKey as CFString) as? Int ?? -1
        let usage = IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsageKey as CFString) as? Int ?? -1
        let maxIn = IOHIDDeviceGetProperty(d, kIOHIDMaxInputReportSizeKey as CFString) as? Int ?? 64
        print("interface page \(page) usage \(usage) maxInput \(maxIn)")
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: max(maxIn, 64))
        buffers.append(buf)
        let tag = UnsafeMutableRawPointer(bitPattern: (page << 16) | usage)
        IOHIDDeviceRegisterInputReportCallback(d, buf, max(maxIn, 64), { ctx, _, _, _, rid, rpt, len in
            let pu = Int(bitPattern: ctx)
            let key = "if \(pu >> 16)/\(pu & 0xffff) id 0x\(String(rid, radix: 16)) len \(len)"
            counts[key, default: 0] += 1
            if shown[key, default: 0] < 3 {
                shown[key, default: 0] += 1
                let bytes = (0..<min(len, 24)).map { String(format: "%02x", rpt[$0]) }.joined(separator: " ")
                print("\(key): \(bytes)")
            }
        }, tag)
    }
}
IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
CFRunLoopRunInMode(.defaultMode, seconds, false)
print("--- totals")
for (k, v) in counts.sorted(by: { $0.key < $1.key }) { print("\(k): \(v)") }
