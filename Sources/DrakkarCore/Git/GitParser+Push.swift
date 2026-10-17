import Foundation

/// Why the remote turned down a push.
package enum PushRejection: Sendable, Hashable {
    /// The remote branch has commits the local one lacks: update first.
    case needsUpdate
    /// `--force-with-lease` found the remote branch moved since the last fetch, or
    /// `--force-if-includes` found a fetched tip the local branch never took in.
    case staleLease
    /// A hook or branch protection on the remote refused it.
    case remote(reason: String)
}

extension GitParser {
    /// Parses the stdout of `git push --porcelain`.
    ///
    /// Each ref is a line `<flag>\t<from>:<to>\t<summary>`; the flag `!` marks a rejected ref.
    ///
    /// - Parameter output: The text git printed on stdout.
    /// - Returns: The first rejection, `nil` when every ref went through.
    package static func pushRejection(_ output: String) -> PushRejection? {
        for line in fields(output, separator: UInt8(ascii: "\n")) where line.hasPrefix("!\t") {
            let summary = line.split(separator: "\t").last.map(String.init) ?? ""
            // `--force-if-includes` refuses with its own reason when the remote-tracking tip was fetched
            // but never integrated locally: the lease is stale in the same way.
            if summary.contains("(stale info)") || summary.contains("(remote ref updated since checkout)") {
                return .staleLease
            }
            if summary.hasPrefix("[remote rejected]") {
                return .remote(reason: reasonInParentheses(summary))
            }
            return .needsUpdate
        }
        return nil
    }

    private static func reasonInParentheses(_ summary: String) -> String {
        guard let open = summary.firstIndex(of: "("), let close = summary.lastIndex(of: ")"), open < close else {
            return summary
        }
        return String(summary[summary.index(after: open)..<close])
    }
}
