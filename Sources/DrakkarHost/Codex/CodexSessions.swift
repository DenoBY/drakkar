import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Codex's conversations as Drakkar knows them: whether one can go on.
struct CodexSessions: SessionStore {
    let folders: CodexFolders

    func sessions(in scope: SessionScope) async -> [SessionSummary] { [] }

    func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]> {
        AsyncStream { $0.yield([]) }
    }

    func transcript(at file: URL, of agent: AgentKind) async throws(SessionStoreError) -> [TranscriptItem] {
        throw Self.unread(file)
    }

    func followTranscript(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<[TranscriptItem], any Error> {
        AsyncThrowingStream { $0.finish(throwing: Self.unread(file)) }
    }

    func liveSessions() async -> [AgentPresence] { [] }
    func liveSessionUpdates() -> AsyncStream<[AgentPresence]> { AsyncStream { $0.yield([]) } }

    func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError) {
        throw Self.unread(session.transcript)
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

    private static func unread(_ file: URL) -> SessionStoreError {
        .readFailed(path: file.path(percentEncoded: false), reason: "Drakkar does not read Codex's conversations yet")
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
