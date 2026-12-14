#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A `git branch -m` of a local branch, as its reflog records it.
package struct BranchRename: Codable, Sendable, Hashable {
    /// The name the branch had before.
    package var from: String
    /// When it was renamed, to the second.
    package var at: Date

    package init(from: String, at: Date) {
        self.from = from
        self.at = at
    }
}

/// Where a local branch pushes and pulls: a remote and the branch there.
package struct UpstreamRef: Codable, Sendable, Hashable {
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

    /// Arguments to pass to git for `conventionalDefaultBranch(_:remote:)`: lists the remote's and the local
    /// `main` and `master`.
    package static func conventionalDefaultBranchArguments(remote: String) -> [String] {
        ["for-each-ref", "--format=%(refname)", "--"] + conventionalDefaultBranchRefs(remote: remote).map(\.ref)
    }

    /// Parses `git for-each-ref` run with `conventionalDefaultBranchArguments(remote:)` for the branch that
    /// stands in for a remote without `HEAD`.
    ///
    /// The remote's `main` wins, then its `master`, then the local `main`, then `master`. A pattern also
    /// matches the refs below it, such as `refs/heads/main/x`, so only exact names count.
    /// - Parameters:
    ///   - output: The text git printed, one full ref name per line.
    ///   - remote: The remote the arguments were built for.
    /// - Returns: `main` or `master`, `nil` when neither is there.
    package static func conventionalDefaultBranch(_ output: String, remote: String) -> String? {
        let present = Set(fields(output, separator: UInt8(ascii: "\n")))
        return conventionalDefaultBranchRefs(remote: remote).first { present.contains($0.ref) }?.name
    }

    /// The refs that may stand in for a remote's `HEAD`, in the order they are preferred.
    private static func conventionalDefaultBranchRefs(remote: String) -> [(ref: String, name: String)] {
        ["refs/remotes/\(remote)/", "refs/heads/"].flatMap { prefix in
            ["main", "master"].map { (ref: prefix + $0, name: $0) }
        }
    }

    /// Parses NUL-separated paths, as `git ls-files -z` prints them.
    package static func paths(_ output: String) -> [String] {
        nulFields(output).filter { !$0.isEmpty }
    }

    /// Parses `git remote`: one remote name per line.
    package static func remotes(_ output: String) -> [String] {
        fields(output, separator: UInt8(ascii: "\n"))
            .map { $0.trimming(.whitespaces) }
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
        let start = oldest.dropFirst(prefix.count).trimming(.whitespaces)
        return start.isEmpty ? nil : start
    }

    /// The arguments of `git log` that list the reflog of the local `branch` for ``renames(of:reflog:)``.
    package static func renamesArguments(of branch: String) -> [String] {
        ["log", "--walk-reflogs", "-z", "--date=unix", "--format=%gd%x00%gs", "refs/heads/\(branch)", "--"]
    }

    /// Parses the reflog of `branch` (``renamesArguments(of:)``, newest first) for the names it had before
    /// `git branch -m`.
    ///
    /// Git writes `Branch: renamed refs/heads/<old> to refs/heads/<new>` untranslated, and the reflog moves
    /// with the branch. Only a chain of renames that ends at `branch` counts; `Branch: copied …` does not:
    /// the branch copied from lives on. Each entry is its selector (`<branch>@{<unix time>}`) and its
    /// subject, NUL after each.
    ///
    /// - Returns: The renames, the latest first; empty when the reflog names none or is gone.
    package static func renames(of branch: String, reflog output: String) -> [BranchRename] {
        let prefix = "Branch: renamed refs/heads/"
        let separator = " to refs/heads/"
        let tokens = nulFields(output)
        var name = branch
        var renames: [BranchRename] = []
        for index in stride(from: 0, to: tokens.count - 1, by: 2) {
            let (selector, subject) = (tokens[index], tokens[index + 1])
            guard subject.hasPrefix(prefix), let time = reflogTime(selector) else { continue }
            let names = subject.dropFirst(prefix.count)
            guard let split = names.firstRange(of: separator), names[split.upperBound...] == name else { continue }
            name = String(names[..<split.lowerBound])
            renames.append(BranchRename(from: name, at: time))
        }
        return renames
    }

    /// The time in a reflog selector printed with `--date=unix`: `perf/p2c@{1792928779}`.
    private static func reflogTime(_ selector: String) -> Date? {
        guard selector.hasSuffix("}"), let open = selector.ranges(of: "@{").last,
            let seconds = TimeInterval(selector[open.upperBound..<selector.index(before: selector.endIndex)])
        else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// Parses `git ls-remote <remote> <ref>` for the commit the remote has `ref` at.
    ///
    /// Each line is `<commit>` and the ref's full name, a tab between. A pattern lists every ref whose name
    /// ends in it, so only the line of exactly `ref` counts.
    ///
    /// - Parameters:
    ///   - ref: The full ref name, `refs/heads/feature/a`.
    ///   - output: The text git printed.
    /// - Returns: The commit, `nil` when the remote has no `ref`.
    package static func remoteTip(of ref: String, lsRemote output: String) -> String? {
        for line in fields(output, separator: UInt8(ascii: "\n")) {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2, parts[1] == ref, !parts[0].isEmpty { return String(parts[0]) }
        }
        return nil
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
        // swiftlint:disable:next path_prefix
        let matching = remotes.filter { name.hasPrefix($0 + "/") }.max { $0.count < $1.count }
        guard let remote = matching else { return nil }
        return UpstreamRef(remote: remote, branch: String(name.dropFirst(remote.count + 1)))
    }
}
