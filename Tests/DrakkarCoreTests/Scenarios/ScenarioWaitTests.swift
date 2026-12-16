#if DEBUG
import DrakkarCore
import Foundation
import Synchronization
import Testing

/// Counts the tries of a check.
private final class Tries: Sendable {
    private let count = Mutex(0)

    func next() -> Int {
        count.withLock { value in
            value += 1
            return value
        }
    }

    var total: Int { count.withLock { $0 } }
}

@Test("A condition that holds at once passes on the first try")
func passesAtOnce() async {
    let tries = Tries()
    let failure = await ScenarioWait.until(within: .seconds(5)) { _ = tries.next() }
    #expect(failure == nil)
    #expect(tries.total == 1)
}

@Test("A condition that comes to hold passes once it does")
func passesLater() async {
    let tries = Tries()
    let failure = await ScenarioWait.until(within: .seconds(600), every: .milliseconds(1)) {
        let attempt = tries.next()
        try ScenarioCheckFailure.require(attempt >= 3, "the third try", got: "try \(attempt)")
    }
    #expect(failure == nil)
    #expect(tries.total == 3)
}

@Test("A condition that never holds returns the failure of its last try, after the deadline")
func failsWithLastError() async {
    let tries = Tries()
    let clock = ContinuousClock()
    let started = clock.now
    let failure = await ScenarioWait.until(within: .milliseconds(50), every: .milliseconds(10)) {
        let attempt = tries.next()
        throw ScenarioCheckFailure(expected: "a window", actual: "try \(attempt)")
    }
    let last = try? #require(failure as? ScenarioCheckFailure)
    #expect(last?.actual == "try \(tries.total)")
    #expect(tries.total >= 2)
    #expect(clock.now - started >= .milliseconds(50))
}

@Test("Checks say what was expected and what was found")
func checkMessages() {
    #expect(throws: ScenarioCheckFailure(expected: "a project window", actual: "no window")) {
        try ScenarioCheckFailure.require(false, "a project window", got: "no window")
    }
    #expect(throws: Never.self) { try ScenarioCheckFailure.require(true, "anything", got: "nothing") }
    let failure = ScenarioCheckFailure(expected: "the panes of the tab to be 2", actual: "1")
    #expect(failure.description == "expected the panes of the tab to be 2, got 1")
    #expect(throws: ScenarioCheckFailure(expected: "the branch to be main", actual: "develop")) {
        try ScenarioCheckFailure.requireEqual("develop", "main", "the branch")
    }
}
#endif
