import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct CodexSessions: SessionStore {
    let folders: CodexFolders
    let threads: CodexThreads
    let watcher: (any FolderWatcher)?
    let follower: any FileFollower

    func sessions(in scope: SessionScope) async -> [SessionSummary] {
        await threads.all().filter { $0.isIn(scope) }.compactMap(\.summary).sorted { $0.updatedAt > $1.updatedAt }
    }

    func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let updates = Task {
                let changes = watcher?.changes(under: folders.root, latency: .seconds(2))
                continuation.yield(await sessions(in: scope))
                if let changes {
                    for await batch in changes where batch.contains(where: folders.tellsOfSessions) {
                        continuation.yield(await sessions(in: scope))
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in updates.cancel() }
        }
    }

    func transcript(at file: URL, of agent: AgentKind) async throws(SessionStoreError) -> [TranscriptItem] {
        try await threads.transcript(at: file)
    }

    func followTranscript(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<[TranscriptItem], any Error> {
        let readings = followFromEnd(at: file, of: agent)
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let follow = Task {
                do {
                    for try await reading in readings where reading.mostBefore == nil {
                        continuation.yield(reading.items.compactMap(\.self))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in follow.cancel() }
        }
    }

    func followFromEnd(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<TranscriptReading, any Error> {
        CodexConversationFollow(file: file, threads: threads, follower: follower).readings()
    }

    /// The running ones are the panes' own: Codex keeps no list of its processes.
    func liveSessions() async -> [AgentPresence] { [] }
    func liveSessionUpdates() -> AsyncStream<[AgentPresence]> { AsyncStream { $0.yield([]) } }

    func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError) {
        let name = title.trimming(.whitespacesAndNewlines)
        guard !name.isEmpty else { throw .emptyTitle }
        try await threads.rename(session, to: name)
    }

    func title(of session: AgentSession, in directory: URL) async -> SessionTitle? {
        await threads.title(of: session.id)
    }

    func workedFolders() async -> [AgentProject] {
        var found: [String: AgentProject] = [:]
        for thread in await threads.all() {
            let project = AgentProject(
                folder: thread.folder,
                agent: .codex,
                sessions: 1,
                lastActivity: thread.lastActivity
            )
            if found[project.folder.path]?.add(project) == nil { found[project.folder.path] = project }
        }
        return Array(found.values)
    }

    @concurrent
    func hasTranscript(ofSession sessionID: String) async -> Bool? {
        folders.rollout(ofSession: sessionID) != nil
    }
}

struct CodexTurnsPage: Sendable {
    let turns: [CodexTurn]
    let earlier: String?
}

/// Asks Codex about its conversations and keeps the last list, which stands while Codex does not answer: sessions
/// missing from it would look removed.
actor CodexThreads {
    /// Enough for years of work; a list that never ends stops here.
    private static let pages = 100

    private let server: CodexShortServer
    private let log: DrakkarLog?
    private var listed: [CodexThread] = []

    init(server: CodexShortServer, log: DrakkarLog?) {
        self.server = server
        self.log = log
    }

    func all() async -> [CodexThread] {
        do throws(CodexQuestionError) {
            listed = try await Self.all(from: server)
        } catch {
            if error != .noProgram { log?.error("Codex did not list its sessions", error: error) }
        }
        return listed
    }

    static func all(from server: CodexShortServer) async throws(CodexQuestionError) -> [CodexThread] {
        var threads: [CodexThread] = []
        var cursor: String?
        for _ in 0..<pages {
            let page = try await server.ask(.threads(after: cursor))
            threads += (page["data"]?.arrayValue ?? []).compactMap(CodexThread.init)
            cursor = page["nextCursor"]?.stringValue
            if cursor == nil { break }
        }
        return threads
    }

    nonisolated func transcript(at file: URL) async throws(SessionStoreError) -> [TranscriptItem] {
        let id = try CodexThread.idToRead(file)
        do throws(CodexQuestionError) {
            return CodexTranscript.items(ofEach: try await turns(of: id)).flatMap(\.self)
        } catch {
            throw .notRead(file, error)
        }
    }

    nonisolated func turns(of id: String) async throws(CodexQuestionError) -> [CodexTurn] {
        let answer = try await server.ask(.thread(id, withTurns: true))
        return (answer["thread"]?["turns"]?.arrayValue ?? []).map(CodexTurn.init)
    }

    nonisolated func turns(of id: String, before cursor: String?, atMost most: Int) async throws(CodexQuestionError)
        -> CodexTurnsPage
    {
        let page = try await server.ask(.turns(of: id, before: cursor, atMost: most))
        guard let newestFirst = page["data"]?.arrayValue else { throw .noAnswer }
        return CodexTurnsPage(
            turns: newestFirst.reversed().map(CodexTurn.init),
            earlier: page["nextCursor"]?.stringValue
        )
    }

    func title(of id: String) async -> SessionTitle? {
        guard let answer = try? await server.ask(.thread(id, withTurns: false)) else { return nil }
        return answer["thread"].flatMap(CodexThread.init)?.title
    }

    func rename(_ session: SessionSummary, to name: String) async throws(SessionStoreError) {
        do throws(CodexQuestionError) {
            _ = try await server.ask(.rename(session.id, to: name))
        } catch {
            throw .writeFailed(path: session.transcript.path(percentEncoded: false), reason: ErrorText.of(error))
        }
    }
}

extension CodexFolders {
    /// Its other files change with every question Drakkar asks.
    fileprivate func tellsOfSessions(_ event: FileEvent) -> Bool {
        event.flags.contains(.mustRescan) || event.path.hasSuffix(".jsonl") && event.path.contains("/sessions/")
            || event.path.hasSuffix("/session_index.jsonl")
    }
}

extension CodexThread {
    fileprivate func isIn(_ scope: SessionScope) -> Bool {
        let path = PathKey.normalized(folder)
        return scope.directories.contains { PathKey.normalized($0) == path }
            || scope.workspacesFolders.contains { PathKey.isWithin(path, PathKey.normalized($0)) }
    }
}
