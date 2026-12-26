#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The bytes a WebSocket client sends (RFC 6455).
enum WebSocketRequest {
    static func upgrade() -> [UInt8] {
        let key = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
        let lines = [
            "GET / HTTP/1.1",
            "Host: localhost",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Key: \(key)",
            "Sec-WebSocket-Version: 13",
        ]
        return Array((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    static func text(_ text: String) -> [UInt8] {
        frame(.text, payload: Array(text.utf8))
    }

    static func pong(_ payload: [UInt8]) -> [UInt8] {
        frame(.pong, payload: payload)
    }

    static func close(_ payload: [UInt8]) -> [UInt8] {
        frame(.close, payload: payload)
    }

    private static func frame(_ opcode: WebSocketOpcode, payload: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = [0x80 | opcode.rawValue]
        bytes.reserveCapacity(payload.count + 14)
        switch payload.count {
        case ...125:
            bytes.append(0x80 | UInt8(payload.count))
        case ...0xFFFF:
            bytes.append(0x80 | 126)
            withUnsafeBytes(of: UInt16(payload.count).bigEndian) { bytes.append(contentsOf: $0) }
        default:
            bytes.append(0x80 | 127)
            withUnsafeBytes(of: UInt64(payload.count).bigEndian) { bytes.append(contentsOf: $0) }
        }
        let mask = (0..<4).map { _ in UInt8.random(in: .min ... .max) }
        bytes.append(contentsOf: mask)
        for (index, byte) in payload.enumerated() {
            bytes.append(byte ^ mask[index & 3])
        }
        return bytes
    }
}

enum WebSocketOpcode: UInt8 {
    case continuation = 0x0
    case text = 0x1
    case binary = 0x2
    case close = 0x8
    case ping = 0x9
    case pong = 0xA
}

/// Splits a server's byte stream into its answer to the upgrade and then its messages, however the bytes are cut.
struct WebSocketReader: Sendable {
    enum Event: Sendable, Equatable {
        /// A whole message, text or binary, its fragments joined.
        case message(String)
        /// The server waits for a pong with this payload.
        case ping([UInt8])
        case close([UInt8])
    }

    static let headCap = 16 * 1024
    private static let headEnd = Array("\r\n\r\n".utf8)

    private let messageCap: Int
    private var buffer: [UInt8] = []
    private var start = 0
    private var fragments: [UInt8]?

    init(messageCap: Int = 32 * 1024 * 1024) {
        self.messageCap = messageCap
    }

    mutating func append(_ bytes: [UInt8]) {
        buffer.removeFirst(start)
        start = 0
        buffer.append(contentsOf: bytes)
    }

    /// Takes the server's answer to the upgrade; to be true once before the first ``next()``.
    ///
    /// - Returns: False while the answer is not whole.
    mutating func takeUpgrade() throws(CodexWireError) -> Bool {
        let head = buffer[start...].prefix(Self.headCap)
        guard let end = head.firstRange(of: Self.headEnd) else {
            guard head.count < Self.headCap else { throw .tooLarge }
            return false
        }
        let statusLine = String(validating: head[..<end.lowerBound].prefix { $0 != 0x0D }, as: UTF8.self) ?? ""
        let words = statusLine.split(separator: " ")
        guard words.count >= 2, words[0].hasPrefix("HTTP/1."), words[1] == "101" else {
            throw .refusedUpgrade(statusLine)
        }
        start = end.upperBound
        return true
    }

    /// The next event of the bytes so far, `nil` while none is whole.
    mutating func next() throws(CodexWireError) -> Event? {
        while let frame = try takeFrame() {
            switch frame.opcode {
            case .ping: return .ping(frame.payload)
            case .close: return .close(frame.payload)
            case .pong: continue
            case .text, .binary, .continuation:
                var message = fragments.take() ?? []
                message.append(contentsOf: frame.payload)
                guard frame.isFinal else {
                    fragments = message
                    continue
                }
                guard let text = String(validating: message, as: UTF8.self) else {
                    throw .malformed("a message that is not UTF-8")
                }
                return .message(text)
            }
        }
        return nil
    }

    private struct Frame {
        let opcode: WebSocketOpcode
        let isFinal: Bool
        let payload: [UInt8]
    }

    private mutating func takeFrame() throws(CodexWireError) -> Frame? {
        let bytes = buffer[start...]
        guard bytes.count >= 2 else { return nil }
        let first = bytes[start]
        let second = bytes[start + 1]
        guard first & 0x70 == 0 else { throw .malformed("a frame with reserved bits") }
        guard second & 0x80 == 0 else { throw .malformed("a masked frame from the server") }
        guard let opcode = WebSocketOpcode(rawValue: first & 0x0F) else {
            throw .malformed("a frame of an unknown kind")
        }
        let isFinal = first & 0x80 != 0

        var headerLength = 2
        var length = UInt64(second)
        if length >= 126 {
            headerLength += length == 126 ? 2 : 8
            guard bytes.count >= headerLength else { return nil }
            length = bytes[(start + 2)..<(start + headerLength)].reduce(0) { $0 << 8 | UInt64($1) }
        }
        try checkPlace(of: opcode, isFinal: isFinal, length: length)
        guard length <= UInt64(messageCap - (fragments?.count ?? 0)) else { throw .tooLarge }

        let end = start + headerLength + Int(length)
        guard buffer.count >= end else { return nil }
        let payload = Array(buffer[(start + headerLength)..<end])
        start = end
        return Frame(opcode: opcode, isFinal: isFinal, payload: payload)
    }

    /// Control frames come whole and short, between any others; a message's fragments follow one another.
    private func checkPlace(of opcode: WebSocketOpcode, isFinal: Bool, length: UInt64) throws(CodexWireError) {
        switch opcode {
        case .close, .ping, .pong:
            guard isFinal, length <= 125 else { throw .malformed("a control frame in fragments or over 125 bytes") }
        case .continuation:
            guard fragments != nil else { throw .malformed("a continuation of no message") }
        case .text, .binary:
            guard fragments == nil else { throw .malformed("a message inside another") }
        }
    }
}
