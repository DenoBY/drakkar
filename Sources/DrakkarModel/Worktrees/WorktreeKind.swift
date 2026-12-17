#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The agent a worktree belongs to.
package struct AgentWorktreeOwner: Sendable, Hashable, Codable {
    /// `AgentWorktreeConvention.id` of the agent.
    package var agent: String
    package var displayName: String
    /// True when the agent removes the worktree itself once done, such as a Claude subagent's copy.
    package var isDisposable: Bool
    /// True when the agent locks the worktree while it works there (``AgentWorktreeConvention/locksCopies``).
    package var locksCopies: Bool

    package init(agent: String, displayName: String, isDisposable: Bool = false, locksCopies: Bool = false) {
        self.agent = agent
        self.displayName = displayName
        self.isDisposable = isDisposable
        self.locksCopies = locksCopies
    }
}

/// What a worktree of the repository is to Drakkar.
package enum WorktreeKind: Sendable, Hashable, Codable {
    /// The main checkout.
    case main
    /// A workspace Drakkar made.
    case workspace
    /// A worktree right in the repository's in-repository folder (`<repo>/.worktrees/<name>`) without a marker.
    case inRepositoryWorkspace
    /// A copy a coding agent made.
    case agent(AgentWorktreeOwner)
    /// A worktree nobody known made.
    case external

    // The wire and the data files keep the in-repository workspace under its former name.
    private enum CodingKeys: String, CodingKey {
        case main, workspace, agent, external
        case inRepositoryWorkspace = "legacyWorkspace"
    }

    /// True for a workspace Drakkar made, under the workspace root or the in-repository folder.
    package var isWorkspace: Bool {
        self == .workspace || self == .inRepositoryWorkspace
    }
}

/// A worktree with what Drakkar knows about it.
package struct ClassifiedWorktree: Sendable, Hashable, Codable {
    package var worktree: Worktree
    package var kind: WorktreeKind
    /// The worktree this one is shown under; `nil` for the main checkout and external worktrees.
    package var parent: URL?
    package var lock: WorktreeLock?
    package var marker: DrakkarWorktreeMarker?

    package init(
        worktree: Worktree,
        kind: WorktreeKind,
        parent: URL? = nil,
        lock: WorktreeLock? = nil,
        marker: DrakkarWorktreeMarker? = nil
    ) {
        self.worktree = worktree
        self.kind = kind
        self.parent = parent
        self.lock = lock
        self.marker = marker
    }
}
