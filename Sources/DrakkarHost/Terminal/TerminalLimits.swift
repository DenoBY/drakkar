import DrakkarProtocol

/// What the clients of a terminal's copy may ask of the terminal, all of them together.
enum TerminalLimits {
    static let snapshotInterval = Duration.seconds(1)
    static let sizeInterval = Duration.milliseconds(250)
    static let columns: ClosedRange<UInt16> = 20...300
    static let rows: ClosedRange<UInt16> = 5...200
    /// The most of a snapshot under way to a client at once: the connection's other streams go in between.
    static let partBytes = 256 << 10
    static let queueBytes = 1 << 20

    static func clamped(_ size: TerminalSize) -> TerminalSize {
        TerminalSize(
            cols: min(max(size.cols, columns.lowerBound), columns.upperBound),
            rows: min(max(size.rows, rows.lowerBound), rows.upperBound)
        )
    }
}

struct TerminalClock: Sendable {
    var now: @Sendable () -> ContinuousClock.Instant = { .now }
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
}

struct TerminalPace {
    let interval: Duration
    private var last: ContinuousClock.Instant?

    init(every interval: Duration) {
        self.interval = interval
    }

    /// A moment taken and not come yet serves again: a client that comes back over and over waits no longer for it.
    mutating func next(at now: ContinuousClock.Instant) -> Duration {
        let moment = last.map { $0 > now ? $0 : max(now, $0 + interval) } ?? now
        last = moment
        return moment - now
    }
}
