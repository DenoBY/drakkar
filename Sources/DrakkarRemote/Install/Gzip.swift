import Foundation

/// The gzip format (RFC 1952) around Foundation's raw DEFLATE: what `gzip -d` reads on any server, busybox's too.
///
/// Its CRC-32 and length make `gzip -d` fail on a copy cut short or damaged on the way.
enum Gzip {
    /// `bytes` compressed as one gzip member.
    ///
    /// - Throws: Foundation's error when the compression fails.
    static func compress(_ bytes: [UInt8]) throws -> [UInt8] {
        // NSData's zlib is raw DEFLATE (RFC 1951), without zlib's own header.
        let deflated = try (Data(bytes) as NSData).compressed(using: .zlib) as Data
        // Magic, DEFLATE, no flags, no time, no extra flags, an unknown system.
        var member: [UInt8] = [0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255]
        member += deflated
        member += littleEndian(crc32(bytes))
        member += littleEndian(UInt32(truncatingIfNeeded: bytes.count))
        return member
    }

    private static func littleEndian(_ value: UInt32) -> [UInt8] {
        (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }

    /// CRC-32 of the IEEE polynomial, as gzip checks it.
    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        for byte in bytes {
            crc = table[Int((crc ^ UInt32(byte)) & 0xff)] ^ (crc >> 8)
        }
        return crc ^ 0xffff_ffff
    }

    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = value & 1 == 1 ? 0xedb8_8320 ^ (value >> 1) : value >> 1
        }
        return value
    }
}
