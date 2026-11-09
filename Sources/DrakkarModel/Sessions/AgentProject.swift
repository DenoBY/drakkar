#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A folder an agent has worked in, from the sessions it keeps.
package struct AgentProject: Codable, Sendable, Hashable {
    /// The working directory of the sessions.
    package var folder: URL
    /// Number of sessions.
    package var sessions: Int
    /// When the newest session was last written.
    package var lastActivity: Date

    package init(folder: URL, sessions: Int, lastActivity: Date) {
        self.folder = folder
        self.sessions = sessions
        self.lastActivity = lastActivity
    }
}

/// Lists the folders an agent has worked in.
package protocol AgentProjectFinder: Sendable {
    /// Folders that still exist on disk, most recently active first.
    func projects() async -> [AgentProject]
}
