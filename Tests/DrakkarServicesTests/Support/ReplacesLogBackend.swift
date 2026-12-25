import DrakkarModel
import Synchronization
import Testing

/// For a test that installs its own log backend, which every test of the process then writes to: such tests run one at
/// a time, and the backend from before comes back after each.
struct ReplacesLogBackend: TestTrait, TestScoping {
    private static let turns = Turns()

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        await Self.turns.take()
        let before = LogBackends.installed
        defer {
            LogBackends.install(before)
            Self.turns.giveBack()
        }
        try await function()
    }

    private final class Turns: Sendable {
        private struct State {
            var isTaken = false
            var waiting: [CheckedContinuation<Void, Never>] = []
        }

        private let state = Mutex(State())

        func take() async {
            await withCheckedContinuation { turn in
                let isMine = state.withLock { state in
                    guard state.isTaken else {
                        state.isTaken = true
                        return true
                    }
                    state.waiting.append(turn)
                    return false
                }
                if isMine { turn.resume() }
            }
        }

        func giveBack() {
            let next = state.withLock { state in
                guard state.waiting.isEmpty else { return state.waiting.removeFirst() as CheckedContinuation? }
                state.isTaken = false
                return nil
            }
            next?.resume()
        }
    }
}

extension Trait where Self == ReplacesLogBackend {
    static var replacesLogBackend: Self { Self() }
}
