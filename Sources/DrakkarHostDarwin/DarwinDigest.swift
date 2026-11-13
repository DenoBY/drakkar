import CryptoKit
import DrakkarHost
import DrakkarModel

extension DarwinPlatform {
    /// Hashes with CryptoKit, which runs several times faster than the engine's own SHA-256 on the same files.
    package var sha256: SHA256Source { Self.sha256 }

    /// The same, for a part of the app built before its platform.
    package static var sha256: SHA256Source { { CryptoKitHasher() } }
}

/// ``SHA256Hashing`` on CryptoKit's `SHA256`.
private struct CryptoKitHasher: SHA256Hashing {
    private var hash = SHA256()

    mutating func update(_ bytes: UnsafeRawBufferPointer) {
        hash.update(bufferPointer: bytes)
    }

    func finalizeHex() -> String {
        let digits = Array("0123456789abcdef")
        var hex = ""
        hex.reserveCapacity(64)
        for byte in hash.finalize() {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 0x0f)])
        }
        return hex
    }
}
