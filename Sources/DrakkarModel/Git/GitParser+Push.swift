#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why the remote turned down a push.
package enum PushRejection: Codable, Sendable, Hashable {
    /// The remote branch has commits the local one lacks: update first.
    case needsUpdate
    /// `--force-with-lease` found the remote branch moved since the last fetch, or
    /// `--force-if-includes` found a fetched tip the local branch never took in.
    case staleLease
    /// A hook or branch protection on the remote refused it: git's short `reason`, such as `protected branch hook
    /// declined`, and the remote's own `explanation`, its lines on stderr, such as GitHub's `GH006: Protected branch
    /// update failed for refs/heads/main.`; empty when the remote printed none.
    case remote(reason: String, explanation: [String])
}

extension GitParser {
    /// Parses what `git push --porcelain` printed.
    ///
    /// Each ref is a line `<flag>\t<from>:<to>\t<summary>` on stdout; the flag `!` marks a rejected ref. The
    /// remote's own lines come on stderr, each after `remote: `.
    ///
    /// - Parameters:
    ///   - output: The text git printed on stdout.
    ///   - errors: The text git printed on stderr.
    /// - Returns: The first rejection, `nil` when every ref went through.
    package static func pushRejection(_ output: String, errors: String) -> PushRejection? {
        for line in fields(output, separator: UInt8(ascii: "\n")) where line.hasPrefix("!\t") {
            let summary = line.split(separator: "\t").last.map(String.init) ?? ""
            // `--force-if-includes` refuses with its own reason when the remote-tracking tip was fetched
            // but never integrated locally: the lease is stale in the same way.
            if summary.contains("(stale info)") || summary.contains("(remote ref updated since checkout)") {
                return .staleLease
            }
            if summary.hasPrefix("[remote rejected]") {
                return .remote(reason: reasonInParentheses(summary), explanation: remoteLines(errors))
            }
            return .needsUpdate
        }
        return nil
    }

    /// The remote's lines in `errors` without `remote: ` and an `error: ` tag, which the refusal already says; empty
    /// lines and progress are left out.
    private static func remoteLines(_ errors: String) -> [String] {
        let prefix = "remote:"
        // Progress is rewritten in place with carriage returns; a terminal's erase-line code may end a line.
        return errors.split(whereSeparator: \.isNewline).compactMap { raw in
            guard raw.hasPrefix(prefix) else { return nil }
            var line = raw.dropFirst(prefix.count).replacing("\u{1B}[K", with: "")
                .trimming(.whitespaces)
            if line.hasPrefix("error: ") { line = String(line.dropFirst("error: ".count)) }
            // Progress: `Resolving deltas: 100% (1/1), done.`, `Total 3 (delta 0), reused 0 (delta 0)`.
            guard !line.isEmpty, line.firstMatch(of: #/^Total \d+ \(delta|\d+% \(\d+/\d+\)/#) == nil else {
                return nil
            }
            return line
        }
    }

    private static func reasonInParentheses(_ summary: String) -> String {
        guard let open = summary.firstIndex(of: "("), let close = summary.lastIndex(of: ")"), open < close else {
            return summary
        }
        return String(summary[summary.index(after: open)..<close])
    }
}
