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
            follows.end(id, of: call.connection)
            return .value(Empty())
        }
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
            let reading = Task { await read(source, for: follow) }
            await withTaskCancellationHandler {
                await follow.run { line in
                    guard await stream.write(line: line) else { return false }
                    try? await Task.sleep(for: ConversationFollow.pause)
                    return !Task.isCancelled
                }
            } onCancel: {
                follow.stop()
            }
            reading.cancel()
            follows.end(id, of: connection)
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
            guard try await lists.knows(agentID) else { throw .notFound }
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
        for try await items in sessions.followTranscript(at: file, of: session.agent) {
            guard !Task.isCancelled else { return }
            follow.offer(items, of: session)
        }
    }

    /// A session has no transcript before its first prompt, and one that ends may go on in another: every beat of the
    /// agent looks again.
    private func readSessions(ofAgent agentID: String, for follow: ConversationFollow) async {
        var current: AgentSession?
        var reading: Task<Void, Never>?
        defer { reading?.cancel() }
        for await _ in beats.beats(of: agentID) {
            guard let session = await lists.session(ofAgent: agentID) else { continue }
            guard session != current || reading == nil else { continue }
            if session != current {
                reading?.cancel()
                await reading?.value
                reading = nil
                current = session
            }
            guard let file = await sessions.transcript(of: session) else {
                follow.offer([], of: session)
                continue
            }
            reading = Task {
                do {
                    try await read(file, of: session, for: follow)
                } catch {
                    log.error("An agent's conversation is read no more", error: error)
                }
            }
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
