import Synchronization

/// One side of a protocol connection over a transport: frames, credits, heartbeat.
///
/// Both the client and the host use it; what they say in RPC is theirs. The logic is
/// `ConnectionCore`'s; this actor runs it on the clock with tasks for reading, writing and the
/// heartbeat. Nothing the reader does waits for a write: a PONG, a CREDIT or an answer is queued
/// and the writer takes it. Senders queue without `await`, so frames go out in the order they were
/// sent.
package actor FrameConnection {
    /// Limits and timings of a connection.
    package struct Configuration: Sendable {
        package var window = AdaptiveWindow.Configuration()
        package var creditThreshold = CreditReporter.defaultThreshold
        /// How soon processed bytes below the threshold are confirmed.
        package var creditInterval: Duration = .milliseconds(25)
        /// The age at which a terminal stream's unsent DATA counts as lagging.
        package var lagAge: Duration = .seconds(1)
        /// How often the heartbeat PINGs, `nil` for none: a transport in memory cannot die silently,
        /// and its idle wake-ups would cost for nothing.
        package var pingInterval: Duration? = .seconds(5)
        /// Unanswered PINGs in a row that end the connection.
        package var missedPingLimit = 5
        /// The most bytes written in one call to the transport.
        package var writeBatchBytes = 64 * 1024
        /// How long chunks of a stream nobody asked for are kept before they count as processed.
        package var orphanTimeout: Duration = .seconds(10)

        package init() {}

        /// The configuration of a transport in memory: no heartbeat.
        package static var inMemory: Self {
            var configuration = Self()
            configuration.pingInterval = nil
            return configuration
        }
    }

    /// Why a connection ended.
    package enum End: Error, Sendable, Hashable {
        /// This side closed it.
        case closed
        /// The transport closed.
        case transportClosed
        /// The peer stopped answering PINGs.
        case timedOut
        /// The peer sent a broken frame.
        case violation(FrameError)
        /// The peer broke flow control: it confirmed more bytes than were sent, or sent more than
        /// the largest window allows.
        case creditViolation
        /// The host sent terminal input, which only a client sends.
        case misdirectedInput
    }

    private let transport: any HostTransport
    private let configuration: Configuration
    private let origin = ContinuousClock.now
    private var decoder = FrameDecoder()
    private var core: ConnectionCore
    private var consumers: [UInt64: AsyncStream<DataChunk>.Continuation] = [:]
    private var writers: [UInt64: Writer] = [:]
    private var nextWriter: UInt64 = 0
    private var tickScheduled = false
    private var tasks: [Task<Void, Never>] = []
    private var endWaiters: [CheckedContinuation<End, Never>] = []
    private let wakeups: AsyncStream<Void>
    private let wake: AsyncStream<Void>.Continuation
    private let rpcContinuation: AsyncStream<[UInt8]>.Continuation
    private let laggingContinuation: AsyncStream<UInt32>.Continuation
    private let outbox = Mutex(Outbox())
    /// Why the connection ended, `nil` while it is open.
    package private(set) var end: End?

    /// The payloads of RPC frames from the peer; it finishes when the connection ends.
    package nonisolated let rpcMessages: AsyncStream<[UInt8]>
    /// Terminal streams whose queued DATA was dropped: each needs a snapshot of a newer epoch.
    package nonisolated let laggingStreams: AsyncStream<UInt32>

    package init(
        transport: any HostTransport,
        role: ConnectionCore.Role,
        configuration: Configuration = Configuration()
    ) {
        self.transport = transport
        self.configuration = configuration
        core = ConnectionCore(role: role, configuration: configuration)
        (wakeups, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        (rpcMessages, rpcContinuation) = AsyncStream.makeStream(of: [UInt8].self)
        (laggingStreams, laggingContinuation) = AsyncStream.makeStream(of: UInt32.self)
    }

    /// The credit window of what this side sends.
    package var window: AdaptiveWindow { core.window }

    /// Starts reading, writing and the heartbeat; the first PING measures the round trip.
    package func start() {
        guard tasks.isEmpty, end == nil else { return }
        let transport = transport
        let wakeups = wakeups
        tasks.append(
            Task { [weak self] in
                for await bytes in transport.incoming {
                    guard await self?.received(bytes) == true else { return }
                }
                await self?.finish(.transportClosed)
            }
        )
        tasks.append(
            Task { [weak self] in
                for await _ in wakeups {
                    while let batch = await self?.takeBatch() {
                        do {
                            try await transport.send(batch)
                        } catch {
                            await self?.finish(.transportClosed)
                            return
                        }
                    }
                }
            }
        )
        if let pingInterval = configuration.pingInterval {
            tasks.append(
                Task { [weak self] in
                    while await self?.heartbeat() == true {
                        try? await Task.sleep(for: pingInterval)
                    }
                }
            )
        }
    }

    /// Queues the payload of an RPC frame.
    ///
    /// - Parameter json: One JSON-RPC object.
    /// - Throws: `End` once the connection ended, `FrameError` for an object over the RPC limit.
    package nonisolated func sendRPC(_ json: [UInt8]) throws {
        try post(.rpc(json))
    }

    /// Queues a chunk of a stream this side sends, without waiting.
    ///
    /// For terminal input and terminal output, whose queue drops for a snapshot; a reliable stream
    /// of any size goes through `write(_:)`, which keeps its queue bounded.
    ///
    /// - Parameter chunk: The chunk; its stream's policy is `reliable` unless `open` said otherwise.
    /// - Throws: `End` once the connection ended, `FrameError` for a chunk over the DATA limit.
    package nonisolated func send(_ chunk: DataChunk) throws {
        try post(.data(chunk))
    }

    /// Queues a chunk of a reliable stream and waits while the stream has more than a window unsent.
    ///
    /// - Parameter chunk: The chunk.
    /// - Throws: `End` once the connection ended, `FrameError` for a chunk over the DATA limit,
    ///   `CancellationError` when the task is cancelled while it waits; the chunk is queued then.
    package func write(_ chunk: DataChunk) async throws {
        try post(.data(chunk))
        absorbOutbox()
        while end == nil, core.queuedBytes(of: chunk.stream) > core.window.size {
            try Task.checkCancellation()
            let id = nextWriter
            nextWriter += 1
            await withTaskCancellationHandler {
                await withCheckedContinuation { writers[id] = Writer(stream: chunk.stream, continuation: $0) }
            } onCancel: {
                Task { await self.resumeWriter(id) }
            }
        }
        if let end { throw end }
    }

    /// Sets the policy of a stream this side sends, before its first chunk.
    package func open(_ stream: UInt32, policy: OutboundQueue.StreamPolicy) {
        absorbOutbox()
        core.open(stream, policy: policy)
    }

    /// Drops what is queued of a stream this side sends and forgets it.
    package func forget(_ stream: UInt32) {
        absorbOutbox()
        core.forget(stream)
        resumeWriters()
    }

    /// The chunks of a stream the peer sends, including those that arrived before this call.
    ///
    /// The consumer reports each chunk with `InboundStream.processed(_:)` when it is done with it:
    /// that is what lets the peer send more. What it was given and did not report counts as
    /// processed when it lets go of the stream. A second call for the same stream finishes the
    /// first consumer's chunks.
    ///
    /// - Parameter stream: The stream id the peer gave in an RPC answer.
    /// - Returns: The stream; its chunks finish after the one flagged `end` or when the connection ends.
    package func inboundStream(_ stream: UInt32) -> InboundStream {
        let (chunks, continuation) = AsyncStream.makeStream(of: DataChunk.self)
        let opened = core.openInbound(stream, at: elapsed())
        let inbound = InboundStream(chunks: chunks, lease: StreamLease(connection: self, id: opened.lease))
        guard end == nil else {
            continuation.finish()
            return inbound
        }
        if let replaced = opened.replaced { consumers.removeValue(forKey: replaced)?.finish() }
        consumers[opened.lease] = continuation
        let lease = opened.lease
        continuation.onTermination = { [weak self] termination in
            guard case .cancelled = termination else { return }
            Task { await self?.release(lease) }
        }
        for chunk in opened.early {
            deliver(chunk, to: lease)
        }
        return inbound
    }

    /// Confirms a chunk of a peer's stream as processed.
    func processed(_ chunk: DataChunk, lease: UInt64) {
        guard end == nil, core.processed(chunk, lease: lease, at: elapsed()) else { return }
        wake.yield()
    }

    /// Lets go of a consumer's stream: what it did not confirm counts as processed.
    func release(_ lease: UInt64) {
        consumers.removeValue(forKey: lease)?.finish()
        guard end == nil else { return }
        if core.release(lease, at: elapsed()) { wake.yield() }
        scheduleTickIfNeeded()
    }

    /// Drops a peer's stream nobody reads, whether or not its chunks came yet: what came and what
    /// comes counts as processed at once, so the peer's window does not fill with bytes nobody
    /// will confirm.
    package func discard(_ stream: UInt32) {
        guard end == nil else { return }
        if let lease = core.discard(stream, at: elapsed()) { consumers.removeValue(forKey: lease)?.finish() }
        wake.yield()
        scheduleTickIfNeeded()
    }

    /// Ends the connection and closes the transport; what is still queued is dropped.
    package func close() {
        finish(.closed)
    }

    /// Waits until the connection ends.
    ///
    /// - Returns: Why it ended.
    package func ended() async -> End {
        if let end { return end }
        return await withCheckedContinuation { endWaiters.append($0) }
    }

    // MARK: - Reading

    private func received(_ bytes: [UInt8]) -> Bool {
        guard end == nil else { return false }
        decoder.append(bytes)
        do {
            while let frame = try decoder.next() {
                switch try core.receive(frame, at: elapsed()) {
                case .rpc(let json): rpcContinuation.yield(json)
                case .chunk(let chunk, let lease): deliver(chunk, to: lease)
                case nil: break
                }
            }
        } catch let error as FrameError {
            finish(.violation(error))
            return false
        } catch let error as End {
            finish(error)
            return false
        } catch {
            return false
        }
        wake.yield()
        scheduleTickIfNeeded()
        return true
    }

    private func deliver(_ chunk: DataChunk, to lease: UInt64) {
        guard let continuation = consumers[lease] else {
            // Nobody reads the lease any more: nobody will confirm the chunk.
            release(lease)
            return
        }
        if case .terminated = continuation.yield(chunk) {
            release(lease)
        } else if chunk.flags.contains(.end) {
            consumers[lease] = nil
            continuation.finish()
        }
    }

    // MARK: - Writing

    private nonisolated func post(_ frame: Frame) throws {
        try frame.validate()
        try outbox.withLock { outbox throws in
            if let end = outbox.end { throw end }
            outbox.frames.append((frame, .now))
        }
        wake.yield()
    }

    /// Moves what senders posted into the core's queue, in the order they posted it.
    private func absorbOutbox() {
        let posted = outbox.withLock { outbox in
            defer { outbox.frames = [] }
            return outbox.frames
        }
        for (frame, postedAt) in posted {
            core.enqueue(frame, at: postedAt - origin)
        }
    }

    private func takeBatch() -> [UInt8]? {
        guard end == nil else { return nil }
        absorbOutbox()
        let now = elapsed()
        for stream in core.prepare(at: now) {
            laggingContinuation.yield(stream)
        }
        var batch: [UInt8] = []
        while batch.count < configuration.writeBatchBytes, let frame = core.next(at: now) {
            frame.encode(into: &batch)
        }
        resumeWriters()
        scheduleTickIfNeeded()
        return batch.isEmpty ? nil : batch
    }

    private func resumeWriters() {
        for (id, writer) in writers where end != nil || core.queuedBytes(of: writer.stream) <= core.window.size {
            resumeWriter(id)
        }
    }

    private func resumeWriter(_ id: UInt64) {
        writers.removeValue(forKey: id)?.continuation.resume()
    }

    private func heartbeat() -> Bool {
        guard end == nil else { return false }
        guard core.heartbeat(at: elapsed()) else {
            finish(.timedOut)
            return false
        }
        wake.yield()
        return true
    }

    /// Flushes small credits and lets the writer check lagging streams and probe holds while they wait.
    private func scheduleTickIfNeeded() {
        guard !tickScheduled, end == nil, core.needsTick(at: elapsed()) else { return }
        tickScheduled = true
        let interval = configuration.creditInterval
        Task { [weak self] in
            try? await Task.sleep(for: interval)
            await self?.tick()
        }
    }

    private func tick() {
        tickScheduled = false
        guard end == nil else { return }
        core.tick(at: elapsed())
        wake.yield()
        scheduleTickIfNeeded()
    }

    private func finish(_ reason: End) {
        guard end == nil else { return }
        end = reason
        outbox.withLock {
            $0.end = reason
            $0.frames = []
        }
        rpcContinuation.finish()
        laggingContinuation.finish()
        wake.finish()
        for continuation in consumers.values {
            continuation.finish()
        }
        consumers = [:]
        resumeWriters()
        for task in tasks {
            task.cancel()
        }
        tasks = []
        for waiter in endWaiters {
            waiter.resume(returning: reason)
        }
        endWaiters = []
        let transport = transport
        Task { await transport.close() }
    }

    private func elapsed() -> Duration {
        ContinuousClock.now - origin
    }
}

/// The chunks of a stream the peer sends, and the consumer's hold on it.
///
/// Letting go of the value (and of every copy) lets go of the stream: what was given and not
/// confirmed counts as processed, so a consumer that stops early, throws or is cancelled never
/// leaves the peer's window short.
package struct InboundStream: Sendable {
    /// The chunks; the sequence finishes after the chunk flagged `end` or when the connection ends.
    package let chunks: AsyncStream<DataChunk>
    private let lease: StreamLease

    init(chunks: AsyncStream<DataChunk>, lease: StreamLease) {
        self.chunks = chunks
        self.lease = lease
    }

    /// Confirms a chunk as processed, which lets the peer send more.
    ///
    /// Call it when the chunk is done with (parsed by the terminal, written out), not when it is read.
    package func processed(_ chunk: DataChunk) async {
        await lease.connection.processed(chunk, lease: lease.id)
    }
}

final class StreamLease: Sendable {
    let connection: FrameConnection
    let id: UInt64

    init(connection: FrameConnection, id: UInt64) {
        self.connection = connection
        self.id = id
    }

    deinit {
        Task { [connection, id] in await connection.release(id) }
    }
}

private struct Outbox: Sendable {
    var frames: [(frame: Frame, at: ContinuousClock.Instant)] = []
    var end: FrameConnection.End?
}

private struct Writer {
    var stream: UInt32
    var continuation: CheckedContinuation<Void, Never>
}

extension Duration {
    /// The duration in whole nanoseconds, zero if negative.
    var nanoseconds: UInt64 {
        let (seconds, attoseconds) = components
        guard seconds >= 0 else { return 0 }
        return UInt64(seconds) * 1_000_000_000 + UInt64(attoseconds / 1_000_000_000)
    }
}
