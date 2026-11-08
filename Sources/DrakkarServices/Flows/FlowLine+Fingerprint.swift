import DrakkarModel
import Foundation

extension FlowLine {
    /// The SHA-256 of the line's ``FlowLine/checkText``, in hex; `nil` for a line without a check.
    ///
    /// A check call carries the fingerprint of the line as the agent's hooks were written; the line
    /// runs only while it still reads the same.
    package var checkFingerprint: String? {
        checkText.map { Data($0.utf8).sha256Hex }
    }
}
