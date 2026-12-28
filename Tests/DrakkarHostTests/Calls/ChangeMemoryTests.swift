import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct ChangeMemoryTests {
    @Test func repeatWhileTheChangeRunsWaitsForThatRun() async throws {
        let memory = ChangeMemory()
        let key = ChangeMemory.Key(UUID(), of: "git.commit", from: .window)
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
        #expect(await eventually { await memory.waiting == 1 })
        open.yield()
        #expect(Self.text(await first.value) == "first")
        #expect(Self.text(await repeated.value) == "first")
        #expect(runs.count == 1)
    }

    @Test func outcomeIsForgottenOnlyAfterItsLifetime() async throws {
        let clock = HandClock()
        let memory = ChangeMemory(lifetime: .seconds(600)) { clock.now }
        let key = ChangeMemory.Key(UUID(), of: "git.commit", from: .window)
        _ = await memory.outcome(of: key) { .value("first") }
        clock.advance(by: .seconds(599))
        #expect(Self.text(await memory.outcome(of: key) { .value("second") }) == "first")
        clock.advance(by: .seconds(2))
        #expect(Self.text(await memory.outcome(of: key) { .value("third") }) == "third")
    }

    @Test func runStillGoingIsNotForgottenPastTheLifetime() async throws {
        let clock = HandClock()
        let memory = ChangeMemory(lifetime: .seconds(600)) { clock.now }
        let key = ChangeMemory.Key(UUID(), of: "git.commit", from: .window)
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let first = Task {
            await memory.outcome(of: key) {
                for await _ in gate { break }
                return .value("first")
            }
        }
        #expect(await eventually { await memory.count == 1 })
        clock.advance(by: .seconds(900))
        let repeated = Task { await memory.outcome(of: key) { .value("second") } }
        #expect(await eventually { await memory.waiting == 1 })
        open.yield()
        #expect(Self.text(await first.value) == "first")
        #expect(Self.text(await repeated.value) == "first")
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
