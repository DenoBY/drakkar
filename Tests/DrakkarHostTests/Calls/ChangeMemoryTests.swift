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

    private static func key(_ device: String) -> ChangeMemory.Key {
        ChangeMemory.Key(UUID(), of: "backlog.change", from: .device(HostEngine.DeviceID(rawValue: device)))
    }

    @Test func deviceHasItsShareAndTheOldestGivesWay() async {
        let memory = ChangeMemory()
        let window = ChangeMemory.Key(UUID(), of: "git.commit", from: .window)
        let other = Self.key("other")
        for key in [window, other] { _ = await memory.outcome(of: key) { .value("first") } }
        let keys = (0...DeviceRights.mostKeptChanges).map { _ in Self.key("one") }
        for key in keys { _ = await memory.outcome(of: key) { .value("first") } }
        #expect(await memory.count == DeviceRights.mostKeptChanges + 2)
        for key in [window, other, keys[1], keys[DeviceRights.mostKeptChanges]] {
            #expect(Self.text(await memory.outcome(of: key) { .value("again") }) == "first")
        }
        #expect(Self.text(await memory.outcome(of: keys[0]) { .value("again") }) == "again")
    }

    @Test func changesStillRunningGiveNoWay() async {
        let memory = ChangeMemory()
        let gate = Latch()
        let running = (0..<DeviceRights.mostKeptChanges).map { _ in
            Task {
                await memory.outcome(of: Self.key("one")) {
                    await gate.wait()
                    return .value("first")
                }
            }
        }
        #expect(await eventually { await memory.count == DeviceRights.mostKeptChanges })
        guard case .failure(let error)? = await memory.outcome(of: Self.key("one"), run: { .value("more") }) else {
            Issue.record("One more ran")
            return
        }
        #expect(error.data == .refused(.tooMuchAtOnce))
        #expect(Self.text(await memory.outcome(of: Self.key("other")) { .value("other") }) == "other")
        gate.open()
        for change in running { #expect(Self.text(await change.value) == "first") }
        #expect(Self.text(await memory.outcome(of: Self.key("one")) { .value("more") }) == "more")
    }

    @Test func nothingIsKeptOfAForgottenDeviceOrOfAChangeThatDidNotStart() async {
        let memory = ChangeMemory()
        let gate = Latch()
        let (ended, running, other) = (Self.key("one"), Self.key("one"), Self.key("other"))
        for key in [ended, other] { _ = await memory.outcome(of: key) { .value("first") } }
        let change = Task {
            await memory.outcome(of: running) {
                await gate.wait()
                return .value("first")
            }
        }
        #expect(await eventually { await memory.count == 3 })
        await memory.forget(HostEngine.DeviceID(rawValue: "one"))
        #expect(await memory.count == 1)
        gate.open()
        #expect(Self.text(await change.value) == "first")
        #expect(await memory.count == 1)

        let notStarted = await memory.outcome(of: ended, run: { nil })
        #expect(notStarted == nil)
        #expect(await memory.count == 1)
    }

    static func text(_ outcome: CallOutcome?) -> String? {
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
