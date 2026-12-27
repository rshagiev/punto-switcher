/// Physical modifiers are distinguished by the hardware keycode, not the aggregate family flag.
public enum PhysicalModifier: UInt16, CaseIterable {
    case leftShift = 56, rightShift = 60, leftControl = 59, rightControl = 62
    case leftOption = 58, rightOption = 61, leftCommand = 55, rightCommand = 54

    public var flag: UInt64 {
        switch self {
        case .leftShift, .rightShift: return Shortcut.shift
        case .leftControl, .rightControl: return Shortcut.control
        case .leftOption, .rightOption: return Shortcut.option
        case .leftCommand, .rightCommand: return Shortcut.command
        }
    }
    private var deviceFlag: UInt64 {
        switch self {
        case .leftShift: return 0x02
        case .rightShift: return 0x04
        case .leftControl: return 0x01
        case .rightControl: return 0x2000
        case .leftOption: return 0x20
        case .rightOption: return 0x40
        case .leftCommand: return 0x08
        case .rightCommand: return 0x10
        }
    }
    public var stroke: Shortcut { Shortcut(key:rawValue, modifiers:flag, taps:1) }
    public enum Transition { case pressed(Shortcut), released(Shortcut), interrupted }
    public static func transition(key: UInt16, rawFlags: UInt64) -> Transition {
        guard let modifier = Self(rawValue:key) else { return .interrupted }
        let held = rawFlags & (Shortcut.mask | (1 << 23))
        let family = Self.allCases.filter { $0.flag == modifier.flag }.reduce(UInt64(0)) { $0 | $1.deviceFlag }
        let devices = rawFlags & family
        if held == modifier.flag && (devices == 0 || devices == modifier.deviceFlag) { return .pressed(modifier.stroke) }
        if held == 0 && devices == 0 { return .released(modifier.stroke) }
        return .interrupted
    }
}

public extension Shortcut {
    var physicalModifier: PhysicalModifier? {
        guard taps == 1 || taps == 2, let key, let modifier = PhysicalModifier(rawValue:key), modifier.flag == modifiers else { return nil }
        return modifier
    }
    var isDoubleTap: Bool { taps == 2 }
    var baseStroke: Shortcut { Shortcut(key:key, modifiers:modifiers, taps:physicalModifier == nil ? nil : 1) }
    func conflicts(with other: Shortcut) -> Bool {
        guard enabled, other.enabled else { return false }
        // A legacy aggregate Shift overlaps either physical Shift, for example.
        if let m = physicalModifier, other.key == nil && other.modifiers == m.flag { return true }
        if let m = other.physicalModifier, key == nil && modifiers == m.flag { return true }
        return baseStroke == other.baseStroke
    }
}

/// Shared press/release recognizer for recording and executing physical taps.
/// A nonmatching/interrupted press never completes a pair. No runtime timers.
public struct KeyTapSequence {
    public static let gap: UInt64 = 700_000_000
    public static let maxHold: UInt64 = 500_000_000
    private var down: (stroke: Shortcut, timestamp: UInt64, second: Bool)?
    private var last: (stroke: Shortcut, timestamp: UInt64)?
    public init() {}
    public var heldKey: UInt16? { down?.stroke.key }
    public var heldStroke: Shortcut? { down?.stroke }
    public var pending: Shortcut? { last?.stroke }
    public mutating func press(_ shortcut: Shortcut, at timestamp: UInt64) {
        let stroke = shortcut.baseStroke
        if down != nil { reset(); return }
        let second = last.map { $0.stroke == stroke && timestamp >= $0.timestamp && timestamp - $0.timestamp <= Self.gap } ?? false
        down = (stroke, timestamp, second)
        last = nil
    }
    public mutating func release(key: UInt16, at timestamp: UInt64) -> Shortcut? {
        guard let down, down.stroke.key == key, timestamp >= down.timestamp,
              timestamp - down.timestamp <= Self.maxHold else { reset(); return nil }
        self.down = nil
        var result = down.stroke
        if down.second { result.taps = 2 }
        else { last = (down.stroke, timestamp) }
        return result
    }
    public mutating func reset() { down = nil; last = nil }
}
