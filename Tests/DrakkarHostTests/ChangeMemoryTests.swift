import DrakkarProtocol
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct ChangeMemoryTests {
    @Test func repeatWhileTheChangeRunsWaitsForThatRun() async throws {
        let memory = ChangeMemory()
        let key = UUID()
        let runs = Runs()
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let first = Task {
            await memory.outcome(of: key) {
                runs.add()
                for await _ in gate { break }
                return .value("first")
            }
        }
        #expect(await eventually { runs.count == 1 })
        let repeated = Task {
            await memory.outcome(of: key) {
                runs.add()
                return .value("second")
            }
        }
        try await Task.sleep(for: .milliseconds(50))
        open.yield()
        #expect(Self.text(await first.value) == "first")
        #expect(Self.text(await repeated.value) == "first")
        #expect(runs.count == 1)
    }

    @Test func outcomeIsForgottenOnlyAfterItsLifetime() async throws {
        let memory = ChangeMemory(lifetime: .milliseconds(100))
        let key = UUID()
        _ = await memory.outcome(of: key) { .value("first") }
        #expect(Self.text(await memory.outcome(of: key) { .value("second") }) == "first")
        try await Task.sleep(for: .milliseconds(150))
        #expect(Self.text(await memory.outcome(of: key) { .value("third") }) == "third")
    }

    static func text(_ outcome: CallOutcome) -> String? {
        guard case .value(let value) = outcome else { return nil }
        return value as? String
    }
}

/// How many times a change ran.
private final class Runs: Sendable {
    private let value = Mutex(0)

    var count: Int { value.withLock { $0 } }

    func add() {
        value.withLock { $0 += 1 }
    }
}
