import CryptoKit
import Foundation

extension Data {
    /// SHA-256 of the bytes in lowercase hex.
    var sha256Hex: String {
        SHA256.hash(data: self).hexText
    }
}

extension SHA256.Digest {
    /// The digest in lowercase hex.
    var hexText: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
