import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct MachineSessions: SessionStore {
    private let agents: [(kind: AgentKind, sessions: AgentSessions)]

    init(_ agents: [(kind: AgentKind, sessions: AgentSessions)]) {
        self.agents = agents
    }

    private var stores: [any SessionStore] { agents.map(\.sessions.store) }

    private func store(of agent: AgentKind) -> (any SessionStore)? {
        agents.first { $0.kind == agent }?.sessions.store
    }

    func transcript(of session: AgentSession) async -> URL? {
        await agents.first { $0.kind == session.agent }?.sessions.transcript(session.id)
    }

    /// The folders to open as projects that the agents worked in, newest first.
    @concurrent
    func projects(worktreesRoot: URL?) async -> [AgentProject] {
        await folders().merged().toOpen(worktreesRoot: worktreesRoot)
    }

    @concurrent
    func agents(in folders: [URL]) async -> [AgentKind] {
        await self.folders().agents(in: folders)
    }

    private func folders() async -> [AgentProject] {
        var told: [AgentProject] = []
        for agent in agents { told += await agent.sessions.folders() }
        return told
    }

    func sessions(in scope: SessionScope) async -> [SessionSummary] {
        var listed: [[SessionSummary]] = []
        for store in stores { listed.append(await store.sessions(in: scope)) }
        return Self.newestFirst(listed)
    }

    func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]> {
        Self.latest(of: stores.map { $0.sessionUpdates(in: scope) }, merging: Self.newestFirst)
    }

    private static func newestFirst(_ listed: [[SessionSummary]]) -> [SessionSummary] {
        guard listed.count > 1 else { return listed.first ?? [] }
        return listed.joined().sorted { $0.updatedAt > $1.updatedAt }
    }

    func transcript(at file: URL, of agent: AgentKind) async throws(SessionStoreError) -> [TranscriptItem] {
        guard let store = store(of: agent) else { throw Self.noStore(of: agent, for: file) }
        return try await store.transcript(at: file, of: agent)
    }

    func followTranscript(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<[TranscriptItem], any Error> {
        store(of: agent)?.followTranscript(at: file, of: agent)
            ?? AsyncThrowingStream { $0.finish(throwing: Self.noStore(of: agent, for: file)) }
    }

    func followFromEnd(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<TranscriptReading, any Error> {
        store(of: agent)?.followFromEnd(at: file, of: agent)
            ?? AsyncThrowingStream { $0.finish(throwing: Self.noStore(of: agent, for: file)) }
    }

    func liveSessions() async -> [AgentPresence] {
        var live: [AgentPresence] = []
        for store in stores { live += await store.liveSessions() }
        return live
    }

    func liveSessionUpdates() -> AsyncStream<[AgentPresence]> {
        Self.latest(of: stores.map { $0.liveSessionUpdates() }) { Array($0.joined()) }
    }

    func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError) {
        guard let store = store(of: session.agent) else {
            throw Self.noStore(of: session.agent, for: session.transcript)
        }
        try await store.rename(session, to: title)
    }

    func hasTranscript(ofSession sessionID: String) async -> Bool? {
        var isKnown = true
        for store in stores {
            guard let found = await store.hasTranscript(ofSession: sessionID) else {
                isKnown = false
                continue
            }
            if found { return true }
        }
        return isKnown ? false : nil
    }

    func title(of session: AgentSession, in directory: URL) async -> SessionTitle? {
        await store(of: session.agent)?.title(of: session, in: directory)
    }

    func saveIndex() async {
        for store in stores { await store.saveIndex() }
    }

    private static func noStore(of agent: AgentKind, for file: URL) -> SessionStoreError {
        .readFailed(path: file.path(percentEncoded: false), reason: "This machine runs no \(agent.displayName).")
    }

    /// Nothing comes before every stream told its first value: a list without one agent's sessions would look as if
    /// they were gone.
    private static func latest<Value: Sendable>(
        of streams: [AsyncStream<Value>],
        merging merge: @escaping @Sendable ([Value]) -> Value
    ) -> AsyncStream<Value> {
        if streams.count == 1 { return streams[0] }
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let values = Mutex([Value?](repeating: nil, count: streams.count))
            let reading = Task {
                await withTaskGroup(of: Void.self) { group in
                    for (index, stream) in streams.enumerated() {
                        group.addTask {
                            for await value in stream {
                                values.withLock { values in
                                    values[index] = value
                                    let told = values.compactMap(\.self)
                                    if told.count == values.count { continuation.yield(merge(told)) }
                                }
                            }
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in reading.cancel() }
        }
    }
}
