import Foundation

// The Xeneon Edge's control requests (see Shared/XeneonProtocol.h), over its own USB cable or through the bridge. No system
// calls, so tests/swift can check them.

// Its picture settings, in the order it reports them.
enum ScreenSetting: Int, CaseIterable {
    case brightness, backlight, contrast, red, green, blue

    var name: String { ["Brightness", "Backlight", "Contrast", "Red", "Green", "Blue"][rawValue] }
    // Darker than 10 and the picture is hard to see, so the slider to fix it is too.
    var range: ClosedRange<Int> { self == .backlight ? 10...100 : rawValue >= Self.red.rawValue ? 0...255 : 0...100 }
    // What iCUE's Restore to Default leaves.
    var defaultValue: Int { [50, 95, 50, 151, 127, 139][rawValue] }

    fileprivate var code: (group: UInt8, id: UInt8) {
        let picture = UInt8(XT_CTL_GROUP_PICTURE), colour = UInt8(XT_CTL_GROUP_COLOUR)
        switch self {
        case .backlight: return (picture, 0)
        case .contrast: return (picture, 1)
        case .brightness: return (picture, 2)
        case .red: return (colour, 1)
        case .green: return (colour, 2)
        case .blue: return (colour, 3)
        }
    }

    func clamp(_ v: Int) -> Int { min(max(v, range.lowerBound), range.upperBound) }
}

enum ControlRequest: Equatable {
    case readSettings, readPosition
    case write(ScreenSetting, Int)

    var bytes: [UInt8] {
        var r = [UInt8](repeating: 0, count: Int(XT_CTL_REPORT_LEN))
        r[0] = UInt8(XT_CTL_REPORT_ID)
        switch self {
        case .readSettings: r[1] = UInt8(XT_CTL_SETTINGS)
        case .readPosition: r[1] = UInt8(XT_CTL_POSITION)
        case let .write(s, v):
            r[1] = UInt8(XT_CTL_WRITE)
            let at = Int(XT_CTL_DATA)
            r[at] = s.code.group; r[at + 1] = s.code.id; r[at + 2] = UInt8(s.clamp(v))
        }
        return r
    }

    // The settings reply usually takes under a second, but has taken 4.5 s.
    var limit: Double { self == .readSettings ? 6 : self == .readPosition ? 2 : 1 }

    func isAnswered(by report: ControlReport) -> Bool {
        switch (self, report) {
        case (.readSettings, .settings), (.readPosition, .position): return true
        case let (.write(s, v), .written(group, value)): return group == s.code.group && Int(value) == s.clamp(v)
        default: return false
        }
    }
}

enum ControlReport: Equatable {
    case settings([ScreenSetting: Int])
    case position(Int)   // 0 normal, 1 left end up, 2 upside down, 3 right end up; also sent unasked when it's turned
    case written(group: UInt8, value: UInt8)

    init?(_ r: [UInt8]) {
        let at = Int(XT_CTL_DATA)
        guard r.count >= at + ScreenSetting.allCases.count, r[0] == UInt8(XT_CTL_REPORT_ID) else { return nil }
        switch Int32(r[1]) {
        case XT_CTL_SETTINGS:
            var values: [ScreenSetting: Int] = [:]
            for s in ScreenSetting.allCases {
                values[s] = Int(r[at + s.rawValue])
                if values[s]! > s.range.upperBound { return nil }
            }
            self = .settings(values)
        case XT_CTL_POSITION where r[at + 1] <= 3: self = .position(Int(r[at + 1]))
        case XT_CTL_WRITE where Int32(r[2]) == XT_CTL_WRITE: self = .written(group: r[at], value: r[at + 2])
        default: return nil
        }
    }
}

// What to send next. One request at a time, and only the newest value of each setting, so a moving slider never builds up
// a queue.
struct ControlQueue {
    private(set) var current: ControlRequest?
    private var writes: [ScreenSetting: Int] = [:]
    private var reads: [ControlRequest] = []

    mutating func add(_ r: ControlRequest) {
        if case let .write(s, v) = r { writes[s] = v } else if !reads.contains(r) { reads.append(r) }
    }

    // nil while a request is waiting for its answer, or when there is nothing to send.
    mutating func next() -> ControlRequest? {
        guard current == nil else { return nil }
        if let s = ScreenSetting.allCases.first(where: { writes[$0] != nil }) {
            current = .write(s, writes.removeValue(forKey: s)!)
        } else if !reads.isEmpty {
            current = reads.removeFirst()
        }
        return current
    }

    var hasWrites: Bool { !writes.isEmpty }
    mutating func finish() { current = nil }
    mutating func clear() { self = ControlQueue() }
}
