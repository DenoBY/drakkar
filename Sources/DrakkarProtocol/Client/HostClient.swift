import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The client of one host, the only way the app reaches a machine: this Mac's own host in memory
/// or a server over ssh, through the same calls.
///
/// - A connection starts with `connect(over:)`, which runs the handshake. A call made while
///   disconnected fails with `offline` at once; a call made while connecting waits for the
///   handshake.
/// - A call in flight when the connection drops stays pending and goes out again after the next
///   handshake: a call that changes something carries the same `requestKey`, so the host answers
///   it from memory instead of running it twice. `abandonPending()` gives up on them.
/// - A host of another build allows only `host.*` calls until it is updated.
/// - Event subscriptions survive reconnects: each resumes from the last `seq` it delivered.
package actor HostClient {
    /// Who the client is in the handshake.
    package struct Identity: Sendable {
        package var build: String
        package var client: ClientInfo
        package var capabilities: Set<Capability>
        /// Whether the host must run this exact build, as a Mac's hosts do.
        package var requiresExactBuild: Bool

        package init(
            build: String,
            client: ClientInfo,
            capabilities: Set<Capability> = Capability.current,
            requiresExactBuild: Bool
        ) {
            self.build = build
            self.client = client
            self.capabilities = capabilities
            self.requiresExactBuild = requiresExactBuild
        }
    }

    /// Timings of the client.
    package struct Configuration: Sendable {
        package var connection = FrameConnection.Configuration()
        /// How long `connect(over:)` waits for the handshake.
        package var handshakeTimeout: Duration = .seconds(15)

        package init() {}
    }

    /// Where the client is with its host.
    package enum State: Sendable, Hashable {
        case disconnected
        case connecting
        case connected(InitializeResult, Compatibility)
    }

    private let identity: Identity
    private let configuration: Configuration
    /// Where the client is with its host.
    package private(set) var state = State.disconnected
    private var connection: FrameConnection?
    private var nextID: Int64 = 1
    private var pending: [RequestID: PendingCall] = [:]
    private var subscriptions: [UUID: Subscription] = [:]
    private let stateContinuation: AsyncStream<State>.Continuation

    /// Every change of `state`, for the one owner that reconnects and shows the machine's status.
    package nonisolated let stateChanges: AsyncStream<State>

    package init(identity: Identity, configuration: Configuration = Configuration()) {
        self.identity = identity
        self.configuration = configuration
        (stateChanges, stateContinuation) = AsyncStream.makeStream(of: State.self)
    }

    deinit {
        // A client nobody holds ends its connection, so the host forgets it.
        if let connection { Task { await connection.close() } }
        stateContinuation.finish()
        for subscription in subscriptions.values { subscription.continuation.finish() }
    }

    // MARK: - Connection

    /// Connects over a transport and runs the handshake; an earlier connection is closed first.
    ///
    /// - Parameter transport: A fresh transport to the host.
    /// - Returns: The host's answer to `host.initialize`; `state` tells whether all calls are allowed.
    /// - Throws: `HostError.offline` when the transport closes or the handshake does not finish
    ///   within `handshakeTimeout`; the host's error when it refuses the handshake.
    @discardableResult
    package func connect(over transport: any HostTransport) async throws(HostError) -> InitializeResult {
        if let old = connection {
            connection = nil
            await old.close()
        }
        let connection = FrameConnection(transport: transport, configuration: configuration.connection)
        self.connection = connection
        setState(.connecting)
        await connection.start()
        Task { [weak self] in
            for await message in connection.rpcMessages {
                await self?.received(message, on: connection)
            }
            await self?.ended(connection)
        }
        let timeout = configuration.handshakeTimeout
        let timer = Task {
            try await Task.sleep(for: timeout)
            await connection.close()
        }
        defer { timer.cancel() }
        let params = InitializeParams(
            protocolVersion: ProtocolVersion.current,
            build: identity.build,
            client: identity.client,
            capabilities: identity.capabilities
        )
        let result: InitializeResult
        do {
            result = try await perform(.initialize, params, boundTo: connection)
        } catch {
            // A refused handshake leaves nothing to use the connection for.
            await connection.close()
            ended(connection)
            throw error
        }
        // Re-check after await: the connection may have dropped or been replaced meanwhile.
        guard self.connection === connection else { throw .offline }
        let compatibility = Compatibility.judge(result, for: params, requiresExactBuild: identity.requiresExactBuild)
        setState(.connected(result, compatibility))
        resend(on: connection, compatibility: compatibility)
        if case .compatible = compatibility {
            for id in subscriptions.keys {
                resubscribe(id, hostId: result.hostId, on: connection)
            }
        }
        return result
    }

    /// Closes the connection; pending calls wait for the next one.
    package func disconnect() async {
        guard let connection else { return }
        await connection.close()
        ended(connection)
    }

    /// Fails every pending call with `offline`: the machine is not coming back soon.
    package func abandonPending() {
        for id in pending.keys {
            resolve(id, with: .failure(.offline))
        }
    }

    /// The smallest round trip of the connection, measured by PING.
    package func minRTT() async -> Duration? {
        await connection?.window.minRTT
    }

    // MARK: - Calls

    /// Calls a host method.
    ///
    /// Cancelling the calling task fails the call with `cancelled` at once and sends `$/cancel`.
    ///
    /// - Parameters:
    ///   - method: The method.
    ///   - params: Its params.
    /// - Returns: The method's result.
    /// - Throws: The host's `HostError`; `offline` while disconnected; `versionMismatch` for a
    ///   method the host's build does not allow.
    package func call<Params, Result>(
        _ method: RPCMethod<Params, Result>,
        _ params: Params
    ) async throws(HostError) -> Result {
        switch state {
        case .disconnected: throw .offline
        case .connected(_, let compatibility) where !compatibility.allows(group: method.group): throw .versionMismatch
        case .connecting, .connected: break
        }
        return try await perform(method, params, boundTo: nil)
    }

    /// Sends a chunk of a stream the client writes: terminal input or an upload.
    ///
    /// - Parameter chunk: The chunk.
    /// - Throws: `offline` while disconnected, `internal` for a chunk over the DATA limit.
    package func send(_ chunk: DataChunk) throws(HostError) {
        guard case .connected = state, let connection else { throw .offline }
        do {
            try connection.send(chunk)
        } catch is FrameError {
            throw .internal
        } catch {
            throw .offline
        }
    }

    /// The chunks of a stream the host sends, opened by a call that returned its id.
    ///
    /// - Parameter stream: The stream id.
    /// - Returns: The stream on the current connection; it finishes when the connection ends.
    /// - Throws: `offline` while disconnected.
    package func inboundStream(_ stream: UInt32) async throws(HostError) -> InboundStream {
        guard let connection else { throw .offline }
        return InboundStream(chunks: await connection.inboundStream(stream), connection: connection)
    }

    private func perform<Params, Result>(
        _ method: RPCMethod<Params, Result>,
        _ params: Params,
        boundTo bound: FrameConnection?
    ) async throws(HostError) -> Result {
        let id = RequestID(rawValue: nextID)
        nextID += 1
        let request = RPCRequest(
            id: id,
            method: method.name,
            params: params,
            requestKey: method.changesState ? UUID() : nil
        )
        let json = try RPCCoding.encode(request)
        let reply = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending[id] = PendingCall(group: method.group, json: json, bound: bound, continuation: continuation)
                if let target = bound ?? readyConnection { transmit(id, json, on: target) }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
        let message = try reply.get()
        do {
            return try RPCCoding.decode(RPCSuccess<Result>.self, from: message).result
        } catch {
            throw .internal
        }
    }

    private var readyConnection: FrameConnection? {
        guard case .connected = state else { return nil }
        return connection
    }

    private func transmit(_ id: RequestID, _ json: [UInt8], on connection: FrameConnection) {
        do {
            try connection.sendRPC(json)
        } catch {
            // The connection is gone: a call bound to it fails, any other waits for the next one.
            if pending[id]?.bound != nil { resolve(id, with: .failure(.offline)) }
        }
    }

    /// Sends the calls that wait for a connection, oldest first.
    private func resend(on connection: FrameConnection, compatibility: Compatibility) {
        for (id, call) in pending.sorted(by: { $0.key < $1.key }) where call.bound == nil {
            if compatibility.allows(group: call.group) {
                transmit(id, call.json, on: connection)
            } else {
                resolve(id, with: .failure(.versionMismatch))
            }
        }
    }

    private func cancel(_ id: RequestID) {
        guard pending[id] != nil else { return }
        resolve(id, with: .failure(.cancelled))
        guard let connection = readyConnection,
            let json = try? RPCCoding.encode(
                RPCNotification(method: RPCNotificationMethod.cancel.name, params: CancelParams(id: id))
            )
        else { return }
        try? connection.sendRPC(json)
    }

    private func resolve(_ id: RequestID, with outcome: Swift.Result<[UInt8], HostError>) {
        pending.removeValue(forKey: id)?.continuation.resume(returning: outcome)
    }

    // MARK: - Reading

    private func received(_ message: [UInt8], on connection: FrameConnection) async {
        guard connection === self.connection else { return }
        switch try? RPCEnvelope(json: message) {
        case .success(let id):
            resolve(id, with: .success(message))
        case .failure(let id?, let error):
            resolve(id, with: .failure(error.hostError))
        case .notification(let method) where method == RPCNotificationMethod.event.name:
            guard let notification = try? RPCCoding.decode(RPCNotification<HostEvent>.self, from: message) else {
                await connection.close()
                return
            }
            deliver(notification.params)
        case .notification:
            // A notification of a newer host: additive, so ignored.
            break
        case .request(let id, _):
            // The host does not call the client.
            let failure = RPCFailure(
                id: id,
                error: RPCErrorObject(code: RPCErrorObject.methodNotFound, message: "no client methods")
            )
            if let json = try? RPCCoding.encode(failure) { try? connection.sendRPC(json) }
        case .failure(nil, _), nil:
            // The host could not read a request, or sent what is not JSON-RPC: the two sides disagree.
            await connection.close()
        }
    }

    private func ended(_ connection: FrameConnection) {
        for (id, call) in pending where call.bound === connection {
            resolve(id, with: .failure(.offline))
        }
        guard connection === self.connection else { return }
        self.connection = nil
        setState(.disconnected)
    }

    private func setState(_ state: State) {
        self.state = state
        stateContinuation.yield(state)
    }

    // MARK: - Events

    /// Subscribes to events of topics.
    ///
    /// The first delivery is a snapshot of the topics; after a reconnect the subscription resumes
    /// from the last delivered `seq`, or with a new snapshot when the host no longer has the events
    /// in between or is another host. Ending the sequence unsubscribes.
    ///
    /// - Parameter topics: The topics.
    /// - Returns: The deliveries, in the host's order.
    package func events(_ topics: Set<EventTopic>) -> AsyncStream<EventDelivery> {
        let id = UUID()
        let (deliveries, continuation) = AsyncStream.makeStream(of: EventDelivery.self)
        subscriptions[id] = Subscription(topics: topics, continuation: continuation)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        if case .connected(let result, .compatible) = state, let connection {
            resubscribe(id, hostId: result.hostId, on: connection)
        }
        return deliveries
    }

    private func resubscribe(_ id: UUID, hostId: HostID, on connection: FrameConnection) {
        guard var subscription = subscriptions[id] else { return }
        subscription.cursor.connected(to: hostId)
        subscription.cursor.replayRequested()
        subscriptions[id] = subscription
        let params = EventsSubscribeParams(topics: subscription.topics, since: subscription.cursor.since)
        Task {
            // Bound to this connection: after a reconnect the subscription asks again from its own `since`.
            let result = try? await perform(.eventsSubscribe, params, boundTo: connection)
            // Re-check after await: the subscriber may have gone.
            guard let result, var subscription = subscriptions[id] else { return }
            let deliveries = subscription.cursor.apply(result)
            subscriptions[id] = subscription
            for delivery in deliveries {
                subscription.continuation.yield(delivery)
            }
        }
    }

    private func deliver(_ event: HostEvent) {
        for (id, var subscription) in subscriptions where subscription.topics.contains(event.topic) {
            let deliveries = subscription.cursor.receive(event)
            subscriptions[id] = subscription
            for delivery in deliveries {
                subscription.continuation.yield(delivery)
            }
        }
    }

    private func unsubscribe(_ id: UUID) {
        guard let subscription = subscriptions.removeValue(forKey: id) else { return }
        let stillWanted = subscriptions.values.reduce(into: Set<EventTopic>()) { $0.formUnion($1.topics) }
        let topics = subscription.topics.subtracting(stillWanted)
        guard !topics.isEmpty, case .connected(_, .compatible) = state else { return }
        Task { _ = try? await call(.eventsUnsubscribe, EventsUnsubscribeParams(topics: topics)) }
    }
}

/// The chunks of a stream the host sends, on the connection that carries it.
package struct InboundStream: Sendable {
    /// The chunks; the sequence finishes after the chunk flagged `end` or when the connection ends.
    package let chunks: AsyncStream<DataChunk>
    private let connection: FrameConnection

    init(chunks: AsyncStream<DataChunk>, connection: FrameConnection) {
        self.chunks = chunks
        self.connection = connection
    }

    /// Confirms a chunk as processed, which lets the host send more.
    ///
    /// Call it when the chunk is done with (parsed by the terminal, written out), not when it is read.
    package func processed(_ chunk: DataChunk) async {
        await connection.processed(chunk)
    }
}

private struct PendingCall {
    var group: Substring
    /// The request as sent, `id` and `requestKey` included, so a repeat is the same request.
    var json: [UInt8]
    /// The connection the call belongs to: the handshake and replays are not repeated on another.
    var bound: FrameConnection?
    var continuation: CheckedContinuation<Result<[UInt8], HostError>, Never>
}

private struct Subscription {
    var topics: Set<EventTopic>
    var cursor = EventCursor()
    var continuation: AsyncStream<EventDelivery>.Continuation
}
