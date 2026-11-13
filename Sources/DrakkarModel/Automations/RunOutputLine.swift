#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A line of a run's output as a person reads it, with the part that tells an error marked by whoever read the
/// output: the interface colours that part and never looks for it in the words.
package struct RunOutputLine: Sendable, Hashable {
    /// What a line tells.
    package enum Kind: Sendable, Hashable {
        /// What the agent said or did, or a line of a script.
        case output
        /// The start of the agent's session, which Drakkar can follow with what it knows of the run.
        case sessionStart
    }

    package let text: String
    /// The part of ``text`` that tells an error, such as `403 network_edge_blocked`; `nil` for a line without one.
    package let error: Range<String.Index>?
    package let kind: Kind

    /// Creates a line without an error.
    package init(_ text: String, kind: Kind = .output) {
        self.text = text
        error = nil
        self.kind = kind
    }

    /// Creates a line that ends with the error it tells: `lead`, then `error`.
    package init(_ lead: String, error: String) {
        text = lead + error
        self.error = text.utf8.index(text.startIndex, offsetBy: lead.utf8.count)..<text.endIndex
        kind = .output
    }

    /// The words of ``error``.
    package var errorText: String? {
        error.map { String(text[$0]) }
    }
}
