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
        /// How soon processed bytes below the threshold are confirmed when a CREDIT just went out.
        package var creditInterval = CreditReporter.defaultInterval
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
        /// The most RPC messages from the peer waiting for their reader.
        ///
        /// Past it the connection ends with `overloaded` rather than lose one. Large: a burst of events
        /// must not cut a connection whose reader is merely a moment behind.
        package var rpcBacklog = 65_536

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
        /// A queue of the connection outgrew its bound: RPC messages from the peer nobody read, or
        /// control frames for a peer that does not read. Nothing is dropped unseen: a client reconnects,
        /// resends its calls and resumes its subscriptions from their cursors.
        case overloaded
    }

    private let transport: any HostTransport
    private let configuration: Configuration
    private let origin = ContinuousClock.now
    private var decoder = FrameDecoder()
    private var core: ConnectionCore
    private var consumers: [UInt64: AsyncThrowingStream<DataChunk, any Error>.Continuation] = [:]
    private var writers: [UInt64: Writer] = [:]
    private var nextWriter: UInt64 = 0
    private var tickScheduled = false
    /// Whether the writer took a batch and has not come back for the next: it may not be at the transport yet.
    private var batchInFlight = false
    private var tasks: [Task<Void, Never>] = []
    private var endWaiters: [CheckedContinuation<End, Never>] = []
    /// The callers of ``ping()`` waiting for the next PONG, by id.
    private var pongWaiters: [UInt64: CheckedContinuation<Bool, Never>] = [:]
    private var nextPongWaiter: UInt64 = 0
    private let wakeups: AsyncStream<Void>
    private let wake: AsyncStream<Void>.Continuation
    private let rpcContinuation: AsyncStream<[UInt8]>.Continuation
    private let laggingContinuation: AsyncStream<UInt32>.Continuation
    private let roundTripContinuation: AsyncStream<Duration>.Continuation
    private let outbox = Mutex(Outbox())
    /// Why the connection ended, `nil` while it is open.
    package private(set) var end: End?

    /// The payloads of RPC frames from the peer; it finishes when the connection ends.
    package nonisolated let rpcMessages: AsyncStream<[UInt8]>
    /// Terminal streams whose queued DATA was dropped: each needs a snapshot of a newer epoch.
    package nonisolated let laggingStreams: AsyncStream<UInt32>
    /// The round trip of each PING the peer answers.
    ///
    /// The newest is kept for a slow reader; none comes in memory, where nothing PINGs. It finishes when the
    /// connection ends.
    package nonisolated let roundTrips: AsyncStream<Duration>

    package init(
        transport: any HostTransport,
        role: ConnectionCore.Role,
        configuration: Configuration = Configuration()
    ) {
        self.transport = transport
        self.configuration = configuration
        core = ConnectionCore(role: role, configuration: configuration)
        (wakeups, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        (rpcMessages, rpcContinuation) = AsyncStream.makeStream(
            of: [UInt8].self,
            bufferingPolicy: .bufferingOldest(configuration.rpcBacklog)
        )
        (laggingStreams, laggingContinuation) = AsyncStream.makeStream(of: UInt32.self)
        (roundTrips, roundTripContinuation) = AsyncStream.makeStream(
            of: Duration.self,
            bufferingPolicy: .bufferingNewest(1)
        )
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
                            // The peer closed after it sent its last bytes, which may still wait to be read: the
                            // reading ends the connection once it read them. Ending here would drop the tail of a
                            // stream the peer finished: a confirmation of an earlier chunk can meet the closed
                            // transport before the reading reaches that tail.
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
        try await wait(for: chunk.stream, untilEmpty: false)
    }

    /// Waits until nothing of a stream this side sends is queued: all of it went to the transport, or was dropped.
    ///
    /// - Throws: `End` once the connection ended, `CancellationError` when the task is cancelled while it waits.
    package func flush(_ stream: UInt32) async throws {
        try await wait(for: stream, untilEmpty: true)
    }

    private func wait(for stream: UInt32, untilEmpty: Bool) async throws {
        absorbOutbox()
        while end == nil, isWaiting(stream, untilEmpty: untilEmpty) {
            try Task.checkCancellation()
            let id = nextWriter
            nextWriter += 1
            await withTaskCancellationHandler {
                await withCheckedContinuation {
                    writers[id] = Writer(stream: stream, untilEmpty: untilEmpty, continuation: $0)
                }
            } onCancel: {
                Task { await self.resumeWriter(id) }
            }
        }
        if let end { throw end }
    }

    private func isWaiting(_ stream: UInt32, untilEmpty: Bool) -> Bool {
        core.queuedBytes(of: stream) > (untilEmpty ? 0 : core.window.size)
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
    /// A chunk counts as processed, which lets the peer send more, when the consumer asks for the next
    /// one, or earlier with `InboundStream.processed(_:)`. What it was given and did not confirm counts
    /// as processed when its iteration ends (the `end` chunk, `break`, a throw, cancellation) or when
    /// nothing holds the stream any more. A second call for the same stream finishes the first
    /// consumer's chunks.
    ///
    /// - Parameter stream: The stream id the peer gave in an RPC answer.
    /// - Returns: The stream; its chunks finish after the one flagged `end`, and throw
    ///   `InboundStream.Interruption` when the connection ends first or the stream was given up
    ///   before this call.
    package func inboundStream(_ stream: UInt32) -> InboundStream {
        let (chunks, continuation) = AsyncThrowingStream.makeStream(of: DataChunk.self)
        let opened = core.openInbound(stream, at: elapsed())
        let inbound = InboundStream(chunks: chunks, lease: StreamLease(connection: self, id: opened.lease))
        guard end == nil else {
            continuation.finish(throwing: InboundStream.Interruption.connectionEnded)
            return inbound
        }
        guard !opened.lost else {
            continuation.finish(throwing: InboundStream.Interruption.lost)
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

    /// Confirms a chunk as processed; a chunk of a lease already let go confirms nothing.
    func processed(_ chunk: DataChunk, lease: UInt64) {
        guard end == nil else { return }
        if core.processed(chunk, lease: lease, at: elapsed()) { wake.yield() }
        // A CREDIT not queued yet, as one went out a moment ago, goes with the timer.
        scheduleTickIfNeeded()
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

    /// Ends the connection once what was queued went to the transport, or once `limit` passed, and waits for the
    /// transport to close: the peer still gets the last chunks of a stream that ends with this side, such as a
    /// session's output when its program ends.
    package func close(flushingWithin limit: Duration) async {
        let deadline = ContinuousClock.now + limit
        while end == nil, ContinuousClock.now < deadline, !isFlushed {
            try? await Task.sleep(for: Self.flushLook)
        }
        let transport = transport
        finish(.closed)
        // Waited for here, not in the background: the process may exit next.
        await transport.close()
    }

    /// How often `close(flushingWithin:)` looks whether the queue went out.
    private static let flushLook: Duration = .milliseconds(5)

    private var isFlushed: Bool {
        absorbOutbox()
        return core.isIdle && !batchInFlight
    }

    /// Sends a PING now, as an early heartbeat, and waits for the peer's PONG: the whole way to the peer answers.
    ///
    /// - Returns: Whether a PONG came; `false` once the connection ended or the task was cancelled.
    package func ping() async -> Bool {
        guard !Task.isCancelled, heartbeat() else { return false }
        let id = nextPongWaiter
        nextPongWaiter += 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { pongWaiters[id] = $0 }
        } onCancel: {
            Task { await self.stopWaitingForPong(id) }
        }
    }

    private func stopWaitingForPong(_ id: UInt64) {
        pongWaiters.removeValue(forKey: id)?.resume(returning: false)
    }

    private func resumePongWaiters(_ answered: Bool) {
        let waiters = pongWaiters.values
        pongWaiters = [:]
        for waiter in waiters { waiter.resume(returning: answered) }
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
                case .rpc(let json):
                    if case .dropped = rpcContinuation.yield(json) {
                        finish(.overloaded)
                        return false
                    }
                case .chunk(let chunk, let lease): deliver(chunk, to: lease)
                case .roundTrip(let roundTrip):
                    roundTripContinuation.yield(roundTrip)
                    resumePongWaiters(true)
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

    /// DATA posted and not yet absorbed past which it goes into the core's queue at once rather than when the writer
    /// comes back: one stuck on the transport would let a terminal's output pile up here, past the core's drops.
    static let outboxDataLimit = 1024 * 1024

    private nonisolated func post(_ frame: Frame) throws {
        try frame.validate()
        let posted = try outbox.withLock { outbox throws -> Posted in
            if let end = outbox.end { throw end }
            outbox.frames.append((frame, .now))
            if case .data(let chunk) = frame {
                outbox.dataBytes += chunk.bytes.count
                guard outbox.dataBytes > Self.outboxDataLimit, !outbox.absorbAsked else { return .queued }
                outbox.absorbAsked = true
                return .absorbNow
            }
            outbox.controlBytes += frame.encodedCount
            return outbox.controlBytes > OutboundQueue.maximumControlBytes ? .overloaded : .queued
        }
        switch posted {
        case .queued:
            break
        case .absorbNow:
            Task { [weak self] in await self?.absorbWhileWriting() }
        case .overloaded:
            Task { await finish(.overloaded) }
            throw End.overloaded
        }
        wake.yield()
    }

    /// What a post leaves to do.
    private enum Posted {
        case queued
        /// Its DATA outgrew ``outboxDataLimit``.
        case absorbNow
        case overloaded
    }

    /// Moves what senders posted into the core's queue, and drops the terminal streams that fell behind there, while
    /// the writer may still wait on the transport.
    private func absorbWhileWriting() {
        guard end == nil else { return }
        absorbOutbox()
        for stream in core.dropLagging(at: elapsed()) {
            laggingContinuation.yield(stream)
        }
        scheduleTickIfNeeded()
    }

    /// Moves what senders posted into the core's queue, in the order they posted it.
    private func absorbOutbox() {
        let posted = outbox.withLock { outbox in
            defer {
                outbox.frames = []
                outbox.controlBytes = 0
                outbox.dataBytes = 0
                outbox.absorbAsked = false
            }
            return outbox.frames
        }
        for (frame, postedAt) in posted {
            core.enqueue(frame, at: postedAt - origin)
        }
        if core.isOverloaded { finish(.overloaded) }
    }

    private func takeBatch() -> [UInt8]? {
        // Asked for the next batch: the one before is at the transport.
        batchInFlight = false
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
        batchInFlight = !batch.isEmpty
        return batch.isEmpty ? nil : batch
    }

    private func resumeWriters() {
        for (id, writer) in writers where end != nil || !isWaiting(writer.stream, untilEmpty: writer.untilEmpty) {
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
        roundTripContinuation.finish()
        wake.finish()
        for continuation in consumers.values {
            continuation.finish(throwing: InboundStream.Interruption.connectionEnded)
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
        resumePongWaiters(false)
        let transport = transport
        Task { await transport.close() }
    }

    private func elapsed() -> Duration {
        ContinuousClock.now - origin
    }
}

/// The chunks of a stream the peer sends, and the consumer's hold on it.
///
/// Iterate it directly: the iteration holds the stream until it ends, so a one-line
/// `for try await chunk in try await client.open(…).stream` reads it to its `end`. A chunk counts as
/// processed when the iteration asks for the next one, or earlier with ``processed(_:)``, each chunk
/// once. When the iteration ends (the `end` chunk, `break`, a throw, cancellation), or when nothing
/// holds the stream any more, what was given and not confirmed counts as processed: a consumer that
/// stops early never leaves the peer's window short. A confirmation after the stream was let go does
/// nothing.
package struct InboundStream: AsyncSequence, Sendable {
    package typealias Element = DataChunk

    /// Why a stream ended before its `end` chunk.
    package enum Interruption: Error, Sendable, Hashable {
        /// The connection ended first.
        case connectionEnded
        /// The stream had been given up before it was asked for: its beginning is gone.
        case lost
    }

    private let chunks: AsyncThrowingStream<DataChunk, any Error>
    private let lease: StreamLease
    private let unconfirmed: Unconfirmed
    private let confirmsOnNext: Bool

    init(chunks: AsyncThrowingStream<DataChunk, any Error>, lease: StreamLease) {
        self.chunks = chunks
        self.lease = lease
        unconfirmed = Unconfirmed()
        confirmsOnNext = true
    }

    private init(_ stream: InboundStream, confirmsOnNext: Bool) {
        chunks = stream.chunks
        lease = stream.lease
        unconfirmed = stream.unconfirmed
        self.confirmsOnNext = confirmsOnNext
    }

    /// The same stream for a consumer that keeps chunks past the next one, such as a reader that hands them to a
    /// writer of its own: its iteration confirms nothing by itself, so a chunk counts as processed only by
    /// ``processed(_:)``, or when the iteration ends or nothing holds the stream any more.
    ///
    /// The peer sends no more than a window ahead of what the consumer confirmed.
    package var confirmedWhenProcessed: InboundStream {
        InboundStream(self, confirmsOnNext: false)
    }

    package func makeAsyncIterator() -> Iterator {
        Iterator(
            base: chunks.makeAsyncIterator(),
            hold: IterationHold(lease: lease),
            unconfirmed: unconfirmed,
            confirmsOnNext: confirmsOnNext
        )
    }

    /// Confirms a chunk as processed before the iteration asks for the next one; a chunk already
    /// confirmed is not counted again.
    ///
    /// Call it when the chunk is done with (parsed by the terminal, written out), not when it is read.
    package func processed(_ chunk: DataChunk) async {
        guard unconfirmed.take(chunk) else { return }
        await lease.connection.processed(chunk, lease: lease.id)
    }

    /// Reads the chunks of a stream, and lets go of it when it goes.
    ///
    /// Unless the stream is ``confirmedWhenProcessed``, it confirms the previous chunk as it asks for the next.
    package struct Iterator: AsyncIteratorProtocol {
        private var base: AsyncThrowingStream<DataChunk, any Error>.Iterator
        private let hold: IterationHold
        private let unconfirmed: Unconfirmed
        private let confirmsOnNext: Bool
        private var previous: DataChunk?

        init(
            base: AsyncThrowingStream<DataChunk, any Error>.Iterator,
            hold: IterationHold,
            unconfirmed: Unconfirmed,
            confirmsOnNext: Bool
        ) {
            self.base = base
            self.hold = hold
            self.unconfirmed = unconfirmed
            self.confirmsOnNext = confirmsOnNext
        }

        package mutating func next() async throws -> DataChunk? {
            if confirmsOnNext, let previous, unconfirmed.take(previous) {
                await hold.lease.connection.processed(previous, lease: hold.lease.id)
            }
            let chunk = try await base.next()
            if let chunk { unconfirmed.given(chunk) }
            previous = chunk
            return chunk
        }
    }
}

/// The chunks a consumer was given and has not confirmed: each is confirmed once, whether by the
/// iteration or by the handle.
final class Unconfirmed: Sendable {
    /// How many chunks of each key: the chunks of one snapshot share their epoch, offset and flags.
    private let chunks = Mutex<[Key: Int]>([:])

    func given(_ chunk: DataChunk) {
        chunks.withLock { $0[Key(chunk), default: 0] += 1 }
    }

    /// True when `chunk` was given and not confirmed yet; it counts as confirmed from now on.
    func take(_ chunk: DataChunk) -> Bool {
        chunks.withLock { chunks in
            guard let count = chunks[Key(chunk)] else { return false }
            chunks[Key(chunk)] = count > 1 ? count - 1 : nil
            return true
        }
    }

    private struct Key: Hashable {
        var epoch: UInt32
        var offset: UInt64
        var flags: UInt8

        init(_ chunk: DataChunk) {
            epoch = chunk.epoch
            offset = chunk.offset
            flags = chunk.flags.rawValue
        }
    }
}

/// A consumer's lease on a peer's stream: let go when the last hold on it goes.
final class StreamLease: Sendable {
    let connection: FrameConnection
    let id: UInt64

    init(connection: FrameConnection, id: UInt64) {
        self.connection = connection
        self.id = id
    }

    /// Lets go of the stream; letting go twice does nothing.
    func release() {
        Task { [connection, id] in await connection.release(id) }
    }

    deinit {
        release()
    }
}

/// An iteration's own hold on its stream: when the iterator goes, the stream goes with it, even while
/// the handle is still kept somewhere.
final class IterationHold: Sendable {
    let lease: StreamLease

    init(lease: StreamLease) {
        self.lease = lease
    }

    deinit {
        lease.release()
    }
}

private struct Outbox: Sendable {
    var frames: [(frame: Frame, at: ContinuousClock.Instant)] = []
    /// Bytes of the control frames posted and not yet absorbed.
    var controlBytes = 0
    /// Bytes of the DATA posted and not yet absorbed.
    var dataBytes = 0
    /// Whether a post asked the connection to absorb the outbox, which it has not done yet.
    var absorbAsked = false
    var end: FrameConnection.End?
}

private struct Writer {
    var stream: UInt32
    var untilEmpty: Bool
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
