import Foundation

/// A folder Claude Code has worked in, offered on the first run.
package struct FoundProject: Sendable, Hashable {
    /// The working directory of the sessions.
    package var folder: URL
    /// Number of session transcripts.
    package var sessions: Int
    /// When the newest transcript was last written.
    package var lastActivity: Date

    package init(folder: URL, sessions: Int, lastActivity: Date) {
        self.folder = folder
        self.sessions = sessions
        self.lastActivity = lastActivity
    }
}
