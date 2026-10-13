import Foundation

/// A local branch, remote branch or tag from `git for-each-ref`.
package struct BranchRef: Sendable, Hashable {
    /// Short name: `main`, `origin/main`, `v1.0`.
    package var name: String
    /// Full name: `refs/heads/main`.
    package var fullName: String
    /// `.local`, `.remote` or `.tag`.
    package var kind: Ref.Kind
    /// Commit the ref points to (peeled for annotated tags).
    package var target: String
    /// Short upstream name of a local branch, such as `origin/main`.
    package var upstream: String?
    /// True for the branch checked out in this working copy.
    package var isCurrent: Bool
    /// Commit date of `target`.
    package var date: Date?

    package init(
        name: String,
        fullName: String,
        kind: Ref.Kind,
        target: String,
        upstream: String? = nil,
        isCurrent: Bool = false,
        date: Date? = nil
    ) {
        self.name = name
        self.fullName = fullName
        self.kind = kind
        self.target = target
        self.upstream = upstream
        self.isCurrent = isCurrent
        self.date = date
    }
}

extension GitParser {
    /// Arguments to pass to git for `branchRefs(_:)`: branches, remote branches and tags.
    package static let branchRefArguments = [
        "for-each-ref",
        "--format=%(refname)%1f%(objectname)%1f%(*objectname)%1f%(upstream:short)%1f%(HEAD)%1f%(committerdate:unix)",
        "refs/heads", "refs/remotes", "refs/tags",
    ]

    private static let refPrefixes: [(prefix: String, kind: Ref.Kind)] = [
        ("refs/heads/", .local), ("refs/remotes/", .remote), ("refs/tags/", .tag),
    ]

    /// Parses `git for-each-ref` run with `branchRefArguments`.
    ///
    /// - Parameter output: The text git printed.
    /// - Returns: Refs in git's order; symbolic remote heads (`origin/HEAD`) and lines
    ///   with a wrong field count are skipped.
    package static func branchRefs(_ output: String) -> [BranchRef] {
        fields(output, separator: UInt8(ascii: "\n")).compactMap { line in
            let parts = line.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 6,
                let (prefix, kind) = refPrefixes.first(where: { parts[0].hasPrefix($0.prefix) }),
                !(kind == .remote && parts[0].hasSuffix("/HEAD"))
            else { return nil }
            return BranchRef(
                name: String(parts[0].dropFirst(prefix.count)),
                fullName: parts[0],
                kind: kind,
                target: parts[2].isEmpty ? parts[1] : parts[2],
                upstream: parts[3].isEmpty ? nil : parts[3],
                isCurrent: parts[4] == "*",
                date: TimeInterval(parts[5]).map(Date.init(timeIntervalSince1970:))
            )
        }
    }
}
