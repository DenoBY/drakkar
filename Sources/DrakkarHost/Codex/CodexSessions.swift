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
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let follow = Task {
                do {
                    let sizeBeforeReading = Self.size(of: file)
                    continuation.yield(try await threads.transcript(at: file))
                    for await _ in appends(to: file, from: sizeBeforeReading) {
                        continuation.yield(try await threads.transcript(at: file))
                        // A turn at work writes several times a second, and each reading is of the whole conversation.
                        try await Task.sleep(for: .seconds(1))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in follow.cancel() }
        }
    }

    private static func size(of file: URL) -> UInt64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        return attributes?[.size] as? UInt64 ?? 0
    }

    private func appends(to file: URL, from size: UInt64) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let reading = Task {
                do {
                    for try await _ in follower.appends(to: file, from: size) { continuation.yield() }
                } catch {
                    // The conversation stays as it was read.
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in reading.cancel() }
        }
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

    func projects(worktreesRoot: URL?) async -> [AgentProject] {
        let workspaces = WorkspaceFolders(worktreesRoot: worktreesRoot)
        var found: [String: AgentProject] = [:]
        for thread in await threads.all() {
            let path = PathKey.plain(thread.folder)
            guard !workspaces.hold(path), PathKey.realIfPresent(path) != nil else { continue }
            found[PathKey.standard(path), default: AgentProject(thread)].add(thread)
        }
        return found.values.sorted { $0.lastActivity > $1.lastActivity }
    }

    /// Codex names the file of a conversation `sessions/<year>/<month>/<day>/rollout-<time>-<id>.jsonl`.
    @concurrent
    func hasTranscript(ofSession sessionID: String) async -> Bool? {
        Self.holds("-\(sessionID).jsonl", in: folders.sessions, depth: 3)
    }

    /// Whether a file `depth` folders down in `folder` ends with `suffix`; the newest dates are looked through first.
    private static func holds(_ suffix: String, in folder: URL, depth: Int) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        guard depth > 0 else { return names.contains { $0.hasSuffix(suffix) } }
        return names.sorted(by: >).contains {
            holds(suffix, in: folder.appending(path: $0, directoryHint: .isDirectory), depth: depth - 1)
        }
    }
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
        var threads: [CodexThread] = []
        var cursor: String?
        do throws(CodexQuestionError) {
            for _ in 0..<Self.pages {
                let page = try await server.ask(.threads(after: cursor))
                threads += (page["data"]?.arrayValue ?? []).compactMap(CodexThread.init)
                cursor = page["nextCursor"]?.stringValue
                if cursor == nil { break }
            }
            listed = threads
        } catch {
            if error != .noProgram { log?.notice("Codex did not list its sessions", detail: error.sentence) }
        }
        return listed
    }

    func transcript(at file: URL) async throws(SessionStoreError) -> [TranscriptItem] {
        let path = file.path(percentEncoded: false)
        guard let id = CodexThread.id(ofFile: file) else {
            throw .readFailed(path: path, reason: "This is no conversation of Codex.")
        }
        do throws(CodexQuestionError) {
            let answer = try await server.ask(.thread(id, withTurns: true))
            return CodexTranscript.items(ofTurns: answer["thread"]?["turns"]?.arrayValue ?? [])
        } catch {
            throw .readFailed(path: path, reason: error.sentence)
        }
    }

    func title(of id: String) async -> SessionTitle? {
        guard let answer = try? await server.ask(.thread(id, withTurns: false)) else { return nil }
        return answer["thread"].flatMap(CodexThread.init)?.title
    }

    func rename(_ session: SessionSummary, to name: String) async throws(SessionStoreError) {
        do throws(CodexQuestionError) {
            _ = try await server.ask(.rename(session.id, to: name))
        } catch {
            throw .writeFailed(path: session.transcript.path(percentEncoded: false), reason: error.sentence)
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

extension AgentProject {
    fileprivate init(_ thread: CodexThread) {
        self.init(folder: thread.folder, sessions: 0, lastActivity: thread.lastActivity)
    }

    fileprivate mutating func add(_ thread: CodexThread) {
        sessions += 1
        lastActivity = max(lastActivity, thread.lastActivity)
    }
}

/// Codex's sessions stay on their machine.
struct NoCodexSessionsToMove: AgentSessionMoving {
    func export(_ move: UUID, workspace: URL, workspaceID: UUID) async throws -> SessionsExport {
        SessionsExport(sessions: [], files: [:], package: nil)
    }
    func size(of workspace: URL, workspaceID: UUID) -> UInt64 { 0 }
    func `import`(
        _ move: UUID,
        workspace: URL,
        workspaceID: UUID,
        files: [String: String]
    ) async throws -> SessionsImport {
        SessionsImport(transcripts: [:])
    }
    func release(_ move: UUID) async throws {}
    func abort(_ move: UUID) async throws {}
    func sessions(laidBy move: UUID) -> [String] { [] }
    func changed(laidBy move: UUID) -> [String] { [] }
    func takeBack(laidBy move: UUID) {}
}
