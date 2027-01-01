import Testing

enum ServerFrames {
    static let accepted = Array("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n\r\n".utf8)

    static func frame(_ opcode: UInt8, _ payload: [UInt8], isFinal: Bool = true) -> [UInt8] {
        var bytes: [UInt8] = [(isFinal ? 0x80 : 0) | opcode]
        switch payload.count {
        case ...125: bytes.append(UInt8(payload.count))
        case ...0xFFFF: bytes += [126, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)]
        default: bytes += [127] + (0..<8).reversed().map { UInt8(truncatingIfNeeded: payload.count >> ($0 * 8)) }
        }
        return bytes + payload
    }

    static func text(_ text: String) -> [UInt8] {
        frame(0x1, Array(text.utf8))
    }

    static func unmasked(_ frame: [UInt8]) throws -> (opcode: UInt8, payload: [UInt8]) {
        try #require(frame.count >= 6 && frame[0] & 0x80 != 0 && frame[1] & 0x80 != 0)
        let lengthBytes = [126: 2, 127: 8][frame[1] & 0x7F] ?? 0
        let length =
            lengthBytes == 0 ? Int(frame[1] & 0x7F) : frame[2..<(2 + lengthBytes)].reduce(0) { $0 << 8 | Int($1) }
        let mask = Array(frame[(2 + lengthBytes)..<(6 + lengthBytes)])
        let body = frame[(6 + lengthBytes)...]
        try #require(body.count == length)
        return (frame[0] & 0x0F, body.enumerated().map { $1 ^ mask[$0 & 3] })
    }
}
