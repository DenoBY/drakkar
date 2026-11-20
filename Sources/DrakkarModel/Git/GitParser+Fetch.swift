#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A remote `git fetch --all` could not fetch, and why.
package struct FetchFailure: Sendable, Hashable {
    /// The remote; `nil` when git did not name it and the repository has other than one.
    package var remote: String?
    /// git's first words on it, without `fatal:` and `unable to access '<url>':`: `Could not resolve host: github.com`.
    package var reason: String

    package init(remote: String?, reason: String) {
        self.remote = remote
        self.reason = reason
    }

    /// `Couldn’t fetch origin: Could not resolve host: github.com`.
    package var line: String {
        "Couldn’t fetch\(remote.map { " \($0)" } ?? ""): \(reason)"
    }
}

extension GitParser {
    /// Parses what a failed `git fetch --all` printed on stderr into a failure per remote.
    ///
    /// Of several remotes git ends the lines of each it could not fetch with `error: could not fetch <remote>`; of
    /// one it fetches that one alone and names none, so the lines belong to the only remote in `remotes`.
    ///
    /// - Parameters:
    ///   - errors: The text git printed on stderr.
    ///   - remotes: The repository's remotes.
    /// - Returns: The failures in git's order; empty when git printed nothing to tell.
    package static func fetchFailures(_ errors: String, remotes: [String]) -> [FetchFailure] {
        let marker = "error: could not fetch "
        var failures: [FetchFailure] = []
        var reason: String?
        for raw in errors.split(whereSeparator: \.isNewline) {
            let line = raw.trimming(.whitespaces)
            if line.hasPrefix(marker) {
                let remote = String(line.dropFirst(marker.count))
                failures.append(FetchFailure(remote: remote, reason: reason ?? "git gave no reason"))
                reason = nil
            } else if reason == nil, !line.isEmpty, !line.hasPrefix("hint:") {
                // The first line says what went wrong; the advice after it, `Please make sure…`, does not.
                reason = fetchReason(line)
            }
        }
        if let reason {
            failures.append(FetchFailure(remote: remotes.count == 1 ? remotes[0] : nil, reason: reason))
        }
        return failures
    }

    /// `fatal: unable to access 'https://github.com/a/b.git/': Could not resolve host: github.com` →
    /// `Could not resolve host: github.com`.
    static func fetchReason(_ line: String) -> String {
        var reason = Substring(line)
        for prefix in ["fatal: ", "error: "] where reason.hasPrefix(prefix) {
            reason = reason.dropFirst(prefix.count)
        }
        if reason.hasPrefix("unable to access '"), let end = reason.firstRange(of: "': ") {
            reason = reason[end.upperBound...]
        }
        return String(reason)
    }
}
