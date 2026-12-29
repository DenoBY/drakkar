/// The send queue of one side of a connection: what goes out next.
///
/// Order: terminal input, then control frames (RPC, events, CREDIT, PING, PONG), then snapshots,
/// then DATA of the streams in turn; after each piece of a snapshot one chunk of DATA goes, of a stream with no
/// snapshot of its own queued, so a pane's history does not hold the echo in another. Input and control frames never wait for credits; snapshots
/// and DATA go only while the window allows. So an RPC answer overtakes every queued DATA byte
/// and waits only for the bytes already in flight.
///
/// A terminal stream that falls behind (more unsent than the window, or its oldest chunk older
/// than `lagAge`) loses its queued DATA, and its owner sends a snapshot of a newer epoch: the
/// terminal never stops for a slow client. Other streams wait for credits.
///
/// A terminal stream that ends sends its last screen before its `end` (`DataFlags.lastScreen`): once the program
/// is gone, no owner is left to answer a drop with a snapshot, so the queue answers it with that screen.
package struct OutboundQueue: Sendable {
    /// What happens to a stream's DATA when the client is slower than its source.
    package enum StreamPolicy: Sendable {
        /// The DATA waits for credits: files, transfers, large answers.
        case reliable
        /// The DATA is dropped for a snapshot: a terminal's output to a client. Its last screen waits in the
        /// queue and goes only after a drop.
        case dropsWhenLagging
        /// The DATA is dropped for a snapshot, but the stream goes to a peer that passes it on to clients of its
        /// own, as a session's to its daemon: the last screen goes along for the peer to hold for them.
        case dropsWhenLaggingToRelay

        var drops: Bool { self != .reliable }
    }

    /// The age of the oldest unsent chunk at which a terminal stream counts as lagging.
    package var lagAge: Duration
    private var input = Fifo<Frame>()
    private var control = Fifo<Frame>()
    private var snapshots = Fifo<DataChunk>()
    private var streams: [UInt32: StreamQueue] = [:]
    private var rotation = Fifo<UInt32>()
    private var snapshotWentLast = false
    private var lastLagDropAt: Duration?
    private var queuedPongs = 0
    private var queuedCredit = false
    /// Bytes of the control frames queued and not yet sent.
    private var controlBytes = 0

    /// The most bytes of control frames (RPC, events, CREDIT, PING, PONG) queued at once.
    ///
    /// A peer that does not read lets them pile up: past this the connection ends with
    /// `FrameConnection.End.overloaded`, and the client's reconnect resends its calls and resumes its
    /// subscriptions from their cursors, so nothing is dropped unseen.
    package static let maximumControlBytes = 32 * 1024 * 1024

    /// The most PONGs queued at once: a peer that pings faster than this side writes gets no more,
    /// which it reads as missed PINGs, rather than a queue that grows without end.
    package static let maximumQueuedPongs = 16

    package init(lagAge: Duration = .seconds(1)) {
        self.lagAge = lagAge
    }

    /// Whether the queued control frames outgrew ``maximumControlBytes``: the connection is to end.
    package var isOverloaded: Bool { controlBytes > Self.maximumControlBytes }

    /// Sets the policy of a stream before its first chunk; a stream not opened is `reliable`.
    package mutating func open(_ stream: UInt32, policy: StreamPolicy) {
        streams[stream, default: StreamQueue()].policy = policy
    }

    /// Drops everything queued of a stream and forgets it.
    package mutating func forget(_ stream: UInt32) {
        streams[stream] = nil
        snapshots.keep { $0.stream != stream }
    }

    /// Counted bytes queued and not yet sent.
    package var queuedDataBytes: Int {
        streams.values.reduce(0) { $0 + $1.bytes } + snapshots.elements.reduce(0) { $0 + $1.bytes.count }
    }

    /// Counted bytes of one stream queued and not yet sent.
    package func queuedBytes(of stream: UInt32) -> Int {
        (streams[stream]?.bytes ?? 0)
            + snapshots.elements.reduce(0) { $0 + ($1.stream == stream ? $1.bytes.count : 0) }
    }

    /// Whether nothing waits to be sent.
    package var isEmpty: Bool {
        input.isEmpty && control.isEmpty && snapshots.isEmpty && streams.values.allSatisfy(\.isEmpty)
    }

    /// Whether a terminal stream has unsent DATA that may start lagging.
    package var hasDroppableData: Bool {
        streams.values.contains { $0.policy.drops && $0.bytes > 0 }
    }

    /// Queues a frame.
    ///
    /// A chunk of an older epoch than its stream's is dropped; a chunk of a newer epoch drops
    /// everything queued of the older ones. After the stream lagged, its chunks wait for the
    /// newer epoch, except `end`, which ends the stream at whatever epoch it reached.
    ///
    /// - Parameters:
    ///   - frame: The frame; it must pass `Frame.validate()`.
    ///   - now: The current time, the age of a DATA chunk.
    package mutating func enqueue(_ frame: Frame, at now: Duration) {
        guard case .data(var chunk) = frame else {
            enqueueControl(frame)
            return
        }
        guard chunk.countsTowardCredit else {
            input.append(frame)
            return
        }
        var queue = streams[chunk.stream, default: StreamQueue()]
        defer { streams[chunk.stream] = queue }
        if chunk.flags.contains(.lastScreen) {
            enqueueLastScreen(chunk, in: &queue, at: now)
            return
        }
        if chunk.epoch > queue.epoch {
            queue.epoch = chunk.epoch
            queue.removeAll()
            snapshots.keep { $0.stream != chunk.stream }
        }
        if chunk.flags.contains(.end), chunk.epoch < queue.epoch { chunk.epoch = queue.epoch }
        guard chunk.epoch == queue.epoch, !queue.awaitsNewEpoch || chunk.flags.contains(.end) else { return }
        if chunk.flags.contains(.snapshot) {
            snapshots.append(chunk)
            return
        }
        append(chunk, to: &queue, at: now)
    }

    private mutating func append(_ chunk: DataChunk, to queue: inout StreamQueue, at now: Duration) {
        queue.append(chunk, at: now)
        if !queue.inRotation {
            queue.inRotation = true
            rotation.append(chunk.stream)
        }
    }

    /// Queues a piece of the screen at a terminal stream's end: the snapshot the stream needs if its DATA was
    /// dropped, or is dropped before its `end` goes.
    private mutating func enqueueLastScreen(_ chunk: DataChunk, in queue: inout StreamQueue, at now: Duration) {
        guard queue.policy.drops, chunk.epoch >= queue.epoch else { return }
        if queue.awaitsNewEpoch || chunk.epoch == queue.epoch {
            // The DATA before it was dropped, or the screen's first pieces already became the snapshot.
            queue.adopt(epoch: chunk.epoch)
            snapshots.append(chunk.asSnapshot)
        } else if queue.policy == .dropsWhenLaggingToRelay {
            append(chunk, to: &queue, at: now)
        } else {
            queue.hold(chunk)
        }
    }

    private mutating func enqueueControl(_ frame: Frame) {
        switch frame {
        case .pong:
            guard queuedPongs < Self.maximumQueuedPongs else { return }
            queuedPongs += 1
        case .credit where queuedCredit:
            // `consumed` counts from the start: the newer CREDIT says all the older one did.
            control.keep { frame in
                guard case .credit = frame else { return true }
                return false
            }
            controlBytes -= Frame.credit(Credit(consumed: 0)).encodedCount
        case .credit:
            queuedCredit = true
        default:
            break
        }
        control.append(frame)
        controlBytes += frame.encodedCount
    }

    private mutating func takeControl() -> Frame {
        let frame = control.removeFirst()
        controlBytes -= frame.encodedCount
        switch frame {
        case .pong: queuedPongs -= 1
        case .credit: queuedCredit = false
        default: break
        }
        return frame
    }

    /// Takes the next frame to send.
    ///
    /// - Parameters:
    ///   - window: The connection's credit window; a snapshot or DATA taken is recorded as sent.
    ///   - now: The current time.
    /// - Returns: The frame, or `nil` when nothing may go out now.
    package mutating func next(window: inout AdaptiveWindow, at now: Duration) -> Frame? {
        if !input.isEmpty { return input.removeFirst() }
        if !control.isEmpty { return takeControl() }
        let backlog = hasLagged(at: now) ? Int.max : queuedDataBytes
        let stream = nextStreamWithoutSnapshot()
        if let snapshot = snapshots.first, stream == nil || !snapshotWentLast {
            guard window.allows(snapshot.bytes.count, backlog: backlog, at: now) else { return nil }
            window.sent(snapshot.bytes.count, at: now)
            snapshotWentLast = true
            return .data(snapshots.removeFirst())
        }
        if let stream, let size = streams[stream]?.firstSize {
            guard window.allows(size, backlog: backlog, at: now), let chunk = streams[stream]?.removeFirst() else {
                return nil
            }
            _ = rotation.removeFirst()
            snapshotWentLast = false
            if chunk.flags.contains(.end), streams[stream]?.isEmpty == true {
                // A stream id is not used again on a connection: its queue goes with its last chunk.
                streams[stream] = nil
            } else if streams[stream]?.isEmpty == true {
                streams[stream]?.inRotation = false
            } else {
                rotation.append(stream)
            }
            window.sent(size, at: now)
            return .data(chunk)
        }
        if !hasLagged(at: now) { window.markAppLimited() }
        return nil
    }

    /// Brings the stream whose turn it is to the front of the rotation; one with a snapshot queued lets the others by.
    private mutating func nextStreamWithoutSnapshot() -> UInt32? {
        let withSnapshot = Set(snapshots.elements.lazy.map(\.stream))
        for _ in 0..<rotation.count {
            guard let stream = rotation.first else { return nil }
            let hasData = streams[stream]?.firstSize != nil
            if hasData, !withSnapshot.contains(stream) { return stream }
            _ = rotation.removeFirst()
            if hasData {
                rotation.append(stream)
            } else {
                // The stream was forgotten or its DATA dropped since it took its turn.
                streams[stream]?.inRotation = false
            }
        }
        return nil
    }

    /// Whether a terminal stream lagged a moment ago.
    ///
    /// That is a flood, whose queue shows the drop rather than a sender short of data: the window must keep measuring
    /// the path, and a probe must hold the flood.
    private func hasLagged(at now: Duration) -> Bool {
        lastLagDropAt.map { now - $0 <= lagAge } ?? false
    }

    /// Drops the queued DATA of terminal streams that fell behind.
    ///
    /// - Parameters:
    ///   - windowSize: The connection's window: more unsent than this is lagging.
    ///   - now: The current time.
    /// - Returns: The streams whose DATA was dropped and that hold no last screen: each needs a snapshot of a
    ///   newer epoch.
    package mutating func dropLagging(windowSize: Int, at now: Duration) -> [UInt32] {
        var lagging: [UInt32] = []
        for (stream, queue) in streams where queue.policy.drops && !queue.awaitsNewEpoch {
            guard let oldest = queue.oldestDataAt, queue.bytes > windowSize || now - oldest > lagAge else { continue }
            let screen = streams[stream]?.dropForSnapshot() ?? []
            if screen.isEmpty {
                lagging.append(stream)
            } else {
                for piece in screen {
                    snapshots.append(piece)
                }
            }
            lastLagDropAt = now
        }
        return lagging.sorted()
    }
}

private struct StreamQueue: Sendable {
    var policy = OutboundQueue.StreamPolicy.reliable
    var epoch: UInt32 = 0
    var awaitsNewEpoch = false
    var inRotation = false
    private(set) var bytes = 0
    private var chunks = Fifo<(chunk: DataChunk, at: Duration)>()

    /// The screen at the stream's end, kept back unless the DATA before it is dropped.
    private var held: [DataChunk] = []

    var isEmpty: Bool { chunks.isEmpty }
    var firstSize: Int? { chunks.first?.chunk.bytes.count }

    /// When the oldest DATA a drop would lose was queued: not the stream's `end` or its last screen.
    var oldestDataAt: Duration? {
        chunks.elements.first { !$0.chunk.flags.contains(.end) && !$0.chunk.flags.contains(.lastScreen) }?.at
    }

    mutating func append(_ chunk: DataChunk, at now: Duration) {
        chunks.append((chunk, now))
        bytes += chunk.bytes.count
    }

    mutating func removeFirst() -> DataChunk? {
        guard !chunks.isEmpty else { return nil }
        let chunk = chunks.removeFirst().chunk
        bytes -= chunk.bytes.count
        return chunk
    }

    mutating func removeAll() {
        chunks = Fifo()
        held = []
        bytes = 0
        awaitsNewEpoch = false
    }

    mutating func hold(_ piece: DataChunk) {
        if held.first.map({ $0.epoch != piece.epoch }) ?? false { held = [] }
        held.append(piece)
    }

    /// Moves the stream to the epoch of its last screen, which became its snapshot; its `end` goes in that epoch.
    mutating func adopt(epoch newer: UInt32) {
        epoch = newer
        awaitsNewEpoch = false
        var ends = Fifo<(chunk: DataChunk, at: Duration)>()
        for var entry in chunks.elements {
            entry.chunk.epoch = newer
            ends.append(entry)
        }
        chunks = ends
    }

    /// Drops the queued DATA but `end`, which the client needs whatever it missed.
    ///
    /// - Returns: The stream's last screen, the snapshot that covers the drop; empty when its owner is to send one.
    mutating func dropForSnapshot() -> [DataChunk] {
        let screen = held + chunks.elements.map(\.chunk).filter { $0.flags.contains(.lastScreen) }
        held = []
        chunks.keep { $0.chunk.flags.contains(.end) }
        bytes = chunks.elements.reduce(0) { $0 + $1.chunk.bytes.count }
        guard let first = screen.first else {
            awaitsNewEpoch = true
            return []
        }
        adopt(epoch: first.epoch)
        return screen.map(\.asSnapshot)
    }
}

extension DataChunk {
    /// The piece of a last screen as the snapshot it becomes.
    fileprivate var asSnapshot: DataChunk {
        var chunk = self
        chunk.flags.remove(.lastScreen)
        return chunk
    }
}
