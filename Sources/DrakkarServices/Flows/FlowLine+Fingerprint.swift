import CryptoKit
import DrakkarCore
import Foundation

extension FlowLine {
    /// The SHA-256 of the line's ``FlowLine/checkText``, in hex; `nil` for a line without a check.
    ///
    /// A check call carries the fingerprint of the line as the agent's hooks were written; the line
    /// runs only while it still reads the same.
    package var checkFingerprint: String? {
        checkText.map { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
    }
}
