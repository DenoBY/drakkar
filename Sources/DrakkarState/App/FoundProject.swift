import Foundation

/// A folder Claude Code has worked in, from its transcripts in `~/.claude/projects`.
nonisolated package struct FoundProject: Sendable, Hashable {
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

/// Lists the folders Claude Code has worked in.
nonisolated package protocol ClaudeProjectFinder: Sendable {
    /// Folders that still exist on disk, most recently active first.
    func projects() async -> [FoundProject]
}
