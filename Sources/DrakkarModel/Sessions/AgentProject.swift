#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A folder agents have worked in, from the sessions they keep.
package struct AgentProject: Codable, Sendable, Hashable {
    package struct Work: Codable, Sendable, Hashable {
        package var agent: AgentKind
        package var sessions: Int
        /// When the newest session was last written.
        package var lastActivity: Date
    }

    /// The working directory of the sessions.
    package var folder: URL
    /// In the order of ``AgentKind/agents``, each agent once.
    package private(set) var work: [Work]

    /// A folder as the reader of one agent's sessions tells it.
    package init(folder: URL, agent: AgentKind, sessions: Int, lastActivity: Date) {
        self.folder = folder
        work = [Work(agent: agent, sessions: sessions, lastActivity: lastActivity)]
    }

    package var sessions: Int { work.reduce(0) { $0 + $1.sessions } }

    /// When the newest session was last written.
    package var lastActivity: Date { work.map(\.lastActivity).max() ?? .distantPast }

    /// The folder with the sessions of `agents` alone; `nil` when they have none there.
    package func only(_ agents: [AgentKind]) -> AgentProject? {
        var own = self
        own.work.removeAll { !agents.contains($0.agent) }
        return own.work.isEmpty ? nil : own
    }

    package mutating func add(_ other: AgentProject) {
        for more in other.work {
            if let index = work.firstIndex(where: { $0.agent == more.agent }) {
                work[index].sessions += more.sessions
                work[index].lastActivity = max(work[index].lastActivity, more.lastActivity)
            } else {
                work.append(more)
            }
        }
        work = AgentKind.agents.compactMap { kind in work.first { $0.agent == kind } }
    }
}

package protocol AgentProjectFinder: Sendable {
    /// Folders that still exist on disk, most recently active first.
    func projects() async -> [AgentProject]
}
