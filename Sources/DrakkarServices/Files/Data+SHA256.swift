import CryptoKit
import Foundation

extension Data {
    /// SHA-256 of the bytes in lowercase hex.
    var sha256Hex: String {
        SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined()
    }
}
