#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How one project of a workspace of several repositories came out of a Merge or Push.
package struct GroupProjectEnd: Sendable, Hashable, Codable {
    package enum State: Sendable, Hashable, Codable {
        /// Merged into its target with this many commits.
        case merged(commits: Int)
        /// Merged, then moved back to where its target was, as a later project failed.
        case putBack
        /// Merged and left so although a later project failed: why it was not put back.
        case kept(String)
        /// Its merge would conflict on these files; nothing of it went in.
        case conflicted([ConflictFile], withUncommittedChanges: Bool)
        /// Its merge or push failed: git's reason.
        case failed(String)
        /// Nothing was tried: an earlier project stopped the merge.
        case notReached
        /// Pushed to origin as this branch.
        case pushed(remoteBranch: String)
    }

    /// The project's name: `web`.
    package var project: String
    /// The branch it merges into: `main`.
    package var target: String
    package var state: State
    /// The stash commit the target's uncommitted changes stay in when they could not come back.
    package var stash: String?
    /// The commit a merge made the target, once the project went in.
    package var commit: String?

    package init(project: String, target: String, state: State, stash: String? = nil) {
        self.project = project
        self.target = target
        self.state = state
        self.stash = stash
    }

    /// True when the project is as the action wanted: merged or pushed.
    package var succeeded: Bool {
        switch state {
        case .merged, .pushed: true
        default: false
        }
    }

    /// True for a project merged and left so although a later one failed.
    package var isKept: Bool {
        if case .kept = state { return true }
        return false
    }
}

/// Why a merged project of a workspace of several repositories stays merged once a later one failed: `main moved on`.
package enum GroupMergeKept {
    /// The sentence of `reason` about `target`.
    package static func sentence(_ reason: MergeKeptReason, target: String) -> String {
        switch reason {
        case .moved(let head?): "\(target) moved on to \(head.prefix(7)) since"
        case .moved(nil): "\(target) is gone"
        case .uncommittedChanges(let paths): "\(target) has uncommitted changes: " + paths.joined(separator: ", ")
        case .checkedOutElsewhere(let folder): "\(target) is checked out in \(folder.lastPathComponent) now"
        case .notMadeOnPrevious: "\(target) took other commits right before the merge"
        }
    }
}

/// What a Merge of a workspace of several repositories did, for the notices and an agent's answer.
package struct GroupMergeResult: Sendable, Hashable {
    /// The workspace's name.
    package var workspace: String
    /// The projects that had commits, each with how it ended.
    package var projects: [GroupProjectEnd] = []
    /// Projects without commits, left out.
    package var leftOut: [String] = []
    /// Why nothing was tried, `nil` once git ran.
    package var refusal: String?
    /// The workspace went after the merge.
    package var deleted = false
    /// Why the workspace stayed although Delete was asked for.
    package var kept: String?
    /// True when the workspace is the caller's own and goes once the caller's turn ends.
    package var deletesAfterTurn = false
    /// True when Drakkar removes the merged workspace by itself: an agent asked for it and no Delete was.
    package var deletesByItself = false
    /// True when this Mac's host did not say how the merge went: it may have gone in.
    package var unknown = false

    package init(
        workspace: String,
        projects: [GroupProjectEnd] = [],
        leftOut: [String] = [],
        refusal: String? = nil
    ) {
        self.workspace = workspace
        self.projects = projects
        self.leftOut = leftOut
        self.refusal = refusal
    }

    /// True when every project went in.
    package var isMerged: Bool {
        refusal == nil && !projects.isEmpty && projects.allSatisfy(\.succeeded)
    }

    /// The project whose conflict stopped the merge, its state ``GroupProjectEnd/State/conflicted(_:withUncommittedChanges:)``.
    package var conflicted: GroupProjectEnd? {
        projects.first { end in
            if case .conflicted = end.state { return true }
            return false
        }
    }
}

extension GroupMergeResult {
    /// The answer to the agent that asked for the merge: what happened, a line per project, with Undo of a Delete
    /// for `undo`.
    package func answer(undo: Duration) -> String {
        var lines: [String]
        if unknown {
            return
                "Whether \(workspace) was merged is unknown: Drakkar's host did not say. Check it with list_workspaces."
        }
        if let refusal, projects.isEmpty {
            lines = ["Not merged: \(refusal)" + (refusal.hasSuffix(".") ? "" : ".")]
        } else if isMerged {
            lines = ["Merged \(workspace), every project:"]
        } else if conflicted != nil, !projects.contains(where: \.isKept) {
            lines = ["Not merged: a project of \(workspace) can't merge cleanly; every project is as it was:"]
        } else {
            lines = ["Not merged: \(workspace) stopped; projects merged before were put back where they could be:"]
        }
        lines += projects.map { "- " + $0.line }
        if !leftOut.isEmpty {
            lines.append("No commits, left out: " + leftOut.joined(separator: ", ") + ".")
        }
        if deleted {
            lines.append("Deleted \(workspace) with its branches.")
        } else if deletesAfterTurn {
            lines.append("\(workspace) is deleted with its branches when this turn ends.")
        } else if deletesByItself {
            let minutes = Int(undo.components.seconds / 60)
            lines.append(
                "Drakkar deletes \(workspace) on its own once its agents stop working; Undo for "
                    + plural(minutes, "minute", "minutes") + "."
            )
        } else if let kept {
            lines.append("\(workspace) was kept, not deleted: \(kept)")
        }
        return lines.joined(separator: "\n")
    }
}

extension GroupProjectEnd {
    /// The project's line in a notice or an agent's answer: `api → main · 2 commits`,
    /// `web: rejected — origin has newer commits`.
    package var line: String {
        let stashNote = stash.map { " · your changes stay in stash \($0.prefix(7))" } ?? ""
        switch state {
        case .merged(let commits):
            return "\(project) → \(target) · " + plural(commits, "commit", "commits") + stashNote
        case .putBack:
            return "\(project): put back, \(target) is as it was" + stashNote
        case .kept(let reason):
            return "\(project): stays merged into \(target) — \(reason)" + stashNote
        case .conflicted(let files, let uncommitted):
            let what = uncommitted ? "uncommitted changes in \(target) clash in" : "conflict in"
            return "\(project): \(what) " + files.map(\.path).joined(separator: ", ")
        case .failed(let reason):
            return "\(project): \(reason)"
        case .notReached:
            return "\(project): not merged"
        case .pushed(let remote):
            return "\(project): pushed \(remote)"
        }
    }
}

/// `1 commit`, `2 commits`.
private func plural(_ count: Int, _ one: String, _ many: String) -> String {
    "\(count) \(count == 1 ? one : many)"
}
