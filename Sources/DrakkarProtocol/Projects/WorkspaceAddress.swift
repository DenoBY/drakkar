import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How a client without the machine's paths names a folder of its projects.
package enum WorkspaceAddress: Codable, Hashable, Sendable {
    case main(project: ProjectID)
    /// A workspace by ``ProjectWorkspace/id``, which is ``AgentWorkspace/id`` too.
    case workspace(project: ProjectID, id: UUID)
    /// Where the agent of the pane works: an agent's copy and a worktree Drakkar did not make have no id of their own.
    case agent(String)
    /// A worktree an agent made, by ``AgentWorktree/id``.
    case agentWorktree(project: ProjectID, id: String)
}
