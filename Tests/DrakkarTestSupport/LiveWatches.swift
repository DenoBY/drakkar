import Foundation
import Synchronization
import Testing

/// FSEvents starts 512 streams a process and refuses the next: a fixture that never ends its watches takes them from the
/// tests after it, which then wait for changes that do not come.
package final class LiveWatches: Sendable {
    private static let moreThanTheTestsAtOnceNeed = 128
    package static let ofProcess = LiveWatches(limit: moreThanTheTestsAtOnceNeed)

    private struct State {
        var next = 0
        var tests: [Int: String] = [:]
        var isTold = false
    }

    private let state = Mutex(State())
    private let limit: Int

    package init(limit: Int) {
        self.limit = limit
    }

    package var count: Int { state.withLock { $0.tests.count } }

    package var countOfCurrentTest: Int {
        let test = Self.currentTest
        return state.withLock { state in state.tests.values.count { $0 == test } }
    }

    package var isEmpty: Bool { state.withLock { $0.tests.isEmpty } }

    package func start() -> @Sendable () -> Void {
        let test = Self.currentTest
        let (id, holders) = state.withLock { state -> (Int, String?) in
            let id = state.next
            state.next += 1
            state.tests[id] = test
            guard state.tests.count > limit, !state.isTold else { return (id, nil) }
            state.isTold = true
            return (id, Self.holders(state.tests.values))
        }
        if let holders { Issue.record("More than \(limit) folder watches run at once:\n\(holders)") }
        return { [self] in state.withLock { _ = $0.tests.removeValue(forKey: id) } }
    }

    private static var currentTest: String { Test.current.map { "\($0.id)" } ?? "no test" }

    private static func holders(_ tests: Dictionary<Int, String>.Values) -> String {
        Dictionary(tests.map { ($0, 1) }, uniquingKeysWith: +)
            .sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            .map { "\($0.value) \($0.key)" }
            .joined(separator: "\n")
    }
}
