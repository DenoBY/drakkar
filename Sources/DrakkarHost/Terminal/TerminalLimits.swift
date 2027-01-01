import DrakkarProtocol

/// What the clients of a terminal's copy may ask of the terminal, all of them together.
enum TerminalLimits {
    static let snapshotInterval = Duration.seconds(1)
    /// Who opens a terminal asks for its screen, its history and more of that at once.
    static let snapshotsPerInterval = 3
    /// Past so many rows the whole history costs hardly more: libghostty keeps 10 MB of it.
    static let mostRowsOfTail = 20_000
    static let sizeInterval = Duration.milliseconds(250)
    static let columns: ClosedRange<UInt16> = 20...300
    static let rows: ClosedRange<UInt16> = 5...200
    /// The most of a snapshot under way to a client at once: the connection's other streams go in between.
    static let partBytes = 256 << 10

    static func history(rows: Int) -> TerminalSnapshotScope {
        rows > mostRowsOfTail ? .scrollback : .tail(rows: max(rows, 1))
    }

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
    let count: Int
    private var latest: [ContinuousClock.Instant] = []

    init(_ count: Int = 1, every interval: Duration) {
        self.count = count
        self.interval = interval
    }

    /// A moment taken and not come yet serves again: a client that comes back over and over waits no longer for it.
    mutating func next(at now: ContinuousClock.Instant) -> Duration {
        if let last = latest.last, last > now { return last - now }
        let moment = latest.count < count ? now : max(now, latest.removeFirst() + interval)
        latest.append(moment)
        return moment - now
    }
}
