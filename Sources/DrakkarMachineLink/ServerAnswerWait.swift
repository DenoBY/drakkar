import DrakkarRemote
import DrakkarState
import Foundation
import Observation

/// Whether a server's host answers, for a screen that asks it something.
enum ServerAnswer: Equatable {
    /// It answers: what it told of itself.
    case reached(ServerReach)
    /// Not yet: its link is still connecting, installing its host, or not started.
    case connecting
    /// Attempts failed and go on only at their longest pause, or wait for the user: why, in a sentence.
    case unreachable(String)
}

/// Waits for a server's host to answer, for a screen that needs it to: tells meanwhile whether it is still being
/// connected or out of reach, and again on each change.
///
/// It observes what it reads (the machine store's reach, the machine list's health) rather than asking again on a
/// timer; each screen keeps its own, as a new ``follow(_:afterChange:_:)`` ends the last.
@MainActor
final class ServerAnswerWait {
    /// Reads the server's answer now; what it reads of `@Observable` stores is what a change is watched on.
    private let read: (String) -> ServerAnswer
    /// The server followed and who is told its answers; `nil` once it answered, or after ``cancel()``.
    private var following: (name: String, answer: (ServerAnswer) -> Void)?
    /// Counts the follows, so a change seen for an earlier one does nothing.
    private var generation = 0

    init(read: @escaping (String) -> ServerAnswer) {
        self.read = read
    }

    /// Reads the answers of the servers of `store`, with the failures `machines` keeps of their links.
    convenience init(store: MachineStore, machines: ServerMachines?) {
        self.init { [weak store, weak machines] name in
            if let reach = store?.reached[name] { return .reached(reach) }
            // Read for its observation: the health changes with each status of the link.
            _ = machines?.model.servers
            return machines?.connectionFailure(of: name).map(ServerAnswer.unreachable) ?? .connecting
        }
    }

    /// Calls `answer` with the answer of the server named `name` now, then again after each change, until it answers,
    /// ``cancel()`` or the next follow.
    ///
    /// - Parameters:
    ///   - name: The server's name.
    ///   - afterChange: Whether the answer now is skipped: a call that went unanswered waits for the reach to change,
    ///     not for the reach it already had.
    ///   - answer: Told each answer; the last is `.reached`.
    func follow(_ name: String, afterChange: Bool = false, _ answer: @escaping (ServerAnswer) -> Void) {
        generation += 1
        following = (name, answer)
        step(generation, telling: !afterChange)
    }

    /// Ends the follow under way: no answer is told any more.
    func cancel() {
        generation += 1
        following = nil
    }

    private func step(_ mine: Int, telling: Bool) {
        guard let following, generation == mine else { return }
        let now = withObservationTracking {
            read(following.name)
        } onChange: { [weak self] in
            Task { @MainActor in self?.step(mine, telling: true) }
        }
        guard telling else { return }
        // Answered: what changes later is not this follow's.
        if case .reached = now { cancel() }
        following.answer(now)
    }
}

extension ServerMachines {
    /// Why the server named `name` does not answer once its attempts failed or wait for the user; `nil` while it
    /// answers, or is still being connected.
    func connectionFailure(of name: String) -> String? {
        switch statuses[name] {
        case .offline(let since)?: "No connection since \(MachineTime.words(since))."
        case .needsAttention(let problem)?:
            Self.sentence(MachineState.words(of: problem))
        case .stopped?, .connecting?, .reconnecting?, .online?, .updating?, nil: nil
        }
    }

    /// `words` ending with a full stop.
    private static func sentence(_ words: String) -> String {
        words.hasSuffix(".") ? words : words + "."
    }
}
