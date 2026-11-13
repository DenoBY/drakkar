#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// FNV-1a hashes of UTF-8 text, stable across launches and machines.
///
/// Core imports only Foundation, so CryptoKit is out; these keys name folders and
/// remember consent, they do not defend against an attacker choosing collisions.
package enum FNV1a {
    /// Returns the 32-bit hash as 8 lowercase hex digits.
    package static func hex32(_ text: String) -> String {
        var hash: UInt32 = 0x811C_9DC5
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        return hex(UInt64(hash), digits: 8)
    }

    /// Returns the 64-bit hash as 16 lowercase hex digits.
    package static func hex64(_ text: String) -> String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hex(hash, digits: 16)
    }

    private static func hex(_ value: UInt64, digits: Int) -> String {
        let text = String(value, radix: 16)
        return String(repeating: "0", count: max(0, digits - text.count)) + text
    }
}
