import DrakkarModel
import Synchronization

/// A copy of a terminal for a reader outside of it: a snapshot of its state and, from exactly that point on, every
/// byte the terminal takes and every new size. ``TerminalView/openTap(from:)`` makes one.
///
/// The reader takes pieces with ``next()`` at its own pace and holds nothing up by being slow. Past ``queueLimit``
/// of output it has not taken, the queue is dropped, and a fresh snapshot of the screen is made once it reads again.
package nonisolated final class TerminalTap: Sendable {
    package enum Scope: Sendable {
        /// Both screens while a program is on the alternate one; the reader's scrollback stays.
        case screen
        case scrollback
    }

    package enum Piece: Sendable, Equatable {
        /// The terminal at this point as VT, which resets the reader's terminal itself whatever state it is in. The
        /// reader takes the size first.
        case snapshot(Scope, [UInt8], TerminalGridSize)
        /// Bytes the program wrote, cut anywhere: inside an escape sequence or a character too.
        case output([UInt8])
        /// The terminal has a new size, from its window or, right after the output that did it, from its program. One
        /// that grew fills up from its scrollback: a reader without the same one takes a new snapshot.
        case resized(TerminalGridSize)
    }

    package static let queueLimit = 1 << 20
    /// The most output handed out per ``paceInterval``: a reader that swallows a flood as fast as it comes would slow
    /// the terminal itself down.
    package static let paceBytes = 256 << 10
    package static let paceInterval = Duration.milliseconds(8)

    static let gatherPause = Duration.milliseconds(8)
    static let gatherRestartLimit = 3
    static let newSizePause = Duration.milliseconds(50)
    static let newSizeWaitLimit = 4

    fileprivate struct Gathering {
        var start: [UInt8]
        var partsFromNewest: [[UInt8]] = []
        var screens: [UInt8]
        var size: TerminalGridSize
        var isWhole = false

        var byteCount: Int { partsFromNewest.reduce(start.count + screens.count) { $0 + $1.count } }

        var piece: Piece {
            var bytes = Scope.scrollback.reset
            bytes.reserveCapacity(bytes.count + byteCount)
            bytes += start
            for part in partsFromNewest.reversed() { bytes += part }
            return .snapshot(.scrollback, bytes + screens, size)
        }
    }

    fileprivate struct State {
        var queue: [Piece] = []
        var queuedOutput = 0
        var owed: Scope?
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
        var waiting: [CheckedContinuation<Void, Never>] = []
        var pace = TerminalTapPace()

        var isIdle: Bool {
            guard !ended, !failed, gathering == nil else { return false }
            return owed == nil ? queue.isEmpty : asked
        }

        mutating func owe(_ scope: Scope) {
            owed = scope
            asked = false
            gathering = nil
            dropQueue()
        }

        mutating func dropQueue() {
            queue = []
            queuedOutput = 0
        }

        mutating func wake() -> [CheckedContinuation<Void, Never>] {
            defer { waiting = [] }
            return waiting
        }
    }

    private enum Step {
        case take(Piece)
        case join(Gathering)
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
    private let state: Mutex<State>
    private let ask: @MainActor @Sendable (TerminalTap, Ask) -> Bool

    init(from scope: Scope, ask: @escaping @MainActor @Sendable (TerminalTap, Ask) -> Bool) {
        var initial = State()
        initial.owed = scope
        state = Mutex(initial)
        self.ask = ask
    }

    var isGathering: Bool { state.withLock { $0.gathering?.isWhole == false } }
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
            case .join(let gathering): return gathering.piece
            case .ask(let wanted): if await !ask(self, wanted), !endGatheringEarly() { return nil }
            case .pause(let instant): try? await Task.sleep(until: instant)
            case .wait: await somethingNew()
            case .end(let failed):
                if failed { Self.log.error("libghostty could not make a snapshot of a terminal") }
                return nil
            }
        }
        return nil
    }

    package func requestSnapshot(_ scope: Scope) {
        change { state in
            guard state.gathering == nil else { return }
            state.restarts = 0
            state.owe(state.queue.holdsScrollback || state.owed == .scrollback ? .scrollback : scope)
        }
    }

    private static func step(_ state: inout State, at now: ContinuousClock.Instant) -> Step {
        if state.isIdle { return .wait }
        if let scope = state.owed {
            guard !state.failed, !state.asked else { return .end(failed: state.failed) }
            guard now >= state.nextAsk else { return .pause(until: state.nextAsk) }
            state.asked = true
            return .ask(.snapshot(scope))
        }
        if let gathering = state.gathering { return step(&state, gathering, at: now) }
        guard let piece = state.queue.first else { return .end(failed: false) }
        if let pause = state.pace.take(piece.byteCount, at: now) { return .pause(until: pause) }
        state.queue.removeFirst()
        if case .output(let bytes) = piece { state.queuedOutput -= bytes.count }
        return .take(piece)
    }

    private static func step(
        _ state: inout State,
        _ gathering: Gathering,
        at now: ContinuousClock.Instant
    ) -> Step {
        guard gathering.isWhole else {
            return now < state.nextAsk ? .pause(until: state.nextAsk) : .ask(.moreScrollback)
        }
        if let pause = state.pace.take(gathering.byteCount, at: now) { return .pause(until: pause) }
        state.gathering = nil
        state.restarts = 0
        if state.isBehind { state.owe(.screen) }
        state.isBehind = false
        return .join(gathering)
    }

    private func endGatheringEarly() -> Bool {
        state.withLock { state in
            state.gathering?.isWhole = true
            return state.gathering != nil
        }
    }

    private func somethingNew() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let goesOn = state.withLock { state in
                    guard !Task.isCancelled, state.isIdle else { return true }
                    state.waiting.append(continuation)
                    return false
                }
                if goesOn { continuation.resume() }
            }
        } onCancel: {
            change { _ in }
        }
    }

    private func change(_ body: (inout State) -> Void) {
        let waiting = state.withLock { state in
            body(&state)
            return state.wake()
        }
        for continuation in waiting { continuation.resume() }
    }

    // MARK: - Terminal

    func expectNewSize(_ size: TerminalGridSize?) {
        change { state in
            guard state.comingSize != size else { return }
            state.comingSize = size
            state.newSizeWaits = 0
        }
    }

    func finish() {
        change { $0.ended = true }
    }

    func close() {
        change { state in
            state.ended = true
            state.owed = nil
            state.gathering = nil
            state.start = []
            state.dropQueue()
        }
    }

    /// Runs with the terminal locked: it must never wait.
    func receive(_ event: Event, _ bytes: UnsafeBufferPointer<UInt8>, _ size: TerminalGridSize) {
        change { state in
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
        guard let owed, asked, owed == scope || scope == .scrollback else { return }
        guard bytes.isEmpty || !asksAgain(insteadOf: size) else { return }
        // libghostty hands over an empty one when it failed to make it.
        guard !bytes.isEmpty else {
            failed = true
            return
        }
        self.owed = nil
        switch scope {
        case .screen: queue = [.snapshot(scope, scope.reset + bytes, size)]
        case .scrollback:
            gathering = TerminalTap.Gathering(start: start, screens: Array(bytes), size: size)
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
        guard gathering?.isWhole == false else { return }
        if rows.isEmpty {
            gathering?.isWhole = true
        } else {
            gathering?.partsFromNewest.append(Array(rows))
        }
        nextAsk = .now + TerminalTap.gatherPause
    }

    private mutating func gatherAgainWithinLimit() -> Bool {
        guard restarts < TerminalTap.gatherRestartLimit else { return false }
        restarts += 1
        owe(.scrollback)
        return true
    }

    fileprivate mutating func add(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard owed == nil, !ended, !isBehind, !bytes.isEmpty else { return }
        guard queuedOutput + bytes.count <= TerminalTap.queueLimit else {
            if gathering == nil {
                owe(queue.holdsScrollback ? .scrollback : .screen)
            } else if !gatherAgainWithinLimit() {
                dropQueue()
                isBehind = true
            }
            return
        }
        queuedOutput += bytes.count
        if case .output(var last) = queue.last, last.count + bytes.count <= TerminalTap.paceBytes {
            // Out of the queue first, so that the array grows in place.
            queue.removeLast()
            last.append(contentsOf: bytes)
            queue.append(.output(last))
        } else {
            queue.append(.output(Array(bytes)))
        }
    }

    fileprivate mutating func add(_ size: TerminalGridSize) {
        guard !ended else { return }
        guard owed == nil else {
            asked = false
            nextAsk = .now
            return
        }
        if gathering?.isWhole == false, gatherAgainWithinLimit() { return }
        gathering?.isWhole = true
        guard !isBehind else { return }
        if case .resized = queue.last { queue.removeLast() }
        queue.append(.resized(size))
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

nonisolated extension [TerminalTap.Piece] {
    fileprivate var holdsScrollback: Bool {
        contains { if case .snapshot(.scrollback, _, _) = $0 { true } else { false } }
    }
}

nonisolated extension TerminalTap.Piece {
    fileprivate var byteCount: Int {
        switch self {
        case .snapshot(_, let bytes, _), .output(let bytes): bytes.count
        case .resized: 0
        }
    }
}

nonisolated extension TerminalTap.Scope {
    fileprivate var reset: [UInt8] {
        switch self {
        case .scrollback: TerminalReset.whole
        case .screen: TerminalReset.keepingScrollback
        }
    }
}
