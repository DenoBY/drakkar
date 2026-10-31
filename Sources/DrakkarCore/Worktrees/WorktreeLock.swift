import Foundation

/// A lock an agent Drakkar runs took on one of its copies while its process runs.
package struct AgentLock: Sendable, Hashable {
    /// What the lock protects.
    package enum Holder: String, Sendable, Hashable {
        /// A subagent's isolated copy.
        case subagent
        /// A copy a session of the agent runs in, such as one made by `claude --worktree`.
        case session
    }

    package var agent: AgentKind
    package var holder: Holder
    /// The name the agent gave the subagent or the session.
    package var name: String
    package var pid: Int
    /// The process's `ps -o lstart=` time, when the agent wrote it: a reused pid is told apart by it.
    package var start: String?

    package init(agent: AgentKind, holder: Holder, name: String, pid: Int, start: String?) {
        self.agent = agent
        self.holder = holder
        self.name = name
        self.pid = pid
        self.start = start
    }
}

/// Who holds a worktree lock, read from the reason given to `git worktree lock --reason`.
package enum WorktreeLock: Sendable, Hashable {
    /// A lock an agent Drakkar runs took, as its adapter reads it.
    case agentLock(AgentLock)
    /// A lock Drakkar took; the text after `drakkar `.
    case drakkar(String)
    /// Any other lock; empty for a lock without a reason.
    case other(String)

    /// The word that starts every lock reason Drakkar writes.
    package static let drakkarPrefix = "drakkar"

    /// Reads a lock reason.
    ///
    /// - Parameters:
    ///   - reason: The reason `git worktree list` prints.
    ///   - agents: The agents whose adapters read their own locks.
    package init(reason: String, agents: AgentRegistry) {
        if let lock = agents.readLock(reason) {
            self = .agentLock(lock)
        } else if reason == Self.drakkarPrefix {
            self = .drakkar("")
        } else if reason.hasPrefix(Self.drakkarPrefix + " ") {
            self = .drakkar(String(reason.dropFirst(Self.drakkarPrefix.count + 1)))
        } else {
            self = .other(reason)
        }
    }

    /// Returns the reason Drakkar passes to `git worktree lock --reason`.
    package static func drakkarReason(_ detail: String) -> String {
        detail.isEmpty ? drakkarPrefix : "\(drakkarPrefix) \(detail)"
    }
}
