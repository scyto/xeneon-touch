import Foundation

// Reads a UF2 file into the flash pages to write. Plain Foundation, so tests/swift checks it.
enum UF2 {
    static let rp2350ArmS: UInt32 = 0xE48B_FF59
    static let flashStart: UInt32 = 0x1000_0000
    static let flashEnd: UInt32 = 0x1100_0000
    static let pageSize = 256
    static let sectorSize: UInt32 = 4096

    struct Page: Equatable { let address: UInt32; let data: Data }

    enum Failure: Error, Equatable { case notUF2(block: Int), badBlock(block: Int), empty }

    // Pages for the RP2350 (Arm, secure) image, sorted by address. Other blocks are skipped, such as the
    // "absolute" block the SDK adds as an RP2350 erratum workaround, which only matters when copying to the drive.
    static func pages(_ file: Data) throws -> [Page] {
        let bytes = [UInt8](file)
        guard bytes.count % 512 == 0 else { throw Failure.notUF2(block: bytes.count / 512) }
        func u32(_ o: Int) -> UInt32 { UInt32(bytes[o]) | UInt32(bytes[o + 1]) << 8 | UInt32(bytes[o + 2]) << 16 | UInt32(bytes[o + 3]) << 24 }
        var out: [Page] = []
        for b in 0..<(bytes.count / 512) {
            let o = b * 512
            guard u32(o) == 0x0A32_4655, u32(o + 4) == 0x9E5D_5157, u32(o + 508) == 0x0AB1_6F30 else { throw Failure.notUF2(block: b) }
            let flags = u32(o + 8), address = u32(o + 12), size = u32(o + 16), family = u32(o + 28)
            if flags & 0x1 != 0 { continue }                                   // "not main flash"
            guard flags & 0x2000 != 0, family == rp2350ArmS else { continue }  // other families
            guard size == UInt32(pageSize), address % UInt32(pageSize) == 0,
                  address >= flashStart, address + size <= flashEnd else { throw Failure.badBlock(block: b) }
            out.append(Page(address: address, data: Data(bytes[(o + 32)..<(o + 32 + pageSize)])))
        }
        guard !out.isEmpty else { throw Failure.empty }
        return out.sorted { $0.address < $1.address }
    }

    // The 4 KB sectors the pages touch, which must be erased before writing.
    static func sectors(_ pages: [Page]) -> [UInt32] {
        Array(Set(pages.map { $0.address / sectorSize * sectorSize })).sorted()
    }
}
