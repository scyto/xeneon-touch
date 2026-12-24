import Foundation
import IOKit
import IOUSBHost

// Client for the RP2350 boot ROM's PICOBOOT interface (the protocol picotool uses; see the pico-sdk's
// boot/picoboot.h). It writes the bridge firmware straight to flash: no drive, so no Finder prompt or eject warning.
// The boot ROM can't be overwritten, so a failed write leaves the board recoverable with the BOOT button.
final class Picoboot {
    enum Failure: Error, CustomStringConvertible {
        case notFound, noEndpoints, transfer(String, Error), short(String), verify(UInt32)
        var description: String {
            switch self {
            case .notFound: return "The bridge's bootloader interface isn't there."
            case .noEndpoints: return "The bootloader interface has no bulk endpoints."
            case .transfer(let what, let e): return "\(what) failed: \(e.localizedDescription)"
            case .short(let what): return "\(what): short transfer."
            case .verify(let a): return String(format: "Verification failed at 0x%08x.", a)
            }
        }
    }

    private enum Cmd: UInt8 { case exclusive = 0x01, erase = 0x03, read = 0x84, write = 0x05, reboot2 = 0x0A }
    private static let magic: UInt32 = 0x431F_D10B

    private let iface: IOUSBHostInterface
    private let pipeOut: IOUSBHostPipe
    private let pipeIn: IOUSBHostPipe
    private var token: UInt32 = 1

    // The PICOBOOT interface (vendor class) of an RP2350 in its bootloader, if present. The caller releases it.
    // (USB interfaces only match certain key combinations, so look through the bootloader device's children.)
    // excluding: registry entry IDs of bootloader devices to ignore (boards that were already in their bootloader
    // before this update started, which may not be the bridge).
    static func interfaceService(excluding: Set<UInt64> = []) -> io_service_t {
        for dev in bootloaderDevices() {
            defer { IOObjectRelease(dev) }
            guard !excluding.contains(entryID(dev)) else { continue }
            var it: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(dev, kIOServicePlane, &it) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(it) }
            while case let c = IOIteratorNext(it), c != 0 {
                if IOObjectConformsTo(c, "IOUSBHostInterface") != 0,
                   (IORegistryEntryCreateCFProperty(c, "bInterfaceClass" as CFString, nil, 0)?.takeRetainedValue() as? Int) == 0xFF {
                    return c
                }
                IOObjectRelease(c)
            }
        }
        return 0
    }

    // Every RP2350 in its bootloader. The caller releases each.
    static func bootloaderDevices() -> [io_service_t] {
        var it: io_iterator_t = 0
        let m = IOKitLookup.usbMatching(vid: IOKitLookup.bridgeBootloader.vid, pid: IOKitLookup.bridgeBootloader.pid)
        guard IOServiceGetMatchingServices(kIOMainPortDefault, m, &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [io_service_t] = []
        while case let d = IOIteratorNext(it), d != 0 { out.append(d) }
        return out
    }

    static func bootloaderIDs() -> Set<UInt64> {
        Set(bootloaderDevices().map { d in defer { IOObjectRelease(d) }; return entryID(d) })
    }

    static func entryID(_ s: io_registry_entry_t) -> UInt64 {
        var id: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(s, &id)
        return id
    }

    init(excluding: Set<UInt64> = []) throws {
        let s = Self.interfaceService(excluding: excluding)
        guard s != 0 else { throw Failure.notFound }
        do { iface = try IOUSBHostInterface(__ioService: s, options: [], queue: nil, interestHandler: nil) }
        catch { IOObjectRelease(s); throw Failure.transfer("Opening the bootloader", error) }
        var outAddr: UInt8 = 0, inAddr: UInt8 = 0
        let config = iface.configurationDescriptor
        var cur: UnsafePointer<IOUSBDescriptorHeader>? = nil
        while let ep = IOUSBGetNextEndpointDescriptor(config, iface.interfaceDescriptor, cur) {
            if ep.pointee.bmAttributes & 0x03 == 0x02 {   // bulk
                if ep.pointee.bEndpointAddress & 0x80 != 0 { inAddr = ep.pointee.bEndpointAddress } else { outAddr = ep.pointee.bEndpointAddress }
            }
            cur = UnsafeRawPointer(ep).assumingMemoryBound(to: IOUSBDescriptorHeader.self)
        }
        guard outAddr != 0, inAddr != 0 else { iface.destroy(); throw Failure.noEndpoints }
        do {
            pipeOut = try iface.copyPipe(withAddress: Int(outAddr))
            pipeIn = try iface.copyPipe(withAddress: Int(inAddr))
        } catch { iface.destroy(); throw Failure.transfer("Opening the bootloader endpoints", error) }
    }

    deinit { iface.destroy() }

    // One command: 32-byte header out, optional data phase, then a zero-length acknowledgement the other way.
    @discardableResult
    private func command(_ cmd: Cmd, _ what: String, args: [UInt32] = [], argBytes: Int? = nil,
                         transferLength: Int = 0, out: Data? = nil) throws -> Data {
        try send(pipeOut, NSMutableData(data: header(cmd, args: args, argBytes: argBytes, transferLength: transferLength)),
                 32, "\(what) (command)")
        var result = Data()
        let isIn = cmd.rawValue & 0x80 != 0
        if transferLength > 0 {
            if isIn {
                let buf = NSMutableData(length: transferLength)!
                try send(pipeIn, buf, transferLength, "\(what) (data)")
                result = buf as Data
            } else {
                try send(pipeOut, NSMutableData(data: out ?? Data()), transferLength, "\(what) (data)")
            }
        }
        try send(isIn ? pipeOut : pipeIn, NSMutableData(), 0, "\(what) (acknowledgement)")
        return result
    }

    // The 32-byte command header (boot/picoboot.h `struct picoboot_cmd`), little endian.
    private func header(_ cmd: Cmd, args: [UInt32], argBytes: Int? = nil, transferLength: Int = 0) -> Data {
        var h = Data(count: 32)
        func put(_ v: UInt32, _ at: Int) { withUnsafeBytes(of: v.littleEndian) { h.replaceSubrange(at..<(at + 4), with: $0) } }
        put(Self.magic, 0); put(token, 4); token &+= 1
        h[8] = cmd.rawValue
        h[9] = UInt8(argBytes ?? args.count * 4)
        put(UInt32(transferLength), 12)
        for (i, a) in args.enumerated() { put(a, 16 + i * 4) }
        return h
    }

    private func send(_ pipe: IOUSBHostPipe, _ data: NSMutableData, _ expected: Int, _ what: String) throws {
        var n = 0
        do { try pipe.__sendIORequest(with: data, bytesTransferred: &n, completionTimeout: 10) }
        catch { throw Failure.transfer(what, error) }
        if n != expected { throw Failure.short(what) }
    }

    // Erases, writes and verifies the pages, then restarts the board into the new firmware.
    func install(_ pages: [UF2.Page], progress: (Double) -> Void) throws {
        // Exclusive access, and eject the RP2350 drive if this bootloader shows one (older bridge firmware enters it
        // with the drive), so macOS sees it leave cleanly before the restart.
        try command(.exclusive, "Exclusive access", args: [2], argBytes: 1)
        let sectors = UF2.sectors(pages)
        let total = Double(sectors.count + pages.count * 2)
        var done = 0.0
        for s in sectors {
            try command(.erase, "Erase", args: [s, UF2.sectorSize])
            done += 1; progress(done / total)
        }
        for p in pages {
            try command(.write, "Write", args: [p.address, UInt32(p.data.count)], transferLength: p.data.count, out: p.data)
            done += 1; progress(done / total)
        }
        for p in pages {
            let back = try command(.read, "Read back", args: [p.address, UInt32(p.data.count)], transferLength: p.data.count)
            if back != p.data { throw Failure.verify(p.address) }
            done += 1; progress(done / total)
        }
        // REBOOT2: normal boot after 500 ms. The board drops off USB, so don't wait for an acknowledgement.
        try send(pipeOut, NSMutableData(data: header(.reboot2, args: [0, 500, 0, 0])), 32, "Restart")
    }
}
