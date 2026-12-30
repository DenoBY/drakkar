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
///   it from memory instead of running it twice. A change the host may have forgotten (first sent
///   longer than `changeRetryLimit` ago, or to another run of the host) fails with
///   `outcomeUnknown` instead. `abandonPending()` gives up on them all.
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
        /// How long after its first send a change may still go out again: the host's memory of
        /// `requestKey` results less a margin for clock and transit.
        package var changeRetryLimit: Duration = RequestKeyMemory.lifetime - .seconds(60)
        /// Deliveries a subscriber may leave unread before its subscription ends with ``SubscriptionLagged``.
        package var subscriptionBacklog = 4096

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
    package private(set) var state: State
    private var connection: FrameConnection?
    /// The run of the host behind the connection, once the handshake is done.
    package private(set) var run: UUID?
    private var nextID: Int64 = 1
    /// The id of the next stream the client sends; never used twice on a connection.
    private var nextUploadStream: UInt32 = 1
    private var pending: [RequestID: PendingCall] = [:]
    /// The run of the host each change sent under a caller's own `requestKey` last went out to.
    private var changeRuns: [UUID: UUID] = [:]
    /// Calls that open a stream, given up on before their answer: the answer's stream is discarded.
    private var abandonedStreams: [RequestID: AbandonedStream] = [:]
    private var expiry: Task<Void, Never>?
    private var subscriptions: [UUID: Subscription] = [:]
    private let stateContinuation: AsyncStream<State>.Continuation
    private let roundTripContinuation: AsyncStream<Duration>.Continuation
    /// Uploads that wait for the handshake of a client still connecting.
    private var handshakeWaiters: [CheckedContinuation<Void, Never>] = []
    /// The callers of ``connections()``, told of each handshake with a host of the client's build.
    private var connectionFollowers: [UUID: AsyncStream<Void>.Continuation] = [:]
    /// The callers of ``states()``, told of each change of `state`.
    private var stateFollowers: [UUID: AsyncStream<State>.Continuation] = [:]

    /// Who the client is to its host: the events of a change it made name it.
    package nonisolated var clientInfo: ClientInfo { identity.client }
    package nonisolated var build: String { identity.build }
    /// How long after its first send a change may still go out again under its `requestKey`.
    package nonisolated var changeRetryLimit: Duration { configuration.changeRetryLimit }
    /// The id of the client's connection in the handshake: the host names it as the origin of the changes the
    /// client makes.
    package nonisolated let connectionID = UUID()

    /// Every change of `state`, for the one owner that reconnects and shows the machine's status.
    package nonisolated let stateChanges: AsyncStream<State>

    /// The round trip of each PING the host answers, connection after connection, for the one owner that shows it.
    ///
    /// The heartbeat PINGs every `pingInterval`; the newest round trip is kept for a slow reader. None in memory, where
    /// nothing PINGs.
    package nonisolated let roundTrips: AsyncStream<Duration>

    /// Creates a client, not yet connected.
    ///
    /// - Parameters:
    ///   - identity: Who the client is in the handshake.
    ///   - configuration: Its timings.
    ///   - waitsForFirstConnection: True when the client's owner connects it as it starts, as the app does
    ///     with this Mac's host: calls made before then wait for that handshake instead of failing with
    ///     `offline`.
    package init(
        identity: Identity,
        configuration: Configuration = Configuration(),
        waitsForFirstConnection: Bool = false
    ) {
        self.identity = identity
        self.configuration = configuration
        state = waitsForFirstConnection ? .connecting : .disconnected
        (stateChanges, stateContinuation) = AsyncStream.makeStream(of: State.self)
        (roundTrips, roundTripContinuation) = AsyncStream.makeStream(
            of: Duration.self,
            bufferingPolicy: .bufferingNewest(1)
        )
    }

    deinit {
        // A client nobody holds ends its connection, so the host forgets it.
        if let connection { Task { await connection.close() } }
        expiry?.cancel()
        stateContinuation.finish()
        roundTripContinuation.finish()
        for subscription in subscriptions.values { subscription.sink.finish() }
        for follower in connectionFollowers.values { follower.finish() }
        for follower in stateFollowers.values { follower.finish() }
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
        let handshake = try await handshake(over: transport, expecting: nil)
        switch handshake {
        case .connected(let result), .anotherHost(let result):
            return result
        }
    }

    /// How a handshake with a host that must be a given one ended.
    package enum Handshake: Sendable, Hashable {
        /// The expected host answered: the client is connected.
        case connected(InitializeResult)
        /// Another host answered: the client hung up before it counted as connected, so nothing went to that host.
        case anotherHost(InitializeResult)
    }

    /// Connects over a transport and runs the handshake, as ``connect(over:)`` does, only with the host `expected`.
    ///
    /// Another host is hung up on before the client counts as connected: its followers of ``connections()`` do not
    /// wake, and the reads that wait for a connection do not go to it.
    ///
    /// - Parameters:
    ///   - transport: A fresh transport to the host.
    ///   - expected: The host that must answer; `nil` takes any.
    /// - Returns: The handshake, with the host's answer.
    /// - Throws: As ``connect(over:)``.
    package func connect(
        over transport: any HostTransport,
        expecting expected: HostID
    ) async throws(HostError) -> Handshake {
        try await handshake(over: transport, expecting: expected)
    }

    /// Connects over a transport and runs the handshake; another host than `expected` is hung up on.
    private func handshake(
        over transport: any HostTransport,
        expecting expected: HostID?
    ) async throws(HostError) -> Handshake {
        let connection = FrameConnection(transport: transport, role: .client, configuration: configuration.connection)
        let old = self.connection
        self.connection = connection
        run = nil
        setState(.connecting)
        if let old {
            await old.close()
            ended(old)
        }
        await connection.start()
        Task { [weak self] in
            for await message in connection.rpcMessages {
                await self?.received(message, on: connection)
            }
            await self?.ended(connection)
        }
        Task { [weak self] in
            for await roundTrip in connection.roundTrips {
                await self?.measured(roundTrip, on: connection)
            }
        }
        let params = InitializeParams(
            protocolVersion: ProtocolVersion.current,
            build: identity.build,
            client: identity.client,
            capabilities: identity.capabilities,
            connection: connectionID
        )
        let result: InitializeResult
        do {
            let call = try register(.initialize, params, boundTo: connection)
            let timeout = configuration.handshakeTimeout
            let timer = Task {
                try await Task.sleep(for: timeout)
                resolve(call, with: .failure(.offline))
            }
            defer { timer.cancel() }
            result = try await reply(to: call, as: InitializeResult.self)
        } catch {
            await connection.close()
            ended(connection)
            throw error
        }
        // Re-check after await: the connection may have dropped or been replaced meanwhile.
        guard self.connection === connection else { throw .offline }
        if let expected, result.hostId != expected {
            await connection.close()
            ended(connection)
            return .anotherHost(result)
        }
        let compatibility = Compatibility.judge(result, for: params, requiresExactBuild: identity.requiresExactBuild)
        run = result.runId
        expiry?.cancel()
        setState(.connected(result, compatibility))
        resend(on: connection, compatibility: compatibility)
        if case .compatible = compatibility {
            for id in subscriptions.keys {
                resubscribe(id, through: result, on: connection)
            }
        }
        return .connected(result)
    }

    /// Closes the connection; pending calls wait for the next one.
    package func disconnect() async {
        guard let connection else { return }
        await connection.close()
        ended(connection)
    }

    /// Gives up on every pending call: the machine is not coming back soon.
    ///
    /// A change that went out fails with `outcomeUnknown`, since the host may have run it; any other
    /// call with `offline`.
    package func abandonPending() {
        for (id, call) in pending {
            resolve(id, with: .failure(call.wentOutAsChange ? .outcomeUnknown : .offline))
        }
        expiry?.cancel()
    }

    /// Whether the host answers a PING within `limit`: the whole way there works, not only the process that carries
    /// the connection.
    ///
    /// - Returns: `false` while not connected, and when no answer came in time.
    package func answers(within limit: Duration) async -> Bool {
        guard case .connected = state, let connection else { return false }
        return await TimeLimit.run(within: limit) { await connection.ping() } == true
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
    ///   - requestKey: The `requestKey` of a change sent before whose outcome is unknown, to send it again: the
    ///     host answers from memory if it ran it. A new one by default.
    /// - Returns: The method's result.
    /// - Throws: The host's `HostError`; `offline` while disconnected; `versionMismatch` for a
    ///   method the host's build does not allow.
    package func call<Params, Result>(
        _ method: RPCMethod<Params, Result>,
        _ params: Params,
        requestKey: UUID? = nil
    ) async throws(HostError) -> Result {
        switch state {
        case .disconnected: throw .offline
        case .connected(_, let compatibility) where !compatibility.allows(group: method.group): throw .versionMismatch
        case .connecting, .connected: break
        }
        return try await perform(method, params, requestKey: requestKey)
    }

    /// Calls a host method that is meant for this moment alone, such as a key pressed for the user: unlike
    /// ``call(_:_:requestKey:)`` it is never sent again over the next connection, and fails with the one it went out on.
    package func callOnce<Params, Result>(
        _ method: RPCMethod<Params, Result>,
        _ params: Params
    ) async throws(HostError) -> Result {
        guard case .connected(_, let compatibility) = state, let connection else { throw .offline }
        guard compatibility.allows(group: method.group) else { throw .versionMismatch }
        return try await reply(to: try register(method, params, boundTo: connection), as: Result.self)
    }

    /// The run of the host a change sent under the caller's own `requestKey` last went out to: what a repeat must
    /// reach for the host to remember it.
    ///
    /// - Parameter requestKey: The key the caller gave ``call(_:_:requestKey:)``.
    /// - Returns: `nil` while the change never went out.
    package func run(reachedBy requestKey: UUID) -> UUID? {
        changeRuns[requestKey]
    }

    /// Forgets the run of a change the caller confirmed or gave up.
    ///
    /// - Parameter requestKey: The key the caller gave ``call(_:_:requestKey:)``.
    package func forget(change requestKey: UUID) {
        changeRuns[requestKey] = nil
    }

    /// Calls a host method that opens a stream the host sends, and opens that stream.
    ///
    /// The stream is opened on the connection that carried the answer, as the answer arrives: a
    /// reconnect in between cannot hand the caller another connection's stream.
    ///
    /// - Parameters:
    ///   - method: The method.
    ///   - params: Its params.
    ///   - requestKey: The `requestKey` of a change opened before whose stream was cut short, to open it again: the
    ///     host follows the same run of it. A new one by default.
    /// - Returns: The method's result and its stream.
    /// - Throws: As ``call(_:_:requestKey:)``.
    package func open<Params, Result: OpensStream>(
        _ method: RPCMethod<Params, Result>,
        _ params: Params,
        requestKey: UUID? = nil
    ) async throws(HostError) -> (result: Result, stream: InboundStream) {
        switch state {
        case .disconnected: throw .offline
        case .connected(_, let compatibility) where !compatibility.allows(group: method.group): throw .versionMismatch
        case .connecting, .connected: break
        }
        let id = try await registerAllowingLargeParams(method, params, requestKey: requestKey)
        let answer = try await answer(to: id)
        let result = try Self.decode(answer.json, as: Result.self)
        guard let stream = answer.stream else { throw .internal }
        return (result, stream)
    }

    /// Calls a host method with bytes too large for an RPC frame: they go up on a stream of the client's,
    /// which the call's params name.
    ///
    /// The call belongs to the connection it went out on, since its stream does not outlive it: when that
    /// connection drops the call fails, with `outcomeUnknown` for a change, rather than going out again.
    ///
    /// - Parameters:
    ///   - bytes: What to upload.
    ///   - make: The method and its params, given the id of the stream the bytes go on.
    /// - Returns: The method's result.
    /// - Throws: `offline` while not connected, otherwise as ``call(_:_:)``.
    package func call<Params, Result>(
        uploading bytes: [UInt8],
        _ make: (UInt32) -> (RPCMethod<Params, Result>, Params)
    ) async throws(HostError) -> Result {
        let (connection, compatibility) = try await uploadConnection()
        let stream = nextUploadStream
        nextUploadStream += 1
        let (method, params) = make(stream)
        guard compatibility.allows(group: method.group) else { throw .versionMismatch }
        let id = try register(method, params, boundTo: connection)
        Self.upload(bytes, on: stream, over: connection)
        return try await reply(to: id, as: Result.self)
    }

    /// Calls a host method with bytes too large for an RPC frame, as ``call(uploading:_:)`` does, whose
    /// answer opens a stream the host sends, as ``open(_:_:)`` does.
    ///
    /// - Parameters:
    ///   - bytes: What to upload.
    ///   - make: The method and its params, given the id of the stream the bytes go on.
    /// - Returns: The method's result and its stream.
    /// - Throws: As ``call(uploading:_:)``.
    package func open<Params, Result: OpensStream>(
        uploading bytes: [UInt8],
        _ make: (UInt32) -> (RPCMethod<Params, Result>, Params)
    ) async throws(HostError) -> (result: Result, stream: InboundStream) {
        let (connection, compatibility) = try await uploadConnection()
        let stream = nextUploadStream
        nextUploadStream += 1
        let (method, params) = make(stream)
        guard compatibility.allows(group: method.group) else { throw .versionMismatch }
        let id = try register(method, params, boundTo: connection)
        Self.upload(bytes, on: stream, over: connection)
        let answer = try await answer(to: id)
        let result = try Self.decode(answer.json, as: Result.self)
        guard let opened = answer.stream else { throw .internal }
        return (result, opened)
    }

    /// Calls a host method that opens a stream each way: the host's, which the answer names, and the client's,
    /// whose id the params carry, such as a terminal's output and its input.
    ///
    /// Both belong to the connection the call went out on: once it drops, the client's stream refuses to send,
    /// and the call fails rather than going out again.
    ///
    /// - Parameter make: The method and its params, given the id of the client's stream.
    /// - Returns: The method's result, and the host's stream with the client's.
    /// - Throws: `offline` while not connected, otherwise as ``call(_:_:)``.
    package func open<Params, Result: OpensStream>(
        sendingOn make: (UInt32) -> (RPCMethod<Params, Result>, Params)
    ) async throws(HostError) -> (result: Result, streams: TwoWayStream) {
        let (connection, compatibility) = try await uploadConnection()
        let stream = nextUploadStream
        nextUploadStream += 1
        let (method, params) = make(stream)
        guard compatibility.allows(group: method.group) else { throw .versionMismatch }
        let id = try register(method, params, boundTo: connection)
        let answer = try await answer(to: id)
        let result = try Self.decode(answer.json, as: Result.self)
        guard let opened = answer.stream else { throw .internal }
        return (result, TwoWayStream(inbound: opened, outbound: OutboundStream(id: stream, connection: connection)))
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

    private func perform<Params, Result>(
        _ method: RPCMethod<Params, Result>,
        _ params: Params,
        requestKey: UUID? = nil
    ) async throws(HostError) -> Result {
        let id = try await registerAllowingLargeParams(method, params, requestKey: requestKey)
        return try await reply(to: id, as: Result.self)
    }

    private static func decode<Result: Codable & Sendable>(_ json: [UInt8], as type: Result.Type) throws(HostError)
        -> Result
    {
        do {
            return try RPCCoding.decode(RPCSuccess<Result>.self, from: json).result
        } catch {
            throw .internal
        }
    }

    /// Records a call and sends it if a connection is ready, without suspending: calls registered
    /// one after another go out in that order.
    private func register<Params, Result>(
        _ method: RPCMethod<Params, Result>,
        _ params: Params,
        boundTo bound: FrameConnection?
    ) throws(HostError) -> RequestID {
        let id = RequestID(rawValue: nextID)
        nextID += 1
        let request = RPCRequest(
            id: id,
            method: method.name,
            params: params,
            requestKey: method.changesState ? UUID() : nil
        )
        return try record(method, id: id, json: try RPCCoding.encode(request), boundTo: bound)
    }

    /// Records a call as ``register(_:_:boundTo:)`` does; params too large for an RPC frame go up on a stream of
    /// the client's, which the request names (`paramsUpload`), as an upload's bytes do.
    ///
    /// Such a call belongs to its connection, as ``call(uploading:_:)`` does; a client still connecting waits for
    /// the handshake first.
    private func registerAllowingLargeParams<Params, Result>(
        _ method: RPCMethod<Params, Result>,
        _ params: Params,
        requestKey given: UUID? = nil
    ) async throws(HostError) -> RequestID {
        let id = RequestID(rawValue: nextID)
        nextID += 1
        let requestKey = method.changesState ? given ?? UUID() : nil
        let whole = try RPCCoding.encodeWhole(
            RPCRequest(id: id, method: method.name, params: params, requestKey: requestKey)
        )
        guard whole.count > Frame.maximumRPCBytes else {
            return try record(method, id: id, json: whole, boundTo: nil, givenKey: method.changesState ? given : nil)
        }
        let (connection, compatibility) = try await uploadConnection()
        guard compatibility.allows(group: method.group) else { throw .versionMismatch }
        let stream = nextUploadStream
        nextUploadStream += 1
        var request = RPCRequest<Empty?>(id: id, method: method.name, params: nil, requestKey: requestKey)
        request.paramsUpload = stream
        let recorded = try record(
            method,
            id: id,
            json: try RPCCoding.encode(request),
            boundTo: connection,
            givenKey: method.changesState ? given : nil
        )
        Self.upload(whole, on: stream, over: connection)
        return recorded
    }

    /// Sends `bytes` on the client's `stream` in a task of its own: a caller cancelled midway does not cut the upload,
    /// which the host's call waits for to its end.
    private static func upload(_ bytes: [UInt8], on stream: UInt32, over connection: FrameConnection) {
        Task {
            for chunk in StreamedAnswer.chunks(of: bytes, on: stream) {
                // A connection that ended fails the call, which is bound to it.
                guard (try? await connection.write(chunk)) != nil else { return }
            }
        }
    }

    /// The connection an upload goes on, and what it allows: a client still connecting waits for its handshake.
    ///
    /// - Throws: `offline` when the client is not connected, or stops connecting.
    private func uploadConnection() async throws(HostError) -> (FrameConnection, Compatibility) {
        while case .connecting = state {
            await withCheckedContinuation { handshakeWaiters.append($0) }
        }
        guard case .connected(_, let compatibility) = state, let connection else { throw .offline }
        return (connection, compatibility)
    }

    private func record<Params, Result>(
        _ method: RPCMethod<Params, Result>,
        id: RequestID,
        json: [UInt8],
        boundTo bound: FrameConnection?,
        givenKey: UUID? = nil
    ) throws(HostError) -> RequestID {
        let streamOf: (@Sendable ([UInt8]) -> UInt32?)? =
            Result.self is any OpensStream.Type
            ? { @Sendable json in
                let answer = try? RPCCoding.decode(RPCSuccess<Result>.self, from: json)
                return (answer?.result as? any OpensStream)?.streamId
            } : nil
        pending[id] = PendingCall(
            group: method.group,
            json: json,
            bound: bound,
            changesState: method.changesState,
            givenKey: givenKey,
            streamOf: streamOf
        )
        if let target = bound ?? readyConnection { transmit(id, on: target) }
        return id
    }

    /// Waits for the answer of a registered call and decodes it; cancelling the task fails it.
    private func reply<Result: Codable & Sendable>(
        to id: RequestID,
        as type: Result.Type
    ) async throws(HostError) -> Result {
        try Self.decode(try await answer(to: id).json, as: Result.self)
    }

    /// Waits for the answer of a registered call; cancelling the task fails it with `cancelled`, or
    /// `outcomeUnknown` for a change that went out.
    private func answer(to id: RequestID) async throws(HostError) -> Answer {
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                guard var call = pending[id] else {
                    continuation.resume(returning: .failure(.internal))
                    return
                }
                if let outcome = call.outcome {
                    pending[id] = nil
                    continuation.resume(returning: outcome)
                } else {
                    call.continuation = continuation
                    pending[id] = call
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
        return try outcome.get()
    }

    private var readyConnection: FrameConnection? {
        guard case .connected = state else { return nil }
        return connection
    }

    private func transmit(_ id: RequestID, on connection: FrameConnection) {
        guard var call = pending[id] else { return }
        do {
            try connection.sendRPC(call.json)
            call.sentOn = connection
            if call.changesState {
                call.firstSentAt = call.firstSentAt ?? .now
                call.sentToRun = run
                if let key = call.givenKey { changeRuns[key] = run }
            }
            pending[id] = call
        } catch {
            // The connection is gone: a call bound to it fails, any other waits for the next one.
            if call.bound != nil { resolve(id, with: .failure(call.wentOutAsChange ? .outcomeUnknown : .offline)) }
        }
    }

    /// Sends the calls that wait for a connection, oldest first; a change the host may have
    /// forgotten fails instead.
    private func resend(on connection: FrameConnection, compatibility: Compatibility) {
        let waiting = pending.filter { $0.value.bound == nil && $0.value.outcome == nil }
        for (id, call) in waiting.sorted(by: { $0.key < $1.key }) {
            if isForgotten(call) {
                resolve(id, with: .failure(.outcomeUnknown))
            } else if compatibility.allows(group: call.group) {
                transmit(id, on: connection)
            } else {
                resolve(id, with: .failure(.versionMismatch))
            }
        }
    }

    /// Whether the host may no longer remember the `requestKey` of a change that went out.
    private func isForgotten(_ call: PendingCall) -> Bool {
        guard call.changesState, let firstSentAt = call.firstSentAt else { return false }
        return ContinuousClock.now - firstSentAt > configuration.changeRetryLimit || call.sentToRun != run
    }

    /// Fails the changes the host may have forgotten while no connection is up, and waits for the next.
    private func scheduleExpiry() {
        expiry?.cancel()
        let sent = pending.values.filter { $0.changesState && $0.outcome == nil }.compactMap(\.firstSentAt)
        guard let first = sent.min() else { return }
        let deadline = first + configuration.changeRetryLimit
        expiry = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            await self?.expireChanges()
        }
    }

    private func expireChanges() {
        guard case .disconnected = state else { return }
        for (id, call) in pending where call.changesState && call.outcome == nil {
            guard let firstSentAt = call.firstSentAt, ContinuousClock.now - firstSentAt > configuration.changeRetryLimit
            else { continue }
            resolve(id, with: .failure(.outcomeUnknown))
        }
        scheduleExpiry()
    }

    private func cancel(_ id: RequestID) {
        guard let call = pending[id], call.outcome == nil else { return }
        // A change that went out may have run: the caller must not take it for undone.
        resolve(id, with: .failure(call.wentOutAsChange ? .outcomeUnknown : .cancelled))
        guard let sentOn = call.sentOn else { return }
        if let streamOf = call.streamOf {
            abandon(id, AbandonedStream(connection: sentOn, streamOf: streamOf))
        }
        guard sentOn === readyConnection,
            let json = try? RPCCoding.encode(
                RPCNotification(method: RPCNotificationMethod.cancel.name, params: CancelParams(id: id))
            )
        else { return }
        try? sentOn.sendRPC(json)
    }

    private func resolve(_ id: RequestID, with outcome: Outcome) {
        guard var call = pending[id], call.outcome == nil else { return }
        if let continuation = call.continuation {
            pending[id] = nil
            continuation.resume(returning: outcome)
        } else {
            // Registered without a waiter yet: `reply(to:as:)` picks the outcome up.
            call.outcome = outcome
            pending[id] = call
        }
    }

    // MARK: - Reading

    private func received(_ message: [UInt8], on connection: FrameConnection) async {
        guard connection === self.connection else { return }
        switch try? RPCEnvelope(json: message) {
        case .success(let id):
            await answered(id, message, on: connection)
        case .failure(let id?, let error):
            abandonedStreams[id] = nil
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

    private func answered(_ id: RequestID, _ message: [UInt8], on connection: FrameConnection) async {
        if let abandoned = abandonedStreams.removeValue(forKey: id) {
            if let stream = abandoned.streamOf(message) { await abandoned.connection.discard(stream) }
            return
        }
        guard let streamOf = pending[id]?.streamOf else {
            resolve(id, with: .success(Answer(json: message, stream: nil)))
            return
        }
        guard let streamId = streamOf(message) else {
            resolve(id, with: .failure(.internal))
            return
        }
        // Opened at once, on the connection that carried the answer; a caller that drops it lets it go.
        let stream = await connection.inboundStream(streamId)
        resolve(id, with: .success(Answer(json: message, stream: stream)))
    }

    /// Remembers a stream-opening call given up on, so its late answer's stream is discarded at once.
    ///
    /// Bounded: a call the host never answers is forgotten with the oldest ones, and a late answer to it
    /// is then left to the connection, which confirms its stream after `orphanTimeout`.
    private func abandon(_ id: RequestID, _ stream: AbandonedStream) {
        abandonedStreams[id] = stream
        if abandonedStreams.count > Self.abandonedStreamLimit, let oldest = abandonedStreams.keys.min() {
            abandonedStreams[oldest] = nil
        }
    }

    private static let abandonedStreamLimit = 256

    private func ended(_ connection: FrameConnection) {
        for (id, call) in pending where call.bound === connection {
            resolve(id, with: .failure(call.wentOutAsChange ? .outcomeUnknown : .offline))
        }
        // The connection's streams ended with it.
        abandonedStreams = abandonedStreams.filter { $0.value.connection !== connection }
        guard connection === self.connection else { return }
        self.connection = nil
        run = nil
        setState(.disconnected)
        scheduleExpiry()
    }

    /// Passes on a round trip of the client's own connection; one of a connection replaced since is stale.
    private func measured(_ roundTrip: Duration, on connection: FrameConnection) {
        guard connection === self.connection else { return }
        roundTripContinuation.yield(roundTrip)
    }

    private func setState(_ state: State) {
        self.state = state
        stateContinuation.yield(state)
        for follower in stateFollowers.values { follower.yield(state) }
        if state != .connecting {
            let waiters = handshakeWaiters
            handshakeWaiters = []
            for waiter in waiters { waiter.resume() }
        }
        if case .connected(_, .compatible) = state {
            for follower in connectionFollowers.values { follower.yield() }
        }
    }

    /// Yields now when the client is connected to a host of its build, and after each handshake with one from then on.
    ///
    /// For a caller that brings the host up to date whenever it is back, such as with the Mac's flows; ending the
    /// sequence stops it. Any number of callers may follow.
    package func connections() -> AsyncStream<Void> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        connectionFollowers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.stopFollowingConnections(id) }
        }
        if case .connected(_, .compatible) = state { continuation.yield() }
        return stream
    }

    private func stopFollowingConnections(_ id: UUID) {
        connectionFollowers[id] = nil
    }

    /// The state now, then each change, for any number of callers beside the one of ``stateChanges``: one that waits
    /// for the connection follows it rather than asking the state again and again.
    ///
    /// A slow reader gets the newest state; ending the sequence stops it.
    package func states() -> AsyncStream<State> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: State.self, bufferingPolicy: .bufferingNewest(1))
        stateFollowers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.stopFollowingStates(id) }
        }
        continuation.yield(state)
        return stream
    }

    private func stopFollowingStates(_ id: UUID) {
        stateFollowers[id] = nil
    }

    // MARK: - Events

    /// Subscribes to events of topics.
    ///
    /// The first delivery is a snapshot of the topics; after a reconnect the subscription resumes
    /// from the last delivered `seq`, or with a new snapshot when the host no longer has the events
    /// in between or is another host. Ending the sequence unsubscribes.
    ///
    /// - Parameters:
    ///   - topics: The topics.
    ///   - position: Where an earlier subscription of the same topics stopped, from its
    ///     ``SubscriptionLagged``: this one resumes after it rather than from a snapshot.
    /// - Returns: The deliveries, in the host's order. The sequence throws the host's `HostError`
    ///   when the host refuses `events.subscribe`, such as `versionMismatch` from a host without
    ///   it, and ``SubscriptionLagged`` when the subscriber fell `Configuration.subscriptionBacklog` deliveries
    ///   behind; the subscription is over then, and subscribing again is the caller's choice.
    package func events(
        _ topics: Set<EventTopic>,
        after position: EventPosition? = nil
    ) -> AsyncThrowingStream<EventDelivery, any Error> {
        let id = UUID()
        let (deliveries, continuation) = AsyncThrowingStream.makeStream(
            of: EventDelivery.self,
            bufferingPolicy: .bufferingOldest(configuration.subscriptionBacklog)
        )
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        subscribe(id, to: topics, after: position, into: .plain(continuation))
        return deliveries
    }

    /// Subscribes to events of topics as ``events(_:after:)`` does, each delivery with the handshake of the connection
    /// whose answer to `events.subscribe` it came under: what the host journaled before that handshake, the
    /// subscriber was not connected for.
    package func eventsWithHandshake(
        _ topics: Set<EventTopic>,
        after position: EventPosition? = nil
    ) -> AsyncThrowingStream<SubscribedDelivery, any Error> {
        let id = UUID()
        let (deliveries, continuation) = AsyncThrowingStream.makeStream(
            of: SubscribedDelivery.self,
            bufferingPolicy: .bufferingOldest(configuration.subscriptionBacklog)
        )
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        subscribe(id, to: topics, after: position, into: .withHandshake(continuation))
        return deliveries
    }

    private func subscribe(
        _ id: UUID,
        to topics: Set<EventTopic>,
        after position: EventPosition?,
        into sink: DeliverySink
    ) {
        subscriptions[id] = Subscription(
            topics: topics,
            cursor: EventCursor(after: position),
            delivered: position,
            sink: sink
        )
        if case .connected(let result, .compatible) = state, let connection {
            resubscribe(id, through: result, on: connection)
        }
    }

    /// Asks `connection`, whose handshake answered `handshake`, for the subscription's events.
    private func resubscribe(_ id: UUID, through handshake: InitializeResult, on connection: FrameConnection) {
        guard var subscription = subscriptions[id] else { return }
        subscription.cursor.connected(to: handshake.hostId, run: handshake.runId)
        subscription.cursor.replayRequested()
        subscription.generation += 1
        let generation = subscription.generation
        subscriptions[id] = subscription
        let params = EventsSubscribeParams(topics: subscription.topics, since: subscription.cursor.since)
        // Bound to this connection: after a reconnect the subscription asks again from its own `since`.
        // Registered here, not in the task, so it goes out before any later unsubscribe.
        guard let call = try? register(.eventsSubscribe, params, boundTo: connection) else {
            fail(id, with: .internal)
            return
        }
        Task {
            let result: EventsSubscribeResult
            do throws(HostError) {
                result = try await reply(to: call, as: EventsSubscribeResult.self)
            } catch .offline {
                // The connection dropped; the next handshake asks again and releases the held events.
                return
            } catch {
                fail(id, with: error)
                return
            }
            // Re-check after await: the subscriber may have gone, or a newer connection asked again.
            guard var subscription = subscriptions[id], subscription.generation == generation else { return }
            subscription.handshake = handshake.hostTime
            let deliveries = subscription.cursor.apply(result)
            subscriptions[id] = subscription
            yield(deliveries, to: id)
        }
    }

    /// Hands deliveries to a subscriber; one that fell too far behind ends with ``SubscriptionLagged``
    /// rather than lose any.
    private func yield(_ deliveries: [EventDelivery], to id: UUID) {
        for delivery in deliveries {
            guard var subscription = subscriptions[id] else { return }
            guard subscription.sink.yield(delivery, handshake: subscription.handshake) else {
                subscriptions[id] = nil
                subscription.sink.finish(throwing: SubscriptionLagged(position: subscription.delivered))
                unsubscribe(subscription.topics)
                return
            }
            subscription.delivered = delivery.position
            subscriptions[id] = subscription
        }
    }

    /// Ends a subscription the host refused: live events it held back for the replay go with it.
    private func fail(_ id: UUID, with error: HostError) {
        subscriptions.removeValue(forKey: id)?.sink.finish(throwing: error)
    }

    private func deliver(_ event: HostEvent) {
        for (id, var subscription) in subscriptions where subscription.topics.contains(event.topic) {
            let deliveries = subscription.cursor.receive(event)
            subscriptions[id] = subscription
            yield(deliveries, to: id)
        }
    }

    private func unsubscribe(_ id: UUID) {
        guard let subscription = subscriptions.removeValue(forKey: id) else { return }
        unsubscribe(subscription.topics)
    }

    /// Tells the host to stop the topics of an ended subscription that no other subscription wants.
    private func unsubscribe(_ ended: Set<EventTopic>) {
        let stillWanted = subscriptions.values.reduce(into: Set<EventTopic>()) { $0.formUnion($1.topics) }
        let topics = ended.subtracting(stillWanted)
        guard !topics.isEmpty, case .connected(_, .compatible) = state,
            let call = try? register(.eventsUnsubscribe, EventsUnsubscribeParams(topics: topics), boundTo: nil)
        else { return }
        Task { _ = try? await reply(to: call, as: Empty.self) }
    }
}

/// The answer of a call: its JSON-RPC object, or why it failed.
private typealias Outcome = Result<Answer, HostError>

private struct Answer: Sendable {
    var json: [UInt8]
    /// The stream a method that opens one named, opened on the connection that carried the answer.
    var stream: InboundStream?
}

private struct PendingCall {
    var group: Substring
    /// The request as sent, `id` and `requestKey` included, so a repeat is the same request.
    var json: [UInt8]
    /// The connection the call belongs to: the handshake and replays are not repeated on another.
    var bound: FrameConnection?
    var changesState: Bool
    /// The `requestKey` the caller gave a change, whose run ``HostClient/run(reachedBy:)`` tells.
    var givenKey: UUID?
    /// The stream id in the call's answer, for a method that opens a stream.
    var streamOf: (@Sendable ([UInt8]) -> UInt32?)?
    /// The connection the call last went out on.
    var sentOn: FrameConnection?
    /// When a change first went out, and the run of the host it last went to.
    var firstSentAt: ContinuousClock.Instant?
    var sentToRun: UUID?
    var continuation: CheckedContinuation<Outcome, Never>?
    /// The outcome of a call nobody waits for yet.
    var outcome: Outcome?

    /// Whether the call changes something and went out: the host may have run it.
    var wentOutAsChange: Bool { changesState && firstSentAt != nil }
}

private struct AbandonedStream {
    var connection: FrameConnection
    var streamOf: @Sendable ([UInt8]) -> UInt32?
}

private struct Subscription {
    var topics: Set<EventTopic>
    var cursor: EventCursor
    /// The last delivery the subscriber took.
    var delivered: EventPosition?
    var sink: DeliverySink
    /// Counts `events.subscribe` requests: only the answer to the latest one is applied.
    var generation = 0
    /// The host's clock in the handshake of the connection whose answer to `events.subscribe` was applied last.
    var handshake: Timestamp?
}

/// Where a subscription hands its deliveries.
private enum DeliverySink {
    case plain(AsyncThrowingStream<EventDelivery, any Error>.Continuation)
    case withHandshake(AsyncThrowingStream<SubscribedDelivery, any Error>.Continuation)

    /// Hands `delivery` on.
    ///
    /// - Returns: False when the subscriber fell too far behind to take it.
    func yield(_ delivery: EventDelivery, handshake: Timestamp?) -> Bool {
        switch self {
        case .plain(let continuation):
            if case .dropped = continuation.yield(delivery) { return false }
        case .withHandshake(let continuation):
            // Deliveries come only after an answer to `events.subscribe`, which sets the handshake.
            let stamped = SubscribedDelivery(delivery: delivery, handshake: handshake ?? Timestamp(rawValue: .min))
            if case .dropped = continuation.yield(stamped) { return false }
        }
        return true
    }

    func finish(throwing error: (any Error)? = nil) {
        switch self {
        case .plain(let continuation): continuation.finish(throwing: error)
        case .withHandshake(let continuation): continuation.finish(throwing: error)
        }
    }
}
