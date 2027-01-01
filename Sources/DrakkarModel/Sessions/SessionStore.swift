#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The folders whose agent sessions a project lists.
package struct SessionScope: Codable, Sendable, Hashable {
    /// A project root and its worktrees.
    package var directories: [URL]
    /// Folders that hold the project's copies.
    ///
    /// Such as `~/.drakkar/worktrees/<repoKey>`, `<root>/.worktrees` and the folders where the agent
    /// makes its own copies; sessions of copies removed from them are listed too. Empty lists
    /// `directories` only.
    package var workspacesFolders: [URL]

    package init(directories: [URL], workspacesFolders: [URL] = []) {
        self.directories = directories
        self.workspacesFolders = workspacesFolders
    }
}

/// An agent's sessions on disk: transcripts, the running processes, renames.
package protocol SessionStore: Sendable {
    /// Lists the sessions that ran in a project.
    ///
    /// - Parameter scope: A project root, its worktrees and the folder of its workspaces.
    /// - Returns: Summaries newest first; transcripts that say nothing about their folder are left out.
    func sessions(in scope: SessionScope) async -> [SessionSummary]

    /// Streams the summaries of `scope` now and after every change to their transcripts.
    ///
    /// The stream ends when the iteration ends.
    func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]>

    /// Reads and parses a whole transcript.
    ///
    /// - Throws: `SessionStoreError.readFailed`.
    func transcript(at file: URL, of agent: AgentKind) async throws(SessionStoreError) -> [TranscriptItem]

    /// Streams the transcript of a live session: the whole of it first, then again after every append.
    ///
    /// The stream fails with `FileWatchError` when the file does not exist yet (a new session
    /// writes it on the first prompt), and ends when the file is deleted or the iteration ends.
    func followTranscript(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<[TranscriptItem], any Error>

    /// Streams the transcript of a live session as ``followTranscript(at:of:)`` does, but a long one by its end first
    /// and whole once it is read.
    func followFromEnd(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<TranscriptReading, any Error>

    /// Running agent processes; those that are gone are left out.
    func liveSessions() async -> [AgentPresence]

    /// Streams the running processes now and after every change.
    ///
    /// A process that dies without telling shows up as gone at the next change.
    func liveSessionUpdates() -> AsyncStream<[AgentPresence]>

    /// Renames a session the way the agent's own rename does, so the agent shows the new title too.
    ///
    /// - Throws: `SessionStoreError.emptyTitle`, or `.writeFailed`.
    func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError)

    /// Tells whether the transcript of a session is anywhere among the agent's sessions, whatever folder
    /// it ran in: a resume finds it in any of them. Reads only.
    ///
    /// - Returns: `nil` when it cannot be told, as when the machine is not connected.
    func hasTranscript(ofSession sessionID: String) async -> Bool?

    /// Writes what the store keeps between launches now, not after its usual pause; called before quitting.
    func saveIndex() async

    /// Reads what a live session is called from its transcript: its rename, the title the agent gave it, else its
    /// first prompt.
    ///
    /// - Parameters:
    ///   - session: The session.
    ///   - directory: The folder the session started in, where its transcript is looked for first.
    /// - Returns: `nil` while the session has no transcript or nothing to call it by, and when it cannot be told.
    func title(of session: AgentSession, in directory: URL) async -> SessionTitle?
}

extension SessionStore {
    package func followFromEnd(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<TranscriptReading, any Error> {
        let transcripts = followTranscript(at: file, of: agent)
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let follow = Task {
                do {
                    for try await items in transcripts { continuation.yield(TranscriptReading(items: items)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in follow.cancel() }
        }
    }

    package func saveIndex() async {}

    package func title(of session: AgentSession, in directory: URL) async -> SessionTitle? { nil }

    /// Lists the sessions that ran in `directories`, without those of removed workspaces.
    package func sessions(in directories: [URL]) async -> [SessionSummary] {
        await sessions(in: SessionScope(directories: directories))
    }
}

/// A session file Drakkar could not read or write.
package enum SessionStoreError: Error, Codable, Sendable, Hashable {
    /// The title has nothing but whitespace.
    case emptyTitle
    case readFailed(path: String, reason: String)
    case writeFailed(path: String, reason: String)
}

extension SessionStoreError: UserFacingError {
    package var sentence: String {
        switch self {
        case .emptyTitle: "The name is empty."
        case .readFailed(_, let reason), .writeFailed(_, let reason): reason
        }
    }
}
