import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The engine of a host: it serves its clients' connections and answers their calls, the same in the app
/// for this Mac as in `drakkar-host` on a server.
///
/// - A connection starts with `host.initialize`; any other call before it is refused with `unauthorized`.
/// - A method the engine does not know gets JSON-RPC `methodNotFound`, which a client reads as a host of
///   another build.
/// - Calls run side by side. A read listens to `$/cancel`; a change that carries a `requestKey` runs once
///   for all its repeats (``ChangeMemory``) and runs to its end.
/// - A result that can outgrow an RPC frame goes on a stream the answer names (`StreamedAnswer`).
/// - The machine it runs on comes in through `HostPlatform`; a daemon of its own, on a server, through
///   `HostDaemonControl`.
package actor HostEngine {
    /// Who the host is in the handshake.
    package struct Identity: Sendable, Hashable {
        package var hostId: HostID
        /// The build the host runs: a Mac's client asks for its own build exactly.
        package var build: String

        package init(hostId: HostID, build: String) {
            self.hostId = hostId
            self.build = build
        }
    }

    package nonisolated let identity: Identity
    /// The run of this engine: it keeps no `requestKey` results from an earlier one.
    private let runId = UUID()
    private let platform: any HostPlatform
    private let daemon: (any HostDaemonControl)?
    private let configuration: FrameConnection.Configuration
    private var clients: [ObjectIdentifier: Client] = [:]
    private let services: [String: any CallService]
    private let changes = ChangeMemory()
    /// The journal of events clients subscribe to with `events.subscribe`.
    private var journal: EventJournal

    /// How long a daemon that gave way waits for its caller to hang up on the answer before it ends anyway.
    static let hangUpWait: Duration = .seconds(10)

    /// - Parameters:
    ///   - identity: Who the host is in the handshake.
    ///   - platform: The machine the engine runs on.
    ///   - daemon: The daemon the engine runs in, `nil` inside the app.
    ///   - configuration: The limits and timings of its connections.
    package init(
        identity: Identity,
        platform: any HostPlatform,
        daemon: (any HostDaemonControl)? = nil,
        configuration: FrameConnection.Configuration = FrameConnection.Configuration()
    ) {
        self.identity = identity
        journal = EventJournal(hostId: identity.hostId, capacity: Self.journalCapacity)
        self.platform = platform
        self.daemon = daemon
        self.configuration = configuration
        let git = CLIGitClient(runner: platform.processes, trash: { try platform.trash($0) }, log: platform.log)
        let files = DiskFiles(runner: platform.processes, trash: { try platform.trash($0) })
        let services: [any CallService] = [
            GitService(git: git),
            FilesService(files: files, watcher: platform.watcher, watches: Watches()),
            SearchService(files: files),
            TerminalService(terminals: platform.terminals, attachments: Attachments()),
            ReviewService(rollbacker: BlockRollbacker(git: git, files: files)),
        ]
        self.services = Dictionary(uniqueKeysWithValues: services.map { ($0.group, $0) })
    }

    /// Events the journal keeps for a client that comes back: one that missed more gets a snapshot.
    static let journalCapacity = 4096

    /// How many outcomes of changes the engine keeps for repeats.
    var rememberedChanges: Int {
        get async { await changes.count }
    }

    /// How many connections the engine serves: one ends when either side closes it.
    package var connectionCount: Int { clients.count }

    /// Serves a connection over `transport` until it ends.
    ///
    /// - Parameter transport: A fresh transport from a client.
    package func accept(_ transport: any HostTransport) async {
        await accept(transport, configuration: configuration)
    }

    private func accept(_ transport: any HostTransport, configuration: FrameConnection.Configuration) async {
        let connection = FrameConnection(transport: transport, role: .host, configuration: configuration)
        let key = ObjectIdentifier(connection)
        clients[key] = Client(connection: connection)
        await connection.start()
        Task { [weak self] in
            for await stream in connection.laggingStreams {
                await self?.lagged(stream, from: key)
            }
        }
        Task { [weak self] in
            for await message in connection.rpcMessages {
                await self?.received(message, from: key)
            }
            await self?.ended(key)
        }
    }

    /// Opens a connection in memory, framed as over ssh: the app reaches this Mac's own host so.
    ///
    /// In memory the connection has no heartbeat: it cannot drop silently, and PINGs would only wake
    /// the Mac.
    ///
    /// - Returns: The client's end.
    package func connectInMemory() async -> any HostTransport {
        let (client, host) = InMemoryTransport.pair()
        var configuration = configuration
        configuration.pingInterval = nil
        await accept(host, configuration: configuration)
        return client
    }

    // MARK: - Calls

    private func received(_ message: [UInt8], from key: ObjectIdentifier) async {
        guard let connection = clients[key]?.connection else { return }
        let envelope: RPCEnvelope
        do {
            envelope = try RPCEnvelope(json: message)
        } catch {
            send(RPCFailure(id: nil, error: error), on: connection)
            return
        }
        switch envelope {
        case .request(let id, let method):
            answer(id, method, message, from: key)
        case .notification(let method) where method == RPCNotificationMethod.cancel.name:
            guard let cancel = try? RPCCoding.decode(RPCNotification<CancelParams>.self, from: message) else { return }
            clients[key]?.running[cancel.params.id]?.cancel()
        case .notification:
            // A newer client's other notifications are additive.
            break
        case .success, .failure:
            // The host calls no client: a client that answers one disagrees with it about the protocol.
            platform.log.error("A client sent a response, but the host makes no calls; closing its connection.")
            await connection.close()
        }
    }

    private func answer(_ id: RequestID, _ method: String, _ message: [UInt8], from key: ObjectIdentifier) {
        guard var client = clients[key] else { return }
        if method == RPCMethod.initialize.name {
            do {
                _ = try RPCCoding.decode(RPCRequest<InitializeParams>.self, from: message)
            } catch {
                send(RPCFailure(id: id, error: error), on: client.connection)
                return
            }
            client.isIntroduced = true
            clients[key] = client
            reply(id, handshake(), on: client.connection)
            return
        }
        guard client.isIntroduced else {
            send(RPCFailure(id: id, error: RPCErrorObject(.unauthorized)), on: client.connection)
            return
        }
        switch method {
        case RPCMethod.handover.name:
            stop(id, message, on: client.connection) { (daemon, params: HandoverParams) async throws(HostError) in
                try await daemon.handOver(to: params.build)
            }
            return
        case RPCMethod.shutdown.name:
            stop(id, message, on: client.connection) { (daemon, _: Empty) async throws(HostError) in
                try await daemon.shutDown()
            }
            return
        default:
            break
        }
        if answersUploaded(id, method, message, from: key) { return }
        if method.hasPrefix("events.") { return answerEvents(id, method, message, from: key) }
        run(id, method, message, of: client, from: key)
    }

    /// Runs a call of a service: a change once for all its repeats, a read until `$/cancel`.
    private func run(
        _ id: RequestID,
        _ method: String,
        _ message: [UInt8],
        of client: Client,
        from key: ObjectIdentifier
    ) {
        guard let service = services[String(method.prefix { $0 != "." })] else {
            send(
                RPCFailure(id: id, error: RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)),
                on: client.connection
            )
            return
        }
        let requestKey: UUID?
        do {
            requestKey = try RPCCoding.decode(RequestKeyField.self, from: message).requestKey
        } catch {
            send(RPCFailure(id: id, error: error), on: client.connection)
            return
        }
        let call = HostCall(method: method, message: message, connection: client.connection)
        let log = platform.log
        let changes = changes
        let task = Task {
            let outcome: CallOutcome
            if let requestKey {
                outcome = await changes.outcome(of: requestKey) { await Self.run(call, on: service, log: log) }
            } else {
                outcome = await Self.run(call, on: service, log: log)
            }
            self.deliver(outcome, to: id, from: key)
            if requestKey != nil, outcome.succeeded { self.publishChange(of: call) }
        }
        // A change runs to its end: a repeat of it on another connection may be waiting for its outcome.
        if requestKey == nil { clients[key]?.running[id] = task }
    }

    /// Answers a request whose params did not fit a frame once the whole of it came on the client's stream.
    ///
    /// - Returns: False for a request that came whole.
    private func answersUploaded(_ id: RequestID, _ method: String, _ message: [UInt8], from key: ObjectIdentifier)
        -> Bool
    {
        guard let upload = (try? RPCCoding.decode(ParamsUploadField.self, from: message))?.paramsUpload,
            let connection = clients[key]?.connection
        else { return false }
        Task {
            let call = HostCall(method: method, message: message, connection: connection)
            // The connection ended first: nobody is left to answer.
            guard let whole = try? await call.upload(upload) else { return }
            self.answer(id, method, whole, from: key)
        }
        return true
    }

    private static func run(_ call: HostCall, on service: any CallService, log: any HostLog) async -> CallOutcome {
        do {
            switch try await service.answer(call) {
            case .value(let value):
                return .value(value)
            case .streamed(let value):
                return .streamed(Array(try RPCCoding.encoder.encode(value)))
            case .live(let run):
                return .live(run)
            }
        } catch let error as HostError {
            return .failure(RPCErrorObject(error))
        } catch let error as RPCErrorObject {
            return .failure(error)
        } catch is CancellationError {
            return .failure(RPCErrorObject(.cancelled))
        } catch {
            log.error("\(call.method) failed: \(type(of: error))")
            return .failure(RPCErrorObject(.internal))
        }
    }

    private func deliver(_ outcome: CallOutcome, to id: RequestID, from key: ObjectIdentifier) {
        guard var client = clients[key] else { return }
        client.running[id] = nil
        let connection = client.connection
        switch outcome {
        case .value(let value):
            clients[key] = client
            reply(id, value, on: connection)
        case .failure(let error):
            clients[key] = client
            send(RPCFailure(id: id, error: error), on: connection)
        case .streamed(let bytes):
            let stream = client.nextStream
            client.nextStream += 1
            clients[key] = client
            reply(id, StreamedAnswer(streamId: stream), on: connection)
            Task {
                for chunk in StreamedAnswer.chunks(of: bytes, on: stream) {
                    // The connection ended: nobody is left to read the rest.
                    guard (try? await connection.write(chunk)) != nil else { return }
                }
            }
        case .live(let run):
            let stream = client.nextStream
            client.nextStream += 1
            let live = LiveStream(id: stream, connection: connection)
            client.liveStreams[stream] = live
            client.live[stream] = Task {
                await run(live)
                self.stopped(stream, from: key)
            }
            clients[key] = client
            reply(id, StreamedAnswer(streamId: stream), on: connection)
        }
    }

    /// Tells a live stream that the connection dropped its queue, as it does a terminal's that fell behind.
    private func lagged(_ stream: UInt32, from key: ObjectIdentifier) {
        clients[key]?.liveStreams[stream]?.lag()
    }

    private func stopped(_ stream: UInt32, from key: ObjectIdentifier) {
        clients[key]?.live[stream] = nil
        clients[key]?.liveStreams[stream] = nil
    }

    // MARK: - Events

    private func answerEvents(_ id: RequestID, _ method: String, _ message: [UInt8], from key: ObjectIdentifier) {
        guard var client = clients[key] else { return }
        do throws(RPCErrorObject) {
            switch method {
            case RPCMethod.eventsSubscribe.name:
                let params = try RPCCoding.decode(RPCRequest<EventsSubscribeParams>.self, from: message).params
                client.topics.formUnion(params.topics)
                clients[key] = client
                let result: EventsSubscribeResult
                switch journal.replay(since: params.since, topics: params.topics) {
                case .tail(let events):
                    result = EventsSubscribeResult(
                        hostId: identity.hostId,
                        head: journal.head,
                        snapshots: nil,
                        events: events
                    )
                case .snapshotNeeded:
                    // No topic keeps state yet: its snapshot says only that the client knows nothing older.
                    let snapshots = params.topics.map { TopicSnapshot(topic: $0, payload: .null) }
                    result = EventsSubscribeResult(
                        hostId: identity.hostId,
                        head: journal.head,
                        snapshots: snapshots,
                        events: []
                    )
                }
                reply(id, result, on: client.connection)
            case RPCMethod.eventsUnsubscribe.name:
                let params = try RPCCoding.decode(RPCRequest<EventsUnsubscribeParams>.self, from: message).params
                client.topics.subtract(params.topics)
                clients[key] = client
                reply(id, Empty(), on: client.connection)
            default:
                throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)
            }
        } catch {
            send(RPCFailure(id: id, error: error), on: client.connection)
        }
    }

    /// Adds an event to the journal and sends it to every client subscribed to its topic.
    private func publish(_ topic: EventTopic, key: String, kind: String) {
        let event = journal.append(topic: topic, key: key, kind: kind, payload: .null, at: Timestamp(Date()))
        guard let json = try? RPCCoding.encode(RPCNotification(method: RPCNotificationMethod.event.name, params: event))
        else { return }
        for client in clients.values where client.topics.contains(topic) {
            try? client.connection.sendRPC(json)
        }
    }

    /// Tells the subscribers of `git` that a change the host ran may have moved a repository's status: a
    /// `git.*` change or Review's rollback of blocks. Edits made past the host, as an agent's in its
    /// terminal, reach clients through `files.watch`.
    private func publishChange(of call: HostCall) {
        let repository: URL? =
            if call.method.hasPrefix("git.") {
                (try? call.params(GitCall.self))?.repository
            } else if call.method == ReviewCall.rollbackHunk {
                (try? call.params(BlockRollbackRequest.self))?.repository
            } else {
                nil
            }
        guard let repository else { return }
        publish(.git, key: repository.path(percentEncoded: false), kind: call.method)
    }

    private func handshake() -> InitializeResult {
        InitializeResult(
            hostId: identity.hostId,
            build: identity.build,
            protocolVersion: ProtocolVersion.current,
            capabilities: Capability.current,
            os: platform.system.os,
            arch: platform.system.arch,
            hostTime: Timestamp(Date()),
            runId: runId
        )
    }

    /// Answers `host.handover` or `host.shutdown`: the daemon lets go, the caller gets the answer, and the
    /// process ends once the caller hangs up on it, since the answer may still be queued until then.
    private func stop<Params: Codable & Sendable>(
        _ id: RequestID,
        _ message: [UInt8],
        on connection: FrameConnection,
        _ body: @escaping @Sendable (any HostDaemonControl, Params) async throws(HostError) -> Void
    ) {
        let params: Params
        do {
            params = try RPCCoding.decode(RPCRequest<Params>.self, from: message).params
        } catch {
            send(RPCFailure(id: id, error: error), on: connection)
            return
        }
        guard let daemon else {
            send(RPCFailure(id: id, error: RPCErrorObject(.refused(.notADaemon))), on: connection)
            return
        }
        Task {
            do throws(HostError) {
                try await body(daemon, params)
            } catch {
                send(RPCFailure(id: id, error: RPCErrorObject(error)), on: connection)
                return
            }
            reply(id, Empty(), on: connection)
            await Self.waitForEnd(of: connection, upTo: Self.hangUpWait)
            await daemon.exit()
        }
    }

    /// Waits until `connection` ends, or `limit` passes.
    private static func waitForEnd(of connection: FrameConnection, upTo limit: Duration) async {
        let (signal, continuation) = AsyncStream.makeStream(of: Void.self)
        let ended = Task {
            _ = await connection.ended()
            continuation.yield()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            continuation.yield()
        }
        for await _ in signal { break }
        ended.cancel()
        timer.cancel()
    }

    private func reply(_ id: RequestID, _ result: some Codable & Sendable, on connection: FrameConnection) {
        do {
            try connection.sendRPC(try RPCCoding.encode(RPCSuccess(id: id, result: result)))
        } catch is HostError {
            platform.log.error("An answer did not fit an RPC frame or did not encode")
            send(RPCFailure(id: id, error: RPCErrorObject(.internal)), on: connection)
        } catch {
            // The connection ended: nobody is left to answer.
        }
    }

    /// Sends a failure; one that does not fit a frame or does not encode goes as `internal`, so the call
    /// never waits for ever.
    private func send(_ failure: RPCFailure, on connection: FrameConnection) {
        let json: [UInt8]
        do {
            json = try RPCCoding.encode(failure)
        } catch {
            platform.log.error("A failure did not fit an RPC frame or did not encode")
            guard let plain = try? RPCCoding.encode(RPCFailure(id: failure.id, error: RPCErrorObject(.internal))) else {
                return
            }
            json = plain
        }
        try? connection.sendRPC(json)
    }

    private func ended(_ key: ObjectIdentifier) async {
        guard let client = clients.removeValue(forKey: key) else { return }
        for task in client.running.values {
            task.cancel()
        }
        for task in client.live.values {
            task.cancel()
        }
        let end = await client.connection.ended()
        switch end {
        case .closed, .transportClosed:
            break
        case .timedOut, .violation, .creditViolation, .misdirectedInput, .overloaded:
            platform.log.error("A client connection broke: \(end)")
        }
    }
}

/// One client connection of the engine.
private struct Client {
    let connection: FrameConnection
    /// Whether the client made the handshake, which every other call waits for.
    var isIntroduced = false
    /// The id of the next stream the host sends; never used twice on a connection.
    var nextStream: UInt32 = 1
    /// Reads under way, which `$/cancel` stops.
    var running: [RequestID: Task<Void, Never>] = [:]
    /// The event topics the client subscribed to.
    var topics: Set<EventTopic> = []
    /// Streams that stay open after their answer, by id: they stop when the connection ends.
    var live: [UInt32: Task<Void, Never>] = [:]
    /// The same streams, which hear when the connection drops their queue.
    var liveStreams: [UInt32: LiveStream] = [:]
}

/// The stream a request too large for a frame comes on, read without its params.
private struct ParamsUploadField: Codable, Sendable {
    var paramsUpload: UInt32?
}

/// The `requestKey` of a request, read without its params.
private struct RequestKeyField: Codable, Sendable {
    var requestKey: UUID?
}
