import DrakkarModel

/// A copy of a terminal for a reader outside of it: a snapshot of its state and, from exactly that point on, every
/// byte the terminal takes and every new size. ``TerminalView/openTap(from:)`` makes one.
///
/// The reader takes pieces with ``next()`` at its own pace and holds nothing up by being slow. Past
/// ``TerminalCopyLimits/queuedOutput`` it has not taken, the queue is dropped, and a fresh snapshot of the screen is
/// made once it reads again.
package nonisolated final class TerminalTap: Sendable {
    package typealias Scope = TerminalCopyScope
    package typealias Piece = TerminalCopyPiece<TerminalGridSize>

    /// The most output handed out per ``paceInterval``: a reader that swallows a flood as fast as it comes would slow
    /// the terminal itself down.
    package static let paceBytes = 256 << 10
    package static let paceInterval = Duration.milliseconds(8)

    static let gatherPause = Duration.milliseconds(8)
    static let gatherRestartLimit = 3
    static let newSizePause = Duration.milliseconds(50)
    static let newSizeWaitLimit = 4

    fileprivate struct Gathering {
        let scope: Scope
        var before: [Piece]
        var start: [UInt8]
        var partsFromNewest: [[UInt8]] = []
        var screens: [UInt8]
        var size: TerminalGridSize
        var isOver = false
        var hasMore = false

        var byteCount: Int { partsFromNewest.reduce(start.count + screens.count) { $0 + $1.count } }

        /// Tap.zig hands the history over in parts of 1024 cells, rounded down to whole rows and at least one.
        private var rowsInPart: Int { max(1024 / size.columns, 1) }

        mutating func add(_ part: [UInt8]) {
            partsFromNewest.append(part)
            guard case .tail(let rows) = scope, partsFromNewest.count * rowsInPart >= rows else { return }
            endEarly()
        }

        mutating func endEarly() {
            guard !isOver else { return }
            isOver = true
            hasMore = scope != .scrollback
        }

        var piece: Piece {
            var bytes = Scope.scrollback.reset
            bytes.reserveCapacity(bytes.count + byteCount)
            bytes += start
            for part in partsFromNewest.reversed() { bytes += part }
            return .snapshot(hasMore ? scope : .scrollback, bytes + screens, size)
        }
    }

    fileprivate struct State {
        var queue: TerminalCopyQueue<TerminalGridSize>
        var asked = false
        var start: [UInt8] = []
        var gathering: Gathering?
        var restarts = 0
        var isBehind = false
        var nextAsk = ContinuousClock.now
        var comingSize: TerminalGridSize?
        var newSizeWaits = 0
        var lastSize: TerminalGridSize?
        var failed = false
        var ended = false
        var pace = TerminalTapPace()

        var isIdle: Bool {
            !ended && !failed && gathering == nil && queue.pieces.isEmpty && (queue.owed == nil || asked)
        }

        mutating func startOver(owing scope: Scope) {
            queue.fallBehind(owing: scope)
            asked = false
            gathering = nil
        }
    }

    private enum Step {
        case take(Piece)
        case ask(Ask)
        case pause(until: ContinuousClock.Instant)
        case wait
        case end(failed: Bool)
    }

    enum Ask: Equatable, Sendable {
        case snapshot(Scope)
        case moreScrollback
    }

    enum Event {
        case partBeforeScrollback
        case snapshot(Scope)
        case olderScrollback
        case output
        case resized
    }

    private static let log = DrakkarLog(.terminal)
    private let state: WaitableState<State>
    private let ask: @MainActor @Sendable (TerminalTap, Ask) -> Bool

    init(from scope: Scope, ask: @escaping @MainActor @Sendable (TerminalTap, Ask) -> Bool) {
        state = WaitableState(State(queue: TerminalCopyQueue(owed: scope)))
        self.ask = ask
    }

    var isGathering: Bool { state.withLock { $0.gathering?.isOver == false } }
    var hasEnded: Bool { state.withLock { $0.ended } }

    // MARK: - Reader

    /// One task reads at a time.
    ///
    /// - Returns: `nil` once the terminal or its program is gone and all it wrote was taken, after
    ///   ``TerminalView/closeTap(_:)``, or when the task is cancelled.
    package func next() async -> Piece? {
        while !Task.isCancelled {
            switch state.withLock({ Self.step(&$0, at: .now) }) {
            case .take(let piece): return piece
            case .ask(let wanted): if await !ask(self, wanted), !hasPieces(without: wanted) { return nil }
            case .pause(let instant): try? await Task.sleep(until: instant)
            case .wait: await state.changed { $0.isIdle }
            case .end(let failed):
                if failed { Self.log.error("libghostty could not make a snapshot of a terminal") }
                return nil
            }
        }
        return nil
    }

    package func requestSnapshot(_ scope: Scope) {
        state.change { state in
            if let coming = state.gathering?.scope, coming >= scope { return }
            state.restarts = 0
            state.queue.owe(scope)
            state.asked = false
        }
    }

    private static func step(_ state: inout State, at now: ContinuousClock.Instant) -> Step {
        if state.isIdle { return .wait }
        if let gathering = state.gathering { return step(&state, gathering, at: now) }
        let scopeToAsk = state.asked || state.failed ? nil : state.queue.owed
        if let scopeToAsk, now >= state.nextAsk {
            state.asked = true
            return .ask(.snapshot(scopeToAsk))
        }
        if let piece = state.queue.pieces.first {
            if let pause = state.pace.take(piece.byteCount, at: now) { return .pause(until: pause) }
            _ = state.queue.takeFirst()
            return .take(piece)
        }
        return scopeToAsk == nil ? .end(failed: state.failed) : .pause(until: state.nextAsk)
    }

    private static func step(
        _ state: inout State,
        _ gathering: Gathering,
        at now: ContinuousClock.Instant
    ) -> Step {
        if let piece = gathering.before.first {
            if let pause = state.pace.take(piece.byteCount, at: now) { return .pause(until: pause) }
            state.gathering?.before.removeFirst()
            return .take(piece)
        }
        guard gathering.isOver else {
            return now < state.nextAsk ? .pause(until: state.nextAsk) : .ask(.moreScrollback)
        }
        if let pause = state.pace.take(gathering.byteCount, at: now) { return .pause(until: pause) }
        state.gathering = nil
        state.restarts = 0
        if state.isBehind { state.startOver(owing: .screen) }
        state.isBehind = false
        return .take(gathering.piece)
    }

    private func hasPieces(without refused: Ask) -> Bool {
        state.withLock { state in
            switch refused {
            case .moreScrollback:
                state.gathering?.endEarly()
                return state.gathering != nil
            case .snapshot:
                state.ended = true
                return !state.queue.pieces.isEmpty
            }
        }
    }

    // MARK: - Terminal

    func expectNewSize(_ size: TerminalGridSize?) {
        state.change { state in
            guard state.comingSize != size else { return }
            state.comingSize = size
            state.newSizeWaits = 0
        }
    }

    func finish() {
        state.change { $0.ended = true }
    }

    func close() {
        state.change { state in
            state.ended = true
            state.queue = TerminalCopyQueue()
            state.gathering = nil
            state.start = []
        }
    }

    /// Runs with the terminal locked: it must never wait.
    func receive(_ event: Event, _ bytes: UnsafeBufferPointer<UInt8>, _ size: TerminalGridSize) {
        state.change { state in
            let sizeBefore = state.lastSize
            state.lastSize = size
            switch event {
            case .partBeforeScrollback: state.start = Array(bytes)
            case .snapshot(let scope): state.add(scope, bytes, size)
            case .olderScrollback: state.gather(bytes)
            case .output:
                state.add(bytes)
                if let sizeBefore, sizeBefore != size { state.add(size) }
            case .resized: state.add(size)
            }
        }
    }
}

nonisolated extension TerminalTap.State {
    fileprivate mutating func add(
        _ scope: TerminalTap.Scope,
        _ bytes: UnsafeBufferPointer<UInt8>,
        _ size: TerminalGridSize
    ) {
        // The reader may have asked for the scrollback since: that snapshot is still to come.
        guard let owed = queue.owed, asked, (owed == .screen) == (scope == .screen) else { return }
        guard bytes.isEmpty || !asksAgain(insteadOf: size) else { return }
        // libghostty hands over an empty one when it failed to make it.
        guard !bytes.isEmpty else {
            failed = true
            return
        }
        switch scope {
        case .screen: queue.add(snapshot: scope, scope.reset + bytes, size)
        case .tail, .scrollback:
            gathering = TerminalTap.Gathering(
                scope: owed,
                before: queue.takeAll(),
                start: start,
                screens: Array(bytes),
                size: size
            )
            queue.answered(with: owed)
            start = []
            nextAsk = .now + TerminalTap.gatherPause
        }
    }

    private mutating func asksAgain(insteadOf size: TerminalGridSize) -> Bool {
        guard let comingSize, comingSize != size, newSizeWaits < TerminalTap.newSizeWaitLimit else { return false }
        newSizeWaits += 1
        asked = false
        nextAsk = .now + TerminalTap.newSizePause
        return true
    }

    fileprivate mutating func gather(_ rows: UnsafeBufferPointer<UInt8>) {
        guard gathering?.isOver == false else { return }
        if rows.isEmpty { gathering?.isOver = true } else { gathering?.add(Array(rows)) }
        nextAsk = .now + TerminalTap.gatherPause
    }

    private mutating func gatherAgainWithinLimit() -> Bool {
        guard let scope = gathering?.scope, restarts < TerminalTap.gatherRestartLimit else { return false }
        restarts += 1
        startOver(owing: scope)
        return true
    }

    fileprivate mutating func add(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard !queue.awaitsSnapshot, !ended, !isBehind, !bytes.isEmpty else { return }
        guard !queue.add(output: bytes, joiningUpTo: TerminalTap.paceBytes) else { return }
        if gathering == nil {
            startOver(owing: .screen)
        } else if !gatherAgainWithinLimit() {
            _ = queue.takeAll()
            isBehind = true
        }
    }

    fileprivate mutating func add(_ size: TerminalGridSize) {
        guard !ended else { return }
        if queue.owed != nil {
            asked = false
            nextAsk = .now
        }
        if gathering?.isOver == false, gatherAgainWithinLimit() { return }
        gathering?.endEarly()
        guard !queue.awaitsSnapshot, !isBehind else { return }
        queue.add(size, replacingLastSize: true)
    }
}

nonisolated struct TerminalTapPace {
    private var start = ContinuousClock.now
    private var taken = 0

    mutating func take(_ count: Int, at now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        let intervals = (taken + TerminalTap.paceBytes - 1) / TerminalTap.paceBytes
        let end = start + TerminalTap.paceInterval * max(intervals, 1)
        if now >= end {
            start = now
            taken = 0
        } else if taken > 0, taken + count > TerminalTap.paceBytes {
            return end
        }
        taken += count
        return nil
    }
}

nonisolated extension TerminalTap.Piece {
    fileprivate var byteCount: Int {
        switch self {
        case .snapshot(_, let bytes, _), .output(let bytes): bytes.count
        case .resized, .gap: 0
        }
    }
}

nonisolated extension TerminalTap.Scope {
    fileprivate var reset: [UInt8] {
        switch self {
        case .tail, .scrollback: TerminalReset.whole
        case .screen: TerminalReset.keepingScrollback
        }
    }
}
