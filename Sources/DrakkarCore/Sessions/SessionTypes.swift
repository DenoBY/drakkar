import Foundation

/// A Claude Code session as listed in Sessions mode.
package struct SessionSummary: Sendable, Hashable, Identifiable {
    package var id: String
    /// Working directory the session ran in.
    package var cwd: URL
    /// Title by priority: `/rename`, the generated title, the first prompt.
    package var title: String
    package var branch: String?
    package var messageCount: Int
    package var startedAt: Date?
    package var updatedAt: Date
    /// True for sessions started by the SDK or `claude -p`.
    package var isSDK: Bool
    /// Path of the transcript `.jsonl`.
    package var transcript: URL

    package init(
        id: String,
        cwd: URL,
        title: String,
        branch: String?,
        messageCount: Int,
        startedAt: Date?,
        updatedAt: Date,
        isSDK: Bool,
        transcript: URL
    ) {
        self.id = id
        self.cwd = cwd
        self.title = title
        self.branch = branch
        self.messageCount = messageCount
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.isSDK = isSDK
        self.transcript = transcript
    }
}

/// One rendered block of a session transcript.
package enum TranscriptItem: Sendable, Hashable {
    /// A prompt typed by the user; prompts are the navigation stops.
    case prompt(text: String, date: Date?)
    /// Markdown text of an answer.
    case answer(markdown: String)
    /// A tool call such as `Bash(git status)` with its output under `⎿`.
    case toolCall(name: String, argument: String, output: String, isError: Bool)
    /// A file edit with its diff.
    case edit(path: String, hunks: [Hunk], additions: Int, deletions: Int)
    /// Consecutive search and read calls folded into one line.
    case exploration(patterns: Int, reads: Int, listings: Int, fetches: Int)
    /// A notice such as `Interrupted by user` or a rejected call.
    case notice(text: String, isError: Bool)
}
