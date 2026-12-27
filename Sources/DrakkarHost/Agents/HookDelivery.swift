import DrakkarModel
import Synchronization

/// An answer to a waiting hook that counts only once it is written to the agent.
protocol SettledAnswer: Sendable {
    func settled(_ isWritten: Bool)
}

extension WorkspaceReportsAnswer: SettledAnswer {
    func settled(_ isWritten: Bool) { settle(isWritten) }
}

extension HookAnswer: SettledAnswer {
    func settled(_ isWritten: Bool) { settle?(isWritten) }
}

/// The one answer of a waiting hook, from the engine that gives it to the caller that takes it: an answer given once the
/// caller is gone is settled as never written.
final class HookDelivery<Answer: SettledAnswer>: Sendable {
    private enum Phase {
        case open
        case taking(CheckedContinuation<Answer?, Never>)
        case given(Answer?)
        case closed
    }

    private let phase = Mutex(Phase.open)
    private let dropped = Mutex(false)
    private let onDrop: @Sendable () -> Void

    /// - Parameter onDrop: Called once the caller is gone before an answer.
    init(onDrop: @escaping @Sendable () -> Void) {
        self.onDrop = onDrop
    }

    /// True once the caller is gone.
    var isDropped: Bool { dropped.withLock { $0 } }

    func give(_ make: (_ settle: @escaping @Sendable (Bool) -> Void) -> Answer) async -> Bool {
        let (settled, settle) = AsyncStream.makeStream(of: Bool.self)
        let answer = make { isWritten in
            settle.yield(isWritten)
            settle.finish()
        }
        give(answer)
        return await settled.first { _ in true } ?? false
    }

    /// Gives the answer, once; one that nobody takes any more is settled as never written.
    func give(_ answer: Answer?) {
        let (taker, lost): (CheckedContinuation<Answer?, Never>?, Answer?) =
            phase.withLock { phase in
                switch phase {
                case .open:
                    phase = .given(answer)
                    return (nil, nil)
                case .taking(let taker):
                    phase = .closed
                    return (taker, nil)
                case .given, .closed:
                    return (nil, answer)
                }
            }
        taker?.resume(returning: answer)
        lost?.settled(false)
    }

    /// Waits for the answer; cancelled, gives up on it.
    func take() async -> Answer? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (taker: CheckedContinuation<Answer?, Never>) in
                let given: Answer?? = phase.withLock { phase in
                    switch phase {
                    case .open:
                        phase = .taking(taker)
                        return .none
                    case .given(let answer):
                        phase = .closed
                        return .some(answer)
                    case .taking, .closed:
                        return .some(nil)
                    }
                }
                if let given { taker.resume(returning: given) }
            }
        } onCancel: {
            drop()
        }
    }

    /// The caller is gone: its wait ends, and an answer given meanwhile is settled as never written.
    private func drop() {
        let (taker, lost): (CheckedContinuation<Answer?, Never>?, Answer?) =
            phase.withLock { phase in
                defer { phase = .closed }
                switch phase {
                case .taking(let taker): return (taker, nil)
                case .given(let answer): return (nil, answer)
                case .open, .closed: return (nil, nil)
                }
            }
        dropped.withLock { $0 = true }
        taker?.resume(returning: nil)
        lost?.settled(false)
        onDrop()
    }
}
