/// The logic of one side of a connection, without tasks or a clock: what goes out next, what came
/// in, credits both ways, the heartbeat and the round-trip probe.
///
/// `FrameConnection` drives it on the clock and the tests on simulated time, so both run the same
/// coupling of the window, the queue and the frames. Time is a `Duration` since any fixed origin.
///
/// - The receiving side holds the sender to its window: more unconfirmed DATA than the largest
///   window and one chunk, or terminal input from a host, ends the connection.
/// - Every counted byte that arrives is confirmed sooner or later: by its consumer, when the
///   consumer lets go of the stream, or when nobody asks for the stream within `orphanTimeout`.
///   A byte never confirmed would shrink the peer's window for good.
package struct ConnectionCore: Sendable {
    /// Which end of the connection this side is.
    package enum Role: Sendable, Hashable {
        /// The app or iOS: it sends terminal input and never receives any.
        case client
        case host
    }

    /// A message for the owner of the connection.
    package enum Arrival: Sendable, Hashable {
        /// The payload of an RPC frame.
        case rpc([UInt8])
        /// A chunk for the consumer of `lease`; a chunk flagged `end` is the stream's last.
        case chunk(DataChunk, lease: UInt64)
        /// The peer answered a PING of this side's after this long: the heartbeat's or a probe's.
        case roundTrip(Duration)
    }

    /// A stream opened for a consumer by `openInbound(_:at:)`.
    package struct Opened: Sendable, Hashable {
        /// The consumer's lease: it confirms and lets go of the stream by it.
        package var lease: UInt64
        /// The lease of an earlier consumer of the same stream, which gets no more chunks.
        package var replaced: UInt64?
        /// Chunks that came before the consumer, in order, already counted against `lease`.
        package var early: [DataChunk]
        /// True when the stream was given up before anyone asked for it: its beginning is gone, and
        /// the consumer gets nothing.
        package var lost = false
    }

    package let role: Role
    package let configuration: FrameConnection.Configuration
    private var queue: OutboundQueue
    /// The credit window of what this side sends.
    package private(set) var window: AdaptiveWindow
    private var credits: CreditReporter
    private var pings: [UInt64: PingRecord] = [:]
    private var nextNonce: UInt64 = 1
    private var unansweredPings = 0
    /// The PING of the round-trip probe in flight: no second probe goes out until it is answered or its
    /// hold runs out.
    private var probe: UInt64?
    private var inbound: [UInt32: Inbound] = [:]
    private var leases: [UInt64: Lease] = [:]
    private var nextLease: UInt64 = 1
    private var receivedCounted: UInt64 = 0
    private var orphanBytes = 0

    package init(role: Role, configuration: FrameConnection.Configuration = .init()) {
        self.role = role
        self.configuration = configuration
        queue = OutboundQueue(lagAge: configuration.lagAge)
        window = AdaptiveWindow(configuration: configuration.window)
        credits = CreditReporter(threshold: configuration.creditThreshold)
    }

    /// The most counted bytes the peer may have unconfirmed.
    ///
    /// The protocol's largest window and the one chunk it may send past a full one: a protocol constant,
    /// not this side's own configuration, since the peer's window is the peer's.
    private static let unconfirmedLimit = AdaptiveWindow.largestWindow + DataChunk.maximumBytes

    // MARK: - Sending

    /// Queues a frame this side sends; it must pass `Frame.validate()`.
    package mutating func enqueue(_ frame: Frame, at now: Duration) {
        queue.enqueue(frame, at: now)
    }

    /// Sets the policy of a stream this side sends, before its first chunk.
    package mutating func open(_ stream: UInt32, policy: OutboundQueue.StreamPolicy) {
        queue.open(stream, policy: policy)
    }

    /// Drops what is queued of a stream this side sends and forgets it.
    package mutating func forget(_ stream: UInt32) {
        queue.forget(stream)
    }

    /// Whether the queued control frames outgrew their bound: the connection is to end.
    package var isOverloaded: Bool { queue.isOverloaded }

    /// Whether nothing waits to be sent.
    package var isIdle: Bool { queue.isEmpty }

    /// Counted bytes of a stream queued and not yet sent.
    package func queuedBytes(of stream: UInt32) -> Int {
        queue.queuedBytes(of: stream)
    }

    /// Gets the queue ready for `next(at:)`: drops terminal streams that fell behind and sends a
    /// due round-trip probe once nothing is in flight.
    ///
    /// - Parameter now: The current time.
    /// - Returns: The streams whose DATA was dropped: each needs a snapshot of a newer epoch.
    package mutating func prepare(at now: Duration) -> [UInt32] {
        window.settleProbe(at: now)
        let lagging = queue.dropLagging(windowSize: window.size, at: now)
        // A probe whose hold ran out without an answer gives way to the next one.
        if !window.needsRTTProbe(at: now) { probe = nil }
        if window.needsRTTProbe(at: now), window.inFlight == 0, probe == nil {
            probe = sendPing(at: now)
        }
        return lagging
    }

    /// Drops terminal streams that fell behind, as ``prepare(at:)`` does, while no batch is taken: the transport
    /// still writes the one before.
    ///
    /// - Parameter now: The current time.
    /// - Returns: The streams whose DATA was dropped: each needs a snapshot of a newer epoch.
    package mutating func dropLagging(at now: Duration) -> [UInt32] {
        queue.dropLagging(windowSize: window.size, at: now)
    }

    /// Takes the next frame to send, `nil` when nothing may go out now.
    package mutating func next(at now: Duration) -> Frame? {
        queue.next(window: &window, at: now)
    }

    /// Sends the heartbeat PING.
    ///
    /// - Parameter now: The current time.
    /// - Returns: `false` when the peer left `missedPingLimit` PINGs in a row unanswered: the
    ///   connection is dead.
    package mutating func heartbeat(at now: Duration) -> Bool {
        guard unansweredPings < configuration.missedPingLimit else { return false }
        unansweredPings += 1
        sendPing(at: now)
        return true
    }

    /// Whether `tick(at:)` has work within `creditInterval`: small credits to confirm, terminal
    /// DATA that may start lagging, a probe hold that may run out, streams nobody asked for.
    package func needsTick(at now: Duration) -> Bool {
        credits.hasUnreported || queue.hasDroppableData
            || (window.needsRTTProbe(at: now) && queue.queuedDataBytes > 0)
            || inbound.values.contains { !$0.isOpen }
    }

    /// Confirms processed bytes below the threshold and gives up on streams nobody asked for
    /// within `orphanTimeout`.
    package mutating func tick(at now: Duration) {
        if let credit = credits.flush() { queue.enqueue(.credit(credit), at: now) }
        for (stream, state) in inbound {
            switch state {
            case .orphaned(let chunks, let since) where now - since > configuration.orphanTimeout:
                drop(chunks, at: now)
                inbound[stream] = .discarded(since: now)
            case .discarded(let since) where now - since > configuration.orphanTimeout:
                inbound[stream] = nil
            case .open, .orphaned, .discarded:
                break
            }
        }
    }

    @discardableResult
    private mutating func sendPing(at now: Duration) -> UInt64 {
        let nonce = nextNonce
        nextNonce += 1
        pings[nonce] = PingRecord(sentAt: now, inFlight: window.inFlight)
        queue.enqueue(.ping(Ping(nonce: nonce, sentAtMonotonicNanos: now.nanoseconds)), at: now)
        return nonce
    }

    // MARK: - Receiving

    /// Takes a frame from the peer.
    ///
    /// - Parameters:
    ///   - frame: The frame.
    ///   - now: When it arrived.
    /// - Returns: What the owner gets: an RPC payload, a chunk for a consumer or the round trip a PONG measured;
    ///   `nil` for frames the connection handles itself.
    /// - Throws: `FrameConnection.End` when the peer broke flow control.
    package mutating func receive(_ frame: Frame, at now: Duration) throws(FrameConnection.End) -> Arrival? {
        switch frame {
        case .rpc(let json):
            return .rpc(json)
        case .data(let chunk):
            return try receive(chunk, at: now)
        case .credit(let credit):
            // A stream's own CREDIT has no meaning to the window, which is the connection's.
            guard credit.stream == Credit.connectionStream else { return nil }
            guard window.credited(credit.consumed, at: now) else { throw .creditViolation }
        case .ping(let ping):
            queue.enqueue(.pong(ping), at: now)
        case .pong(let pong):
            // Only a PING this side sent measures anything; the echoed time is the peer's to change.
            guard let record = pings[pong.nonce] else { return nil }
            // The transport keeps order: the PINGs before this one will never be answered.
            pings = pings.filter { $0.key > pong.nonce }
            unansweredPings = 0
            if let probe, probe <= pong.nonce { self.probe = nil }
            let roundTrip = now - record.sentAt
            window.rttSample(roundTrip, inFlightAtSend: record.inFlight, at: now)
            return .roundTrip(roundTrip)
        }
        return nil
    }

    private mutating func receive(_ chunk: DataChunk, at now: Duration) throws(FrameConnection.End) -> Arrival? {
        if chunk.countsTowardCredit {
            receivedCounted += UInt64(chunk.bytes.count)
            guard receivedCounted - credits.consumed <= UInt64(Self.unconfirmedLimit) else { throw .creditViolation }
        } else if role == .client {
            throw .misdirectedInput
        }
        switch inbound[chunk.stream] {
        case .open(let lease):
            leases[lease]?.unconfirmed += chunk.countedBytes
            if chunk.flags.contains(.end) { inbound[chunk.stream] = nil }
            return .chunk(chunk, lease: lease)
        case .orphaned(var chunks, let since):
            try hold(chunk)
            chunks.append(chunk)
            inbound[chunk.stream] = .orphaned(chunks, since: since)
        case .discarded:
            confirm(chunk.countedBytes, at: now)
            inbound[chunk.stream] = chunk.flags.contains(.end) ? nil : .discarded(since: now)
        case nil:
            try hold(chunk)
            inbound[chunk.stream] = .orphaned([chunk], since: now)
        }
        return nil
    }

    private mutating func hold(_ chunk: DataChunk) throws(FrameConnection.End) {
        orphanBytes += chunk.bytes.count
        // Input does not count toward credits, so the orphans' own bound is what limits it.
        guard orphanBytes <= Self.unconfirmedLimit else { throw .creditViolation }
    }

    /// Gives a stream of the peer to a consumer, with the chunks that came before it.
    ///
    /// - Parameters:
    ///   - stream: The stream id the peer gave in an RPC answer.
    ///   - now: The current time.
    /// - Returns: The consumer's lease and what it gets at once.
    package mutating func openInbound(_ stream: UInt32, at now: Duration) -> Opened {
        let lease = nextLease
        nextLease += 1
        var opened = Opened(lease: lease, replaced: nil, early: [])
        switch inbound[stream] {
        case .open(let earlier):
            // The earlier consumer keeps what it has and confirms it under its own lease.
            opened.replaced = earlier
        case .orphaned(let chunks, _):
            orphanBytes -= chunks.reduce(0) { $0 + $1.bytes.count }
            opened.early = chunks
        case .discarded:
            opened.lost = true
            return opened
        case nil:
            break
        }
        leases[lease] = Lease(stream: stream, unconfirmed: opened.early.reduce(0) { $0 + $1.countedBytes })
        inbound[stream] = opened.early.contains { $0.flags.contains(.end) } ? nil : .open(lease: lease)
        return opened
    }

    /// Confirms a chunk the consumer of `lease` is done with.
    ///
    /// A chunk of a lease that was let go is already confirmed and counts nothing.
    ///
    /// - Returns: Whether a CREDIT was queued.
    @discardableResult
    package mutating func processed(_ chunk: DataChunk, lease: UInt64, at now: Duration) -> Bool {
        guard let unconfirmed = leases[lease]?.unconfirmed else { return false }
        let count = min(chunk.countedBytes, unconfirmed)
        leases[lease]?.unconfirmed -= count
        return confirm(count, at: now)
    }

    /// Lets go of a consumer's stream: what it was given and did not confirm counts as processed,
    /// and what still comes of the stream is confirmed on arrival.
    ///
    /// - Returns: Whether a CREDIT was queued.
    @discardableResult
    package mutating func release(_ lease: UInt64, at now: Duration) -> Bool {
        guard let released = leases.removeValue(forKey: lease) else { return false }
        if case .open(lease: lease) = inbound[released.stream] { inbound[released.stream] = .discarded(since: now) }
        return confirm(released.unconfirmed, at: now)
    }

    /// Drops a stream of the peer nobody will read, whether or not its chunks came yet.
    ///
    /// - Returns: The lease of the stream's consumer, which gets no more chunks.
    @discardableResult
    package mutating func discard(_ stream: UInt32, at now: Duration) -> UInt64? {
        switch inbound[stream] {
        case .open(let lease):
            release(lease, at: now)
            return lease
        case .orphaned(let chunks, _):
            drop(chunks, at: now)
            inbound[stream] = chunks.contains { $0.flags.contains(.end) } ? nil : .discarded(since: now)
        case .discarded, nil:
            inbound[stream] = .discarded(since: now)
        }
        return nil
    }

    private mutating func drop(_ orphans: [DataChunk], at now: Duration) {
        orphanBytes -= orphans.reduce(0) { $0 + $1.bytes.count }
        confirm(orphans.reduce(0) { $0 + $1.countedBytes }, at: now)
    }

    @discardableResult
    private mutating func confirm(_ count: Int, at now: Duration) -> Bool {
        guard count > 0, let credit = credits.consume(count) else { return false }
        queue.enqueue(.credit(credit), at: now)
        return true
    }
}

private struct PingRecord: Sendable {
    var sentAt: Duration
    var inFlight: Int
}

private struct Lease: Sendable {
    var stream: UInt32
    /// Counted bytes given to the consumer and not confirmed.
    var unconfirmed: Int
}

private enum Inbound: Sendable {
    case open(lease: UInt64)
    /// Chunks that came before anyone asked for the stream: its RPC answer is still on its way to
    /// the caller, or the caller is gone.
    case orphaned([DataChunk], since: Duration)
    /// Nobody reads the stream: what comes is confirmed at once, until `end` or a quiet `orphanTimeout`.
    case discarded(since: Duration)

    var isOpen: Bool {
        if case .open = self { return true }
        return false
    }
}

extension DataChunk {
    /// The bytes the chunk counts against the credit window.
    var countedBytes: Int { countsTowardCredit ? bytes.count : 0 }
}
