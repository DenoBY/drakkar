import Foundation

/// Where a local branch pushes and pulls: a remote and the branch there.
package struct UpstreamRef: Sendable, Hashable {
    /// Remote name, such as `origin`; it may contain slashes.
    package var remote: String
    /// Branch name on the remote without `refs/heads/`, such as `feature/x`.
    package var branch: String

    package init(remote: String, branch: String) {
        self.remote = remote
        self.branch = branch
    }
}

extension GitParser {
    /// Arguments to pass to git for `upstream(_:)`, followed by the branch's full ref name.
    package static let upstreamArguments = [
        "for-each-ref", "--format=%(upstream:remotename)%00%(upstream:remoteref)",
    ]

    /// Parses `git for-each-ref` run with `upstreamArguments` for one branch.
    ///
    /// - Parameter output: The text git printed.
    /// - Returns: The upstream, `nil` when the branch has none or the line is not understood.
    package static func upstream(_ output: String) -> UpstreamRef? {
        guard let line = fields(output, separator: UInt8(ascii: "\n")).first else { return nil }
        let parts = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].hasPrefix("refs/heads/") else { return nil }
        return UpstreamRef(remote: parts[0], branch: String(parts[1].dropFirst("refs/heads/".count)))
    }

    /// Parses NUL-separated paths, as `git ls-files -z` prints them.
    package static func paths(_ output: String) -> [String] {
        nulFields(output).filter { !$0.isEmpty }
    }

    /// Parses `git remote`: one remote name per line.
    package static func remotes(_ output: String) -> [String] {
        fields(output, separator: UInt8(ascii: "\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Parses the reflog subjects of a branch (`git log --walk-reflogs --format=%gs`, newest first) for
    /// what it was created from.
    ///
    /// - Returns: The start point of `branch: Created from <start>`, the oldest entry; `nil` when the oldest
    ///   entry is something else, as after the reflog expired.
    package static func createdFrom(_ output: String) -> String? {
        let prefix = "branch: Created from "
        guard let oldest = fields(output, separator: UInt8(ascii: "\n")).last(where: { !$0.isEmpty }),
            oldest.hasPrefix(prefix)
        else { return nil }
        let start = oldest.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return start.isEmpty ? nil : start
    }

    /// The remote to push a branch without an upstream to: `origin` when there is one, else the first.
    package static func defaultRemote(_ remotes: [String]) -> String? {
        remotes.contains("origin") ? "origin" : remotes.first
    }

    /// Splits a remote-tracking branch name such as `origin/feature/x` by the known remotes.
    ///
    /// The longest matching remote wins, so a remote named `team/origin` is not cut at its slash.
    /// - Returns: The remote and branch, `nil` when no remote matches.
    package static func remoteBranch(_ name: String, remotes: [String]) -> UpstreamRef? {
        let matching = remotes.filter { name.hasPrefix($0 + "/") }.max { $0.count < $1.count }
        guard let remote = matching else { return nil }
        return UpstreamRef(remote: remote, branch: String(name.dropFirst(remote.count + 1)))
    }
}
