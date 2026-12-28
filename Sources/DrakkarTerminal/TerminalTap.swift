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
        /// The terminal has a new size. One that grew fills up from its scrollback: a reader without the same one takes
        /// a new snapshot.
        case resized(TerminalGridSize)
    }

    package static let queueLimit = 1 << 20
    /// The most output handed out per ``paceInterval``: a reader that swallows a flood as fast as it comes would slow
    /// the terminal itself down.
    package static let paceBytes = 256 << 10
    package static let paceInterval = Duration.milliseconds(8)

    fileprivate struct State {
        var queue: [Piece] = []
        var queuedOutput = 0
        var owed: Scope?
        var asked = false
        var failed = false
        var ended = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var pace = TerminalTapPace()

        var isIdle: Bool {
            guard !ended, !failed else { return false }
            return owed == nil ? queue.isEmpty : asked
        }

        mutating func owe(_ scope: Scope) {
            owed = scope
            asked = false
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
        case ask(Scope)
        case pause(until: ContinuousClock.Instant)
        case wait
        case end(failed: Bool)
    }

    enum Event {
        case snapshot(Scope)
        case output
        case resized
    }

    private static let log = DrakkarLog(.terminal)
    private let state: Mutex<State>
    private let askSnapshot: @MainActor @Sendable (TerminalTap, Scope) -> Bool

    init(from scope: Scope, askSnapshot: @escaping @MainActor @Sendable (TerminalTap, Scope) -> Bool) {
        var initial = State()
        initial.owed = scope
        state = Mutex(initial)
        self.askSnapshot = askSnapshot
    }

    // MARK: - Reader

    /// One task reads at a time.
    ///
    /// - Returns: `nil` once the terminal or its program is gone and all it wrote was taken, after
    ///   ``TerminalView/closeTap(_:)``, or when the task is cancelled.
    package func next() async -> Piece? {
        while !Task.isCancelled {
            switch state.withLock({ Self.step(&$0, at: .now) }) {
            case .take(let piece): return piece
            case .ask(let scope): if await !askSnapshot(self, scope) { return nil }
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
            state.owe(state.queue.holdsScrollback || state.owed == .scrollback ? .scrollback : scope)
        }
    }

    private static func step(_ state: inout State, at now: ContinuousClock.Instant) -> Step {
        if state.isIdle { return .wait }
        if let scope = state.owed {
            guard !state.failed, !state.asked else { return .end(failed: state.failed) }
            state.asked = true
            return .ask(scope)
        }
        guard let piece = state.queue.first else { return .end(failed: false) }
        if let pause = state.pace.take(piece.byteCount, at: now) { return .pause(until: pause) }
        state.queue.removeFirst()
        if case .output(let bytes) = piece { state.queuedOutput -= bytes.count }
        return .take(piece)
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

    func finish() {
        change { $0.ended = true }
    }

    /// Runs with the terminal locked: it must never wait.
    func receive(_ event: Event, _ bytes: UnsafeBufferPointer<UInt8>, _ size: TerminalGridSize) {
        change { state in
            switch event {
            case .snapshot(let scope): state.add(scope, bytes, size)
            case .output: state.add(bytes)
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
        guard let owed, owed == scope || scope == .scrollback else { return }
        // libghostty hands over an empty one when it failed to make it.
        guard !bytes.isEmpty else {
            failed = true
            return
        }
        self.owed = nil
        queue = [.snapshot(scope, scope.reset + bytes, size)]
    }

    fileprivate mutating func add(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard owed == nil, !ended, !bytes.isEmpty else { return }
        guard queuedOutput + bytes.count <= TerminalTap.queueLimit else {
            owe(queue.holdsScrollback ? .scrollback : .screen)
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
        guard owed == nil, !ended else { return }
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
    /// What brings a reader's terminal to the state a snapshot starts from.
    ///
    /// The one before a snapshot of the screen keeps the scrollback. It names every mode a program may have left on,
    /// the Kitty keyboard flags of both screens, the style and the link: DECSTR alone leaves them.
    fileprivate var reset: [UInt8] {
        switch self {
        case .scrollback: Array("\u{1B}c".utf8)
        case .screen:
            Array(
                [
                    "\u{18}", "\u{1B}[0m", "\u{1B}[=0;1u", "\u{1B}[?1049l", "\u{1B}[!p", "\u{1B}[0m",
                    "\u{1B}]8;;\u{1B}\\", "\u{1B}[=0;1u", "\u{1B}[>4;0m",
                    "\u{1B}[?1000;1002;1003;1004;1006;2004;2026;2031;2048;1l", "\u{1B}[4l", "\u{1B}[?7;25h",
                    "\u{1B}[r", "\u{1B}[H", "\u{1B}[2J",
                ].joined().utf8
            )
        }
    }
}
