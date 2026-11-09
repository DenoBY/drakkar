#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One move of a ref in its reflog: the commit it moved to and git's subject, such as `commit: Fix`.
package struct ReflogEntry: Codable, Sendable, Hashable {
    package var commit: String
    package var subject: String

    package init(commit: String, subject: String) {
        self.commit = commit
        self.subject = subject
    }
}

/// A local branch, remote branch or tag from `git for-each-ref`.
package struct BranchRef: Codable, Sendable, Hashable {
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

    /// Arguments to pass to git for the local and remote branches that hold `commit`, read by `branchRefs(_:)`.
    package static func containingBranchArguments(_ commit: String) -> [String] {
        [branchRefArguments[0], "--contains=\(commit)", branchRefArguments[1], "refs/heads", "refs/remotes"]
    }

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

    /// Arguments of `git log` that `headBeforeOwnCommits(_:)` reads: HEAD's reflog, newest first, up to `depth`
    /// entries.
    package static func headReflogArguments(depth: Int) -> [String] {
        ["log", "--walk-reflogs", "-z", "--format=%H%x00%gs", "--max-count=\(depth)", "HEAD", "--"]
    }

    /// Parses HEAD's reflog as ``headReflogArguments(depth:)`` prints it, newest first.
    package static func headReflog(_ output: String) -> [ReflogEntry] {
        let tokens = nulFields(output)
        return stride(from: 0, to: tokens.count - 1, by: 2).map {
            ReflogEntry(commit: tokens[$0], subject: tokens[$0 + 1])
        }
    }

    /// Parses HEAD's reflog during a stopped rebase for where its last step left HEAD, when something else
    /// moved HEAD since, such as `commit` at a conflict stop.
    ///
    /// Every move of HEAD a rebase makes is logged under the action that started it: `rebase (start): …`, then
    /// `rebase (pick): …`, `rebase: fast-forward`; a rebase that `pull` started logs `pull (pick): …` or
    /// `pull -q (pick): …`. Only entries back to the newest start are read: older ones belong to an earlier
    /// rebase.
    /// - Parameter output: The text git printed for ``headReflogArguments(depth:)``.
    /// - Returns: The commit of the current rebase's newest entry when newer entries are not the rebase's; `nil`
    ///   when the newest entry is the rebase's own, or the read entries hold no start of a rebase still going.
    package static func headBeforeOwnCommits(_ output: String) -> String? {
        let tokens = nulFields(output)
        let entries = stride(from: 0, to: tokens.count - 1, by: 2).map { (commit: tokens[$0], subject: tokens[$0 + 1]) }
        guard let start = entries.firstIndex(where: { rebaseAction(startedBy: $0.subject) != nil }),
            let action = rebaseAction(startedBy: entries[start].subject)
        else { return nil }
        let step = entries[...start].firstIndex {
            $0.subject.hasPrefix(action + " (") || $0.subject.hasPrefix(action + ": fast-forward")
        }
        // A finished start is an earlier rebase's: the current one's start is beyond the read entries.
        guard let step, step > 0, !entries[...start].contains(where: { $0.subject.hasPrefix(action + " (finish)") })
        else { return nil }
        return entries[step].commit
    }

    /// The action of a reflog subject that starts a rebase, such as `pull --rebase` of
    /// `pull --rebase (start): checkout …`.
    private static func rebaseAction(startedBy subject: String) -> String? {
        guard let marker = subject.firstRange(of: " (start): ") else { return nil }
        let action = subject[..<marker.lowerBound]
        // `commit: fix (start): …` is a commit whose message reads so.
        return action.isEmpty || action.contains(":") ? nil : String(action)
    }
}
