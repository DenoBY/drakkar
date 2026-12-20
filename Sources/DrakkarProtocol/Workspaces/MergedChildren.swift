import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The params of `workspace.mergedChildren`: a client asks the host to check whether its agents' child workspaces of
/// a project are merged into their parents, and to remove each that nothing there can be lost with.
///
/// The host reads git, the markers and its agents itself; what only the client knows comes with each child.
package struct MergedChildrenRequest: Codable, Hashable, Sendable {
    /// The project whose children these are.
    package var project: URL
    /// Where its workspaces live; `nil` for a folder of several repositories that is no repository itself, whose
    /// children are its workspaces of several repositories only.
    package var layout: WorktreeLayout?
    /// The children to check, in the client's order.
    package var children: [MergedChildTold]

    package init(project: URL, layout: WorktreeLayout?, children: [MergedChildTold]) {
        self.project = project
        self.layout = layout
        self.children = children
    }
}

/// What a client tells of one child it asks the host to check.
package struct MergedChildTold: Codable, Hashable, Sendable {
    /// The child's worktree; for a workspace of several repositories, its folder.
    package var workspace: URL
    /// What a Delete of it takes from the client: its names, the project's preferences, the client's setups and tabs.
    ///
    /// For a workspace of several repositories, the name only: its projects' come with ``group``.
    package var told: DeleteTold
    /// The record and what its Delete takes from the client, for a workspace of several repositories; `nil` for any
    /// other.
    package var group: GroupDeleteRequest?
    /// True when the client's tabs there hold only agents that neither work nor wait, and nothing of the client's runs.
    ///
    /// No setup, Merge or Delete of the client's runs there either: it may go once merged. False keeps it.
    package var idle: Bool
    /// Normalized paths of its worktrees the client saw ahead of where they merge: a fast-forward merge of a branch
    /// seen ahead is its own work.
    package var seenAhead: [String]

    package init(
        workspace: URL,
        told: DeleteTold,
        group: GroupDeleteRequest? = nil,
        idle: Bool,
        seenAhead: [String] = []
    ) {
        self.workspace = workspace
        self.told = told
        self.group = group
        self.idle = idle
        self.seenAhead = seenAhead
    }
}

/// The answer of `workspace.mergedChildren`, once every child was checked and each that could go went or stayed.
package struct MergedChildrenAnswer: Codable, Hashable, Sendable {
    /// The worktrees found merged, the projects of a workspace of several repositories each on its own.
    package var merged: [MergedChild]
    /// The commits each worktree checked has outside where it merges, by normalized path: more than none is the branch
    /// seen ahead.
    package var ahead: [String: Int]

    package init(merged: [MergedChild] = [], ahead: [String: Int] = [:]) {
        self.merged = merged
        self.ahead = ahead
    }
}

/// A worktree an agent's child workspace has, found wholly in where it merges.
package struct MergedChild: Codable, Hashable, Sendable {
    /// The worktree.
    package var worktree: URL
    /// The commit its branch is at.
    package var tip: String
    /// The commit of the target branch that holds it: `tip` itself, or the one that has its changes when only they
    /// are there (a squash or a cherry-pick).
    package var commit: String
    /// The folder of the workspace of several repositories it is a project of; `nil` for any other.
    package var group: URL?
    /// The synced-file edits not carried to where it merges that kept it when it could have gone by itself; `nil` when
    /// none did, or the check did not get as far as its synced files.
    package var notCarried: LostAgentFiles?

    package init(worktree: URL, tip: String, commit: String, group: URL? = nil, notCarried: LostAgentFiles? = nil) {
        self.worktree = worktree
        self.tip = tip
        self.commit = commit
        self.group = group
        self.notCarried = notCarried
    }
}
