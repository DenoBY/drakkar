import Synchronization

/// One side of a protocol connection over a transport: frames, credits, heartbeat.
///
/// Both the client and the host use it; what they say in RPC is theirs. Reading, writing and the
/// heartbeat are separate tasks, and nothing the reader does waits for a write: a PONG, a CREDIT
/// or an answer is queued and the writer takes it. Senders queue without `await`, so frames go
/// out in the order they were sent.
package actor FrameConnection {
    /// Limits and timings of a connection.
    package struct Configuration: Sendable {
        package var window = AdaptiveWindow.Configuration()
        package var creditThreshold = CreditReporter.defaultThreshold
        /// How soon processed bytes below the threshold are confirmed.
        package var creditInterval: Duration = .milliseconds(25)
        /// The age at which a terminal stream's unsent DATA counts as lagging.
        package var lagAge: Duration = .seconds(1)
        package var pingInterval: Duration = .seconds(5)
        /// Unanswered PINGs in a row that end the connection.
        package var missedPingLimit = 5
        /// The most bytes written in one call to the transport.
        package var writeBatchBytes = 64 * 1024

        package init() {}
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
        /// The peer confirmed more bytes than were sent.
        case creditViolation
    }

    private let transport: any HostTransport
    private let configuration: Configuration
    private let origin = ContinuousClock.now
    private var decoder = FrameDecoder()
    private var queue: OutboundQueue
    /// The credit window of what this side sends.
    package private(set) var window: AdaptiveWindow
    private var credits: CreditReporter
    private var inbound: [UInt32: Inbound] = [:]
    private var pingsInFlight: [UInt64: Int] = [:]
    private var nextNonce: UInt64 = 1
    private var unansweredPings = 0
    private var probing = false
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

    package init(transport: any HostTransport, configuration: Configuration = Configuration()) {
        self.transport = transport
        self.configuration = configuration
        queue = OutboundQueue(lagAge: configuration.lagAge)
        window = AdaptiveWindow(configuration: configuration.window)
        credits = CreditReporter(threshold: configuration.creditThreshold)
        (wakeups, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        (rpcMessages, rpcContinuation) = AsyncStream.makeStream(of: [UInt8].self)
        (laggingStreams, laggingContinuation) = AsyncStream.makeStream(of: UInt32.self)
    }

    /// Starts reading, writing and the heartbeat; the first PING measures the round trip.
    package func start() {
        guard tasks.isEmpty, end == nil else { return }
        let transport = transport
        let wakeups = wakeups
        let pingInterval = configuration.pingInterval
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
        tasks.append(
            Task { [weak self] in
                while await self?.heartbeat() == true {
                    try? await Task.sleep(for: pingInterval)
                }
            }
        )
    }

    /// Queues the payload of an RPC frame.
    ///
    /// - Parameter json: One JSON-RPC object.
    /// - Throws: `End` once the connection ended, `FrameError` for an object over the RPC limit.
    package nonisolated func sendRPC(_ json: [UInt8]) throws {
        try post(.rpc(json))
    }

    /// Queues a chunk of a stream this side sends.
    ///
    /// - Parameter chunk: The chunk; its stream's policy is `reliable` unless `open` said otherwise.
    /// - Throws: `End` once the connection ended, `FrameError` for a chunk over the DATA limit.
    package nonisolated func send(_ chunk: DataChunk) throws {
        try post(.data(chunk))
    }

    /// Sets the policy of a stream this side sends, before its first chunk.
    package func open(_ stream: UInt32, policy: OutboundQueue.StreamPolicy) {
        queue.open(stream, policy: policy)
    }

    /// Drops what is queued of a stream this side sends and forgets it.
    package func forget(_ stream: UInt32) {
        queue.forget(stream)
    }

    /// The chunks of a stream the peer sends, including those that arrived before this call.
    ///
    /// The consumer reports each chunk with `processed(_:)` when it is done with it: that is what
    /// lets the peer send more. The sequence finishes after the chunk flagged `end` or when the
    /// connection ends; a consumer that stops early hands the stream to `discard(_:)`.
    ///
    /// - Parameter stream: The stream id the peer gave in an RPC answer.
    /// - Returns: The chunks.
    package func inboundStream(_ stream: UInt32) -> AsyncStream<DataChunk> {
        let (chunks, continuation) = AsyncStream.makeStream(of: DataChunk.self)
        guard end == nil else {
            continuation.finish()
            return chunks
        }
        let early: [DataChunk]
        if case .orphaned(let waiting) = inbound[stream] { early = waiting } else { early = [] }
        inbound[stream] = .open(continuation)
        continuation.onTermination = { [weak self] termination in
            guard case .cancelled = termination else { return }
            Task { await self?.discard(stream) }
        }
        for chunk in early {
            deliver(chunk)
        }
        return chunks
    }

    /// Confirms a chunk of a peer's stream as processed.
    package func processed(_ chunk: DataChunk) {
        guard chunk.countsTowardCredit else { return }
        processed(byteCount: chunk.bytes.count)
    }

    /// Drops a peer's stream nobody reads: what came and what comes counts as processed at once,
    /// so the peer's window does not fill with bytes nobody will confirm.
    package func discard(_ stream: UInt32) {
        if case .orphaned(let waiting) = inbound[stream] {
            for chunk in waiting {
                processed(chunk)
            }
        }
        inbound[stream] = .discarded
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
                handle(frame)
                guard end == nil else { return false }
            }
        } catch {
            finish(.violation(error))
            return false
        }
        wake.yield()
        return true
    }

    private func handle(_ frame: Frame) {
        let now = elapsed()
        switch frame {
        case .rpc(let json):
            rpcContinuation.yield(json)
        case .data(let chunk):
            deliver(chunk)
        case .credit(let credit):
            // A stream's own CREDIT has no meaning to the window, which is the connection's.
            guard credit.stream == Credit.connectionStream else { return }
            if !window.credited(credit.consumed, at: now) { finish(.creditViolation) }
        case .ping(let ping):
            queue.enqueue(.pong(ping), at: now)
        case .pong(let pong):
            unansweredPings = 0
            let inFlight = pingsInFlight.removeValue(forKey: pong.nonce)
            if inFlight == 0 { probing = false }
            let rtt = now - .nanoseconds(Int64(clamping: pong.sentAtMonotonicNanos))
            window.rttSample(rtt, inFlightAtSend: inFlight ?? .max, at: now)
        }
    }

    private func deliver(_ chunk: DataChunk) {
        switch inbound[chunk.stream] {
        case .open(let continuation):
            if case .terminated = continuation.yield(chunk) {
                inbound[chunk.stream] = .discarded
                processed(chunk)
            } else if chunk.flags.contains(.end) {
                continuation.finish()
                inbound[chunk.stream] = nil
            }
        case .orphaned(var waiting):
            waiting.append(chunk)
            inbound[chunk.stream] = .orphaned(waiting)
        case .discarded:
            processed(chunk)
        case nil:
            inbound[chunk.stream] = .orphaned([chunk])
        }
    }

    private func processed(byteCount: Int) {
        if let credit = credits.consume(byteCount) {
            queue.enqueue(.credit(credit), at: elapsed())
            wake.yield()
        } else if credits.hasUnreported {
            scheduleTick()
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

    private func takeBatch() -> [UInt8]? {
        guard end == nil else { return nil }
        let posted = outbox.withLock { outbox in
            defer { outbox.frames = [] }
            return outbox.frames
        }
        for (frame, postedAt) in posted {
            queue.enqueue(frame, at: postedAt - origin)
        }
        if queue.hasDroppableData { scheduleTick() }
        let now = elapsed()
        for stream in queue.dropLagging(windowSize: window.size, at: now) {
            laggingContinuation.yield(stream)
        }
        if window.needsRTTProbe(at: now), window.inFlight == 0, !probing {
            probing = true
            sendPing(at: now)
        }
        var batch: [UInt8] = []
        while batch.count < configuration.writeBatchBytes, let frame = queue.next(window: &window, at: now) {
            frame.encode(into: &batch)
        }
        return batch.isEmpty ? nil : batch
    }

    private func heartbeat() -> Bool {
        guard end == nil else { return false }
        guard unansweredPings < configuration.missedPingLimit else {
            finish(.timedOut)
            return false
        }
        unansweredPings += 1
        sendPing(at: elapsed())
        wake.yield()
        return true
    }

    private func sendPing(at now: Duration) {
        let nonce = nextNonce
        nextNonce += 1
        pingsInFlight[nonce] = window.inFlight
        queue.enqueue(.ping(Ping(nonce: nonce, sentAtMonotonicNanos: now.nanoseconds)), at: now)
    }

    /// Flushes small credits and lets the writer check lagging streams while either waits.
    private func scheduleTick() {
        guard !tickScheduled, end == nil else { return }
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
        if let credit = credits.flush() { queue.enqueue(.credit(credit), at: elapsed()) }
        wake.yield()
        if queue.hasDroppableData { scheduleTick() }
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
        for case .open(let continuation) in inbound.values {
            continuation.finish()
        }
        inbound = [:]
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

private struct Outbox: Sendable {
    var frames: [(frame: Frame, at: ContinuousClock.Instant)] = []
    var end: FrameConnection.End?
}

private enum Inbound {
    case open(AsyncStream<DataChunk>.Continuation)
    /// Chunks that came before anyone asked for the stream: its RPC answer is still on its way to
    /// the caller.
    case orphaned([DataChunk])
    case discarded
}

extension Duration {
    /// The duration in whole nanoseconds, zero if negative.
    var nanoseconds: UInt64 {
        let (seconds, attoseconds) = components
        guard seconds >= 0 else { return 0 }
        return UInt64(seconds) * 1_000_000_000 + UInt64(attoseconds / 1_000_000_000)
    }
}
