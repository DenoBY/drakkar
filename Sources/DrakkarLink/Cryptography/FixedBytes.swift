package protocol FixedLength: Sendable {
    static var byteCount: Int { get }
}

package struct FixedBytes<Kind: FixedLength>: Sendable, Hashable {
    package let bytes: [UInt8]

    package init?(_ bytes: some Collection<UInt8>) {
        guard bytes.count == Kind.byteCount else { return nil }
        self.bytes = Array(bytes)
    }

    /// Refuses upper case, as the relay does: one value has one spelling.
    package init?(hex: String) {
        guard let bytes = Hex.bytes(of: hex) else { return nil }
        self.init(bytes)
    }

    init(leading bytes: [UInt8]) {
        precondition(bytes.count >= Kind.byteCount)
        self.bytes = Array(bytes.prefix(Kind.byteCount))
    }

    package var hex: String { Hex.text(of: bytes) }
}

extension FixedBytes: Codable {
    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let value = Self(hex: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "not \(Kind.byteCount) bytes of lower-case hex"
            )
        }
        self = value
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hex)
    }
}

extension FixedBytes: CustomStringConvertible {
    package var description: String { hex }
}

enum Hex {
    private static let digits = Array("0123456789abcdef")

    static func text(of bytes: some Sequence<UInt8>) -> String {
        bytes.reduce(into: "") { text, byte in
            text.append(digits[Int(byte >> 4)])
            text.append(digits[Int(byte & 0x0f)])
        }
    }

    static func bytes(of text: String) -> [UInt8]? {
        let halves = text.utf8.compactMap(value)
        guard halves.count == text.utf8.count, halves.count.isMultiple(of: 2) else { return nil }
        return stride(from: 0, to: halves.count, by: 2).map { halves[$0] << 4 | halves[$0 + 1] }
    }

    private static func value(_ digit: UInt8) -> UInt8? {
        switch digit {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): digit - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): digit - UInt8(ascii: "a") + 10
        default: nil
        }
    }
}
