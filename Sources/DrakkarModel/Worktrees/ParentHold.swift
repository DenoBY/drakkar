#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How a parent's branch holds the commits of a copy or a child workspace.
package enum ParentHold: Hashable, Sendable {
    /// Every commit is in its history.
    case inHistory
    /// `missing` commits are not in its history, but merging them would change no file: they were
    /// squashed or cherry-picked into it. `targetTip` is the commit of the parent's branch that was asked.
    case changes(missing: Int, targetTip: String)
    /// It lacks `missing` commits and what they change.
    case lacks(missing: Int)

    /// True when removing the copy loses nothing the parent's branch does not have.
    package var holdsAll: Bool {
        if case .lacks = self { false } else { true }
    }

    /// Commits not in the history of the parent's branch.
    package var missing: Int {
        switch self {
        case .inHistory: 0
        case .changes(let missing, _), .lacks(let missing): missing
        }
    }

    /// Reads how `target`, a parent's branch, holds `revision` in the repository at `root`: all of it in its history,
    /// its changes only, or not; the trial merge runs only when the history lacks commits.
    ///
    /// The one rule wherever it runs: the window keeps the verdicts of two commits (`ProjectStore.hold(of:in:)`), a
    /// host's engine asks git each time.
    package static func read(of revision: String, in target: String, root: URL, git: any GitClient) async throws
        -> ParentHold
    {
        let missing = try await git.commitCount("\(target)..\(revision)", in: root)
        guard missing > 0 else { return .inHistory }
        let refs = try await git.refs(in: root)
        guard let targetTip = commit(of: target, refs: refs), let tip = commit(of: revision, refs: refs) else {
            return .lacks(missing: missing)
        }
        let held = try await git.holdsChanges(targetTip, of: tip, in: root)
        return held ? .changes(missing: missing, targetTip: targetTip) : .lacks(missing: missing)
    }

    /// The commit `revision` names: a local branch's tip, or the commit itself; `nil` for anything else.
    package static func commit(of revision: String, refs: [BranchRef]) -> String? {
        if let ref = refs.first(where: { $0.kind == .local && $0.name == revision }) { return ref.target }
        return isCommit(revision) ? revision : nil
    }

    /// True for a full commit id rather than a name.
    package static func isCommit(_ revision: String) -> Bool {
        revision.count >= 40 && revision.allSatisfy(\.isHexDigit)
    }

    /// Returns true when the local branch `branch` pointed, after it was made, at a commit `target` never pointed at,
    /// by the reflogs of both in the repository at `root`.
    ///
    /// Such a commit was made on the branch; a sync with `target` or a rename only moves it to `target`'s tips. A
    /// commit `target` took by a fast-forward is one it pointed at too, so a single commit merged that way counts only
    /// once a check saw the branch ahead.
    package static func hasOwnCommits(_ branch: String, besides target: String, root: URL, git: any GitClient)
        async throws -> Bool
    {
        // Newest first; the oldest entry is the branch's creation.
        let tips = try await git.reflogTips(of: branch, in: root).dropLast()
        guard !tips.isEmpty else { return false }
        let targetTips = Set(try await git.reflogTips(of: target, in: root))
        return tips.contains { !targetTips.contains($0) }
    }
}
