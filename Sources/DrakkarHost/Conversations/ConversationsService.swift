import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct ConversationsService: CallService {
    let lists: ConversationLists
    let sessions: MachineSessions
    let beats: AgentBeats
    let watcher: (any FolderWatcher)?
    let follows = ConversationFollows()

    var group: String { "conversations" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(ConversationsCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        switch request {
        case .list(let scope):
            return .streamed(try await lists.list(scope))
        case .follow(let address, let id):
            return try await follow(address, id: id, for: call)
        case .earlier(let id):
            try follows.find(id, of: call.connection).askEarlier()
            return .value(Empty())
        case .item(let id, let revision, let number):
            return .streamed(try follows.find(id, of: call.connection).item(number, of: revision))
        case .stop(let id):
            (try? follows.find(id, of: call.connection))?.stop()
            return .value(Empty())
        case .rename(let address, let title):
            try await rename(address, to: try GivenName(title))
            return .value(Empty())
        }
    }

    private func rename(_ address: ConversationAddress, to name: GivenName) async throws(HostError) {
        let summary = try await lists.summary(of: address)
        do throws(SessionStoreError) {
            try await sessions.rename(summary, to: name.text)
        } catch {
            log.error("A device's name of a conversation was not kept", error: error)
            throw .internal
        }
        await lists.renamed(AgentSession(agent: summary.agent, id: summary.id), to: name.text)
    }

    private func follow(
        _ address: ConversationAddress,
        id: UUID,
        for call: HostCall
    ) async throws(HostError) -> CallReply {
        guard let watcher, watcher.canWatch else { throw .refused(.notOnThisMachine) }
        let source = try await source(of: address)
        let follow = try follows.begin(id, of: call.connection, atMost: call.peer.mostConversations)
        let (follows, connection) = (follows, call.connection)
        return .live { stream in
            let work = Task {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await read(source, for: follow) }
                    await follow.run { line in
                        guard await stream.write(line: line) else { return false }
                        try? await Task.sleep(for: ConversationFollow.pause)
                        return !Task.isCancelled
                    }
                    group.cancelAll()
                }
            }
            follow.ends(work)
            await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                follow.stop()
            }
            follows.ended(id, of: connection)
            stream.finish()
        }
    }

    private enum Source {
        case agent(String)
        case file(URL, AgentSession)
    }

    private func source(of address: ConversationAddress) async throws(HostError) -> Source {
        switch address {
        case .agent(let agentID):
            guard lists.knows(agentID) else { throw .notFound }
            return .agent(agentID)
        case .session(let session, let scope):
            return .file(try await lists.transcript(of: session, in: scope), session)
        }
    }

    private func read(_ source: Source, for follow: ConversationFollow) async {
        switch source {
        case .agent(let agentID):
            await readSessions(ofAgent: agentID, for: follow)
        case .file(let file, let session):
            do {
                try await read(file, of: session, for: follow)
            } catch {
                guard !Task.isCancelled else { return }
                follow.fail(ErrorText.of(error))
            }
        }
    }

    private func read(_ file: URL, of session: AgentSession, for follow: ConversationFollow) async throws {
        for try await transcript in sessions.followFromEnd(at: file, of: session.agent) {
            guard !Task.isCancelled else { return }
            follow.offer(transcript, of: session)
        }
    }

    private func readSessions(ofAgent agentID: String, for follow: ConversationFollow) async {
        var current: AgentSession?
        var reading: Task<Void, Never>?
        if await lists.session(ofAgent: agentID) == nil { follow.offerNothing(of: nil) }
        for await _ in beats.beats(of: agentID) {
            guard let session = await lists.session(ofAgent: agentID), session != current else { continue }
            reading?.cancel()
            await reading?.value
            current = session
            reading = Task { await keepReading(session, for: follow) }
        }
        reading?.cancel()
        await reading?.value
    }

    private static let pauseBeforeAnotherTry: Duration = .seconds(2)

    /// A session has no transcript before its first prompt, its file may be moved, and its agent's program may not
    /// answer for a while: the client goes on seeing what it has.
    private func keepReading(_ session: AgentSession, for follow: ConversationFollow) async {
        var lastFailure: String?
        while !Task.isCancelled {
            if let file = await sessions.transcript(of: session) {
                do {
                    try await read(file, of: session, for: follow)
                } catch {
                    let failure = ErrorText.of(error)
                    if failure != lastFailure { log.error("An agent's conversation was not read", error: error) }
                    lastFailure = failure
                }
            }
            guard !Task.isCancelled else { return }
            follow.offerNothing(of: session)
            try? await Task.sleep(for: Self.pauseBeforeAnotherTry)
        }
    }

    private var log: DrakkarLog { lists.log }
}

extension LiveStream {
    fileprivate func write(line: ConversationLine) async -> Bool {
        guard let encoded = try? RPCCoding.encoder.encode(line) else { return false }
        do {
            try await write(Array(encoded) + [UInt8(ascii: "\n")])
            return true
        } catch {
            return false
        }
    }
}
