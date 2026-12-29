import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A worktree an agent made for a helper of its own, as the Mac's sidebar shows it under its workspace.
package struct AgentWorktree: Codable, Hashable, Sendable, Identifiable {
    package struct State: RawRepresentable, Codable, Hashable, Sendable {
        package let rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }

        package static let working = State(rawValue: "working")
        /// Its agent was stopped half-way: work is left.
        package static let abandoned = State(rawValue: "abandoned")
        /// Its agent is done, and the workspace lacks its work.
        package static let unmerged = State(rawValue: "unmerged")
        /// Work is left; whether its agent comes back is not known.
        package static let noAgentRunning = State(rawValue: "noAgentRunning")
        package static let merged = State(rawValue: "merged")
        /// It holds nothing its workspace lacks.
        package static let clean = State(rawValue: "clean")
        /// Its folder is gone.
        package static let missing = State(rawValue: "missing")
        /// Its work could not be read.
        package static let unread = State(rawValue: "unread")
    }

    package var id: String
    package var name: String
    package var branch: String?
    /// The agent that made it, as the user knows it.
    package var agentName: String
    /// The pane of the agent it works for, while that pane is there.
    package var agentID: String?
    package var isOfSeveralRepositories: Bool
    package var state: State
    /// Lines against the workspace's branch, the uncommitted ones too.
    package var additions: Int
    package var deletions: Int
    /// How many agent files it changed, when that is all it holds.
    package var agentFileEdits: Int?

    package init(
        id: String,
        name: String,
        branch: String?,
        agentName: String,
        agentID: String?,
        isOfSeveralRepositories: Bool = false,
        state: State,
        additions: Int = 0,
        deletions: Int = 0,
        agentFileEdits: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.branch = branch
        self.agentName = agentName
        self.agentID = agentID
        self.isOfSeveralRepositories = isOfSeveralRepositories
        self.state = state
        self.additions = additions
        self.deletions = deletions
        self.agentFileEdits = agentFileEdits
    }
}
