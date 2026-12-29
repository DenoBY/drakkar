import DrakkarProtocol
import DrakkarTestSupport
import Synchronization
import Testing

/// Two connected `FrameConnection`s in memory, a host's and a client's, started.
func connectionPair(
    host hostConfiguration: FrameConnection.Configuration = .init(),
    client clientConfiguration: FrameConnection.Configuration = .init()
) async -> (host: FrameConnection, client: FrameConnection) {
    let (clientEnd, hostEnd) = InMemoryTransport.pair()
    let host = FrameConnection(transport: hostEnd, role: .host, configuration: hostConfiguration)
    let client = FrameConnection(transport: clientEnd, role: .client, configuration: clientConfiguration)
    await host.start()
    await client.start()
    return (host, client)
}

func chunk(_ stream: UInt32, _ index: Int, kibibytes: Int = 32, flags: DataFlags = []) -> DataChunk {
    DataChunk(
        stream: stream,
        offset: UInt64(index * kibibytes * 1024),
        flags: flags,
        bytes: Array(repeating: 1, count: kibibytes * 1024)
    )
}

/// Writes `count` chunks of 32 KiB on `stream`, the last flagged `end`.
func write(_ count: Int, on stream: UInt32, to connection: FrameConnection, end: Bool = true) async throws {
    for index in 0..<count {
        try await connection.write(chunk(stream, index, flags: end && index == count - 1 ? .end : []))
    }
}

/// Reads a stream to its end, confirming every chunk.
func readAll(_ stream: InboundStream) async throws -> Int {
    var received = 0
    for try await chunk in stream {
        received += chunk.bytes.count
        await stream.processed(chunk)
    }
    return received
}

/// Chunks taken out of a stream, for consumers that hold some without confirming them.
actor Taken {
    var count = 0

    func add() { count += 1 }
}

private struct Stop: Error {}

/// The client's end of a pair that can no longer write, as when the peer closed its side first: what the peer sent
/// before still comes in.
private final class ReadOnlyTransport: HostTransport {
    private let inner: InMemoryTransport

    init(_ inner: InMemoryTransport) {
        self.inner = inner
    }

    var incoming: AsyncStream<[UInt8]> { inner.incoming }

    func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        throw TransportClosed()
    }

    func close() async {
        inner.close()
    }
}

/// A transport whose peer stopped reading: its first write waits until it closes, and nothing comes in.
private final class StuckTransport: HostTransport {
    private struct State {
        var writes: [CheckedContinuation<Void, Never>] = []
        var closed = false
    }

    let incoming: AsyncStream<[UInt8]>
    private let input: AsyncStream<[UInt8]>.Continuation
    private let state = Mutex(State())

    init() {
        (incoming, input) = AsyncStream.makeStream()
    }

    /// Whether a write waits.
    var isWriting: Bool { state.withLock { !$0.writes.isEmpty } }

    func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        await withCheckedContinuation { continuation in
            let closed = state.withLock { state in
                if !state.closed { state.writes.append(continuation) }
                return state.closed
            }
            if closed { continuation.resume() }
        }
        throw TransportClosed()
    }

    func close() async {
        let writes = state.withLock { state in
            state.closed = true
            defer { state.writes = [] }
            return state.writes
        }
        for write in writes { write.resume() }
        input.finish()
    }
}

@Suite(.hangGuard)
struct FrameConnectionTests {
    @Test func consumerCancelledMidStreamConfirmsWhatItHeld() async throws {
        let (host, client) = await connectionPair()
        let writing = Task { try await write(20, on: 1, to: host) }
        let stream = await client.inboundStream(1)
        let taken = Taken()
        let reader = Task {
            for try await _ in stream {
                await taken.add()
            }
        }
        #expect(await eventually { await taken.count >= 2 })
        reader.cancel()
        try await writing.value
        #expect(await eventually { await host.window.inFlight == 0 })
    }

    @Test func consumerThatThrowsConfirmsWhatItHeld() async throws {
        let (host, client) = await connectionPair()
        let writing = Task { try await write(20, on: 1, to: host) }
        let reading = Task {
            let stream = await client.inboundStream(1)
            var seen = 0
            for try await chunk in stream {
                seen += 1
                if seen == 2 { throw Stop() }
                await stream.processed(chunk)
            }
        }
        await #expect(throws: Stop.self) { try await reading.value }
        try await writing.value
        #expect(await eventually { await host.window.inFlight == 0 })
    }

    @Test func breakingOutWhileTheStreamIsKeptLetsItGo() async throws {
        let (host, client) = await connectionPair()
        let writing = Task { try await write(20, on: 1, to: host) }
        let stream = await client.inboundStream(1)
        for try await _ in stream { break }
        try await writing.value
        #expect(await eventually { await host.window.inFlight == 0 })
        withExtendedLifetime(stream) {}
    }

    @Test func oneLineLoopReadsTheWholeStream() async throws {
        let (host, client) = await connectionPair()
        let writing = Task { try await write(20, on: 1, to: host) }
        var received = 0
        var ended = false
        for try await chunk in await client.inboundStream(1) {
            received += chunk.bytes.count
            ended = chunk.flags.contains(.end)
        }
        try await writing.value
        #expect(received == 20 * 32 * 1024)
        #expect(ended)
    }

    @Test func smallChunksAreConfirmedSoonWithoutPings() async throws {
        let (host, client) = await connectionPair(host: .inMemory, client: .inMemory)
        let stream = await client.inboundStream(1)
        for index in 0..<4 {
            try await host.write(chunk(1, index, kibibytes: 1, flags: index == 3 ? .end : []))
        }
        for try await chunk in stream {
            await stream.processed(chunk)
        }
        // Twenty looks of 5 ms: the credit timer, not a PING, confirms the tail.
        #expect(await eventually(looks: 20) { await host.window.inFlight == 0 })
    }

    @Test func streamGivenUpBeforeItWasAskedForThrows() async throws {
        let (host, client) = await connectionPair()
        await client.discard(3)
        try await write(1, on: 3, to: host, end: false)
        let stream = await client.inboundStream(3)
        await #expect(throws: InboundStream.Interruption.lost) {
            for try await _ in stream {}
        }
    }

    @Test func streamCutByTheConnectionThrows() async throws {
        let (host, client) = await connectionPair()
        let stream = await client.inboundStream(1)
        try await write(1, on: 1, to: host, end: false)
        let reading = Task {
            for try await chunk in stream {
                await stream.processed(chunk)
            }
        }
        await host.close()
        await #expect(throws: InboundStream.Interruption.connectionEnded) { try await reading.value }
    }

    @Test func closeThatFlushesSendsWhatWasQueuedFirst() async throws {
        let (host, client) = await connectionPair()
        let stream = await client.inboundStream(1)
        let reading = Task { try await readAll(stream) }
        // More than the first window: the last chunks wait for the client's credits.
        for index in 0..<64 {
            try host.send(chunk(1, index, flags: index == 63 ? .end : []))
        }
        await host.close(flushingWithin: .seconds(30))
        #expect(try await reading.value == 64 * 32 * 1024)
        #expect(await host.ended() == .closed)
    }

    @Test func whatThePeerSentIsReadToItsEndThoughThisSideCannotWrite() async throws {
        let (clientEnd, hostEnd) = InMemoryTransport.pair()
        let host = FrameConnection(transport: hostEnd, role: .host)
        let client = FrameConnection(transport: ReadOnlyTransport(clientEnd), role: .client)
        await host.start()
        // Its first PING already meets the closed side.
        await client.start()
        let stream = await client.inboundStream(1)
        let reading = Task { try await readAll(stream) }
        // Within the first window: the host sends it all without a credit, which this side cannot send.
        for index in 0..<4 {
            try host.send(chunk(1, index, kibibytes: 8, flags: index == 3 ? .end : []))
        }
        await host.close(flushingWithin: .seconds(30))
        #expect(try await reading.value == 4 * 8 * 1024)
        #expect(await client.ended() == .transportClosed)
    }

    @Test func streamedAnswerCancelledBeforeItsEndIsCancelled() async throws {
        let (host, client) = await connectionPair()
        let stream = await client.inboundStream(1)
        try await write(1, on: 1, to: host, end: false)
        let reading = failure { try await StreamedAnswer.read([UInt8].self, from: stream) }
        reading.cancel()
        #expect(await reading.value == .cancelled)
    }

    @Test func streamedAnswerCutByTheConnectionIsOffline() async throws {
        let (host, client) = await connectionPair()
        let stream = await client.inboundStream(1)
        try await write(1, on: 1, to: host, end: false)
        let reading = failure { try await StreamedAnswer.read([UInt8].self, from: stream) }
        await host.close()
        #expect(await reading.value == .offline)
    }

    @Test func outcomeOfAChangeCutShortIsUnknown() async throws {
        let (host, client) = await connectionPair()
        let cut = await client.inboundStream(1)
        let cancelled = await client.inboundStream(3)
        try await write(1, on: 1, to: host, end: false)
        try await write(1, on: 3, to: host, end: false)
        let reading = failure { try await StreamedAnswer.readOutcome([UInt8].self, from: cancelled) }
        reading.cancel()
        #expect(await reading.value == .outcomeUnknown)
        let dropped = failure { try await StreamedAnswer.readOutcome([UInt8].self, from: cut) }
        await host.close()
        #expect(await dropped.value == .outcomeUnknown)
    }

    @Test func unreadRPCPastTheBacklogEndsTheConnection() async throws {
        var configuration = FrameConnection.Configuration()
        configuration.rpcBacklog = 2
        let (host, client) = await connectionPair(host: configuration)
        for _ in 0..<3 {
            try client.sendRPC(Array("{}".utf8))
        }
        #expect(await host.ended() == .overloaded)
    }

    @Test func discardedStreamIsConfirmedWhetherOrNotItCameYet() async throws {
        let (host, client) = await connectionPair()
        try await write(2, on: 3, to: host, end: false)
        #expect(await eventually { await host.window.inFlight == 64 * 1024 })
        await client.discard(3)
        await client.discard(4)
        try await write(3, on: 4, to: host)
        #expect(await eventually { await host.window.inFlight == 0 })
    }

    @Test func streamNobodyAsksForIsConfirmedAfterTheTimeout() async throws {
        var configuration = FrameConnection.Configuration()
        configuration.orphanTimeout = .milliseconds(100)
        let (host, client) = await connectionPair(client: configuration)
        try await write(2, on: 3, to: host, end: false)
        #expect(await eventually { await host.window.inFlight == 0 })
        withExtendedLifetime(client) {}
    }

    @Test func secondConsumerOfAStreamFinishesTheFirst() async throws {
        let (host, client) = await connectionPair()
        let first = await client.inboundStream(1)
        let second = await client.inboundStream(1)
        for try await _ in first {
            Issue.record("the first consumer got a chunk")
        }
        try host.send(chunk(1, 0, flags: .end))
        #expect(try await readAll(second) == 32 * 1024)
        #expect(await eventually { await host.window.inFlight == 0 })
    }

    @Test func writeWaitsWhileTheStreamIsAWindowBehind() async throws {
        let (host, client) = await connectionPair()
        let stream = await client.inboundStream(1)
        let written = Taken()
        let writing = Task {
            for index in 0..<64 {
                try await host.write(chunk(1, index, flags: index == 63 ? .end : []))
                await written.add()
            }
        }
        try await Task.sleep(for: .milliseconds(300))
        // A window in flight, a window queued, and the chunk that went over.
        #expect(await written.count <= 2 * (64 / 32) + 1)
        #expect(try await readAll(stream) == 64 * 32 * 1024)
        try await writing.value
    }

    @Test func flushWaitsUntilNothingOfTheStreamIsQueued() async throws {
        let (host, client) = await connectionPair()
        let stream = await client.inboundStream(1)
        // A window in flight, and less than another one queued.
        for index in 0..<3 { try host.send(chunk(1, index, flags: index == 2 ? .end : [])) }
        let flushed = Taken()
        let flushing = Task {
            try await host.flush(1)
            await flushed.add()
        }
        #expect(await !eventually(looks: 20) { await flushed.count == 1 })
        #expect(try await readAll(stream) == 3 * 32 * 1024)
        try await flushing.value
        await host.close()
        await #expect(throws: FrameConnection.End.closed) { try await host.flush(1) }
    }

    @Test func terminalStreamNobodyConfirmsAsksForASnapshot() async throws {
        let (host, client) = await connectionPair()
        await host.open(1, policy: .dropsWhenLagging)
        let stream = await client.inboundStream(1)
        for index in 0..<32 {
            try host.send(chunk(1, index))
        }
        var lagging = host.laggingStreams.makeAsyncIterator()
        #expect(await lagging.next() == 1)
        withExtendedLifetime(stream) {}
    }

    @Test func terminalOutputWhileTheTransportIsStuckIsDroppedRatherThanKept() async throws {
        let transport = StuckTransport()
        let host = FrameConnection(transport: transport, role: .host)
        await host.start()
        await host.open(1, policy: .dropsWhenLagging)
        // The writer took the first PING and waits on the transport: nothing it takes next goes anywhere.
        #expect(await eventually { transport.isWriting })
        let lagged = Taken()
        let watching = Task {
            for await stream in host.laggingStreams where stream == 1 {
                await lagged.add()
            }
        }
        for index in 0..<64 {
            try host.send(chunk(1, index))
        }
        #expect(await eventually { await lagged.count >= 1 })
        await host.close()
        await transport.close()
        await watching.value
    }

    @Test func terminalStreamThatEndsBehindASlowClientEndsOnItsLastScreen() async throws {
        // DATA queued any time at all is long past lagging: the queue drops before the client reads.
        var lagsAtOnce = FrameConnection.Configuration()
        lagsAtOnce.lagAge = .zero
        let (host, client) = await connectionPair(host: lagsAtOnce)
        await host.open(1, policy: .dropsWhenLagging)
        let stream = await client.inboundStream(1)
        for index in 0..<32 {
            try host.send(chunk(1, index))
        }
        let end = UInt64(32 * 32 * 1024)
        let bye = Array("bye".utf8)
        try host.send(DataChunk(stream: 1, epoch: 1, offset: end, flags: [.snapshot, .lastScreen], bytes: bye))
        try host.send(DataChunk(stream: 1, offset: end, flags: .end, bytes: []))
        var chunks: [DataChunk] = []
        for try await chunk in stream {
            chunks.append(chunk)
        }
        #expect(chunks.count < 32, "the queue did not drop")
        let tail = chunks.suffix(2)
        #expect(tail.first?.flags == .snapshot && tail.first?.bytes == bye && tail.first?.epoch == 1)
        #expect(tail.last?.flags == .end && tail.last?.epoch == 1)
    }

    @Test func dataBeyondTheLargestWindowEndsTheConnection() async throws {
        let (clientEnd, hostEnd) = InMemoryTransport.pair()
        var configuration = FrameConnection.Configuration()
        // On a loaded machine the chunks take long to arrive: none may count as an orphan given up meanwhile.
        configuration.orphanTimeout = .seconds(600)
        let client = FrameConnection(transport: clientEnd, role: .client, configuration: configuration)
        await client.start()
        let limit = AdaptiveWindow.largestWindow + DataChunk.maximumBytes
        for index in 0...(limit / DataChunk.maximumBytes) {
            try hostEnd.send(Frame.data(chunk(UInt32(index % 3 + 1), index)).encoded)
        }
        #expect(await client.ended() == .creditViolation)
    }

    @Test func inputFromTheHostEndsTheConnection() async throws {
        let (clientEnd, hostEnd) = InMemoryTransport.pair()
        let client = FrameConnection(transport: clientEnd, role: .client)
        await client.start()
        try hostEnd.send(Frame.data(DataChunk(stream: 1, offset: 0, flags: .input, bytes: [3])).encoded)
        #expect(await client.ended() == .misdirectedInput)
    }

    @Test func hostTakesInputOutsideTheWindow() async throws {
        let (host, client) = await connectionPair()
        let input = await host.inboundStream(1)
        try client.send(DataChunk(stream: 1, offset: 0, flags: [.input, .end], bytes: [3]))
        var chunks = input.makeAsyncIterator()
        #expect(try await chunks.next()?.bytes == [3])
        #expect(await client.window.inFlight == 0)
    }

    @Test func pingIsAnsweredOverTheWholeWay() async {
        let (host, client) = await connectionPair(host: .inMemory, client: .inMemory)
        #expect(await client.ping())
        #expect(await host.ping())
    }

    @Test func pingThatGetsNoAnswerEndsFalseWithTheConnectionOrItsCancel() async {
        let ended = FrameConnection(transport: StuckTransport(), role: .client, configuration: .inMemory)
        await ended.start()
        let waiting = Task { await ended.ping() }
        await ended.close()
        #expect(await waiting.value == false)
        #expect(await ended.ping() == false)

        let cancelled = FrameConnection(transport: StuckTransport(), role: .client, configuration: .inMemory)
        await cancelled.start()
        let given = Task { await cancelled.ping() }
        given.cancel()
        #expect(await given.value == false)
        await cancelled.close()
    }

    @Test func connectionInMemoryDoesNotPing() async throws {
        let (host, client) = await connectionPair(host: .inMemory, client: .inMemory)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await client.window.minRTT == nil)
        #expect(await host.window.minRTT == nil)
    }
}

/// `ConnectionCore` on its own, stepped by hand.
struct ConnectionCoreTests {
    @Test func pongOfAPingThisSideNeverSentChangesNothing() throws {
        var core = ConnectionCore(role: .client)
        _ = core.heartbeat(at: .zero)
        let ping = core.next(at: .zero)
        guard case .ping(let sent)? = ping else {
            Issue.record("expected a PING, got \(String(describing: ping))")
            return
        }
        let stray = try core.receive(.pong(Ping(nonce: sent.nonce + 1, sentAtMonotonicNanos: 0)), at: .milliseconds(1))
        #expect(stray == nil)
        #expect(core.window.minRTT == nil)
        // The echoed time is the peer's: the round trip comes from this side's own record.
        let echo = Ping(nonce: sent.nonce, sentAtMonotonicNanos: 999_999_999)
        let answer = try core.receive(.pong(echo), at: .milliseconds(40))
        #expect(answer == .roundTrip(.milliseconds(40)))
        #expect(core.window.minRTT == .milliseconds(40))
    }

    @Test func unansweredPingsEndTheConnection() {
        var configuration = FrameConnection.Configuration()
        configuration.missedPingLimit = 2
        var core = ConnectionCore(role: .client, configuration: configuration)
        let beats = [core.heartbeat(at: .zero), core.heartbeat(at: .seconds(5)), core.heartbeat(at: .seconds(10))]
        #expect(beats == [true, true, false])
    }

    @Test func smallChunkIsConfirmedAtOnceAndTheNextOnTheTimer() throws {
        var core = ConnectionCore(role: .client)
        let lease = core.openInbound(1, at: .zero).lease
        let first = chunk(1, 0, kibibytes: 1)
        let second = chunk(1, 1, kibibytes: 1)
        _ = try core.receive(.data(first), at: .zero)
        _ = try core.receive(.data(second), at: .zero)
        var credits: [Credit] = []
        func send(at now: Duration) {
            while let frame = core.next(at: now) {
                if case .credit(let credit) = frame { credits.append(credit) }
            }
        }
        let atOnce = core.processed(first, lease: lease, at: .milliseconds(1))
        send(at: .milliseconds(1))
        // A CREDIT went out a moment ago: the next waits for the timer.
        let soon = core.processed(second, lease: lease, at: .milliseconds(2))
        #expect(atOnce)
        #expect(!soon)
        #expect(core.needsTick(at: .milliseconds(2)))
        core.tick(at: .milliseconds(27))
        send(at: .milliseconds(27))
        #expect(credits == [Credit(consumed: 1024), Credit(consumed: 2048)])
    }

    @Test func releasedLeaseConfirmsWhatItWasGivenOnlyOnce() throws {
        var core = ConnectionCore(role: .client)
        let lease = core.openInbound(1, at: .zero).lease
        let given = chunk(1, 0, kibibytes: 20)
        _ = try core.receive(.data(given), at: .zero)
        core.release(lease, at: .zero)
        // A late confirmation by the consumer that let go counts nothing more.
        core.processed(given, lease: lease, at: .zero)
        core.tick(at: .milliseconds(25))
        var credits: [Credit] = []
        while let frame = core.next(at: .milliseconds(25)) {
            if case .credit(let credit) = frame { credits.append(credit) }
        }
        #expect(credits == [Credit(consumed: 20 * 1024)])
    }
}

/// Runs `read` in a task of its own: the task's value is what it failed with, `nil` when it read to the end.
private func failure(of read: @escaping @Sendable () async throws -> [UInt8]) -> Task<HostError?, Never> {
    // Workaround: the closure throws untyped, as Swift 6.4.2 on Linux crashes in IRGen on a task closure with typed
    // throws. Remove when the Linux job, on 6.4.x or later, builds `throws(HostError)` in its place.
    Task {
        do {
            _ = try await read()
            return nil
        } catch {
            return error as? HostError
        }
    }
}
