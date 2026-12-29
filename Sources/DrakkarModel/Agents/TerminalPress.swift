package enum TerminalPress: Hashable, Sendable {
    case key(TerminalKey)
    case text

    package var leavesText: Bool {
        switch self {
        case .key(let key): key.isText
        case .text: true
        }
    }
}

package struct TerminalPressReader: Sendable {
    private var isPasting = false

    package init() {}

    package mutating func read(_ bytes: [UInt8]) -> [TerminalPress] {
        var rest = bytes[...]
        var presses: [TerminalPress] = []
        while let first = rest.popFirst() {
            guard let press = first == Self.escape ? sequence(&rest) : character(first) else { continue }
            if press != .text || presses.last != .text { presses.append(press) }
        }
        return presses
    }

    private func character(_ byte: UInt8) -> TerminalPress? {
        if isPasting { return .text }
        switch byte {
        case 0x0D: return .key(.enter)
        case 0x03: return .key(.controlC)
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return .key(.digit(Int(byte - UInt8(ascii: "0"))))
        case ..<0x20, 0x7F: return nil
        default: return .text
        }
    }

    private mutating func sequence(_ rest: inout ArraySlice<UInt8>) -> TerminalPress? {
        guard let kind = rest.first, kind != Self.escape else { return isPasting ? .text : .key(.escape) }
        rest.removeFirst()
        guard kind == UInt8(ascii: "[") else {
            if kind == UInt8(ascii: "O") { rest = rest.dropFirst() }
            return nil
        }
        let parameters = rest.prefix { (0x20...0x3F).contains($0) }
        rest = rest.dropFirst(parameters.count)
        guard let final = rest.popFirst() else { return nil }
        switch (final, String(validating: parameters, as: UTF8.self)) {
        case (UInt8(ascii: "~"), "200"): isPasting = true
        case (UInt8(ascii: "~"), "201"): isPasting = false
        case (UInt8(ascii: "u"), let key?) where !isPasting: return Self.kittyKey(key)
        case (UInt8(ascii: "M"), ""): rest = rest.dropFirst(Self.mouseBytes)
        default: break
        }
        return nil
    }

    private static func kittyKey(_ parameters: String) -> TerminalPress? {
        let fields = parameters.split(separator: ";", omittingEmptySubsequences: false).map {
            $0.split(separator: ":", omittingEmptySubsequences: false).map { UInt32($0) }
        }
        guard let code = fields.first?.first ?? nil else { return nil }
        let state = fields.dropFirst().first ?? []
        let isReleased = state.dropFirst().first == 3
        let held = ((state.first ?? nil) ?? 1) &- 1
        guard !isReleased else { return nil }
        switch (code, held & ~locks) {
        case (13, 0), (keypadEnter, 0): return .key(.enter)
        case (27, 0): return .key(.escape)
        case (99, control): return .key(.controlC)
        case (48...57, 0): return .key(.digit(Int(code - 48)))
        case (keypadDigits, 0): return .key(.digit(Int(code - keypadDigits.lowerBound)))
        case (32..<127, 0...shift), (160..<57344, 0...shift), (63744..., 0...shift): return .text
        default: return nil
        }
    }

    private static let escape: UInt8 = 0x1B
    private static let mouseBytes = 3
    private static let shift: UInt32 = 1
    private static let control: UInt32 = 4
    private static let locks: UInt32 = 64 | 128
    private static let keypadEnter: UInt32 = 57414
    private static let keypadDigits: ClosedRange<UInt32> = 57399...57408
}
