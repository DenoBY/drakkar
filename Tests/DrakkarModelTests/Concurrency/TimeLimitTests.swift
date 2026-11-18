import DrakkarModel
import DrakkarTestSupport
import Synchronization
import Testing

/// Records whether a piece of work saw its cancellation.
private final class Cancelled: Sendable {
    private let seen = Mutex(false)

    var isSet: Bool { seen.withLock { $0 } }

    func set() { seen.withLock { $0 = true } }
}

/// Raced the way `connection_call` and `connection_list` race their servers, from an actor of its own.
private actor Racer {
    func race(_ index: Int) async -> Int? {
        await TimeLimit.run(within: index.isMultiple(of: 2) ? .seconds(30) : .microseconds(1)) {
            if index.isMultiple(of: 2) { return index }
            try? await Task.sleep(for: .seconds(30))
            return index
        }
    }
}

@Suite("Work raced against a time limit", .hangGuard)
struct TimeLimitTests {
    @Test("Work that ends first gives its result")
    func workWins() async {
        #expect(await TimeLimit.run(within: .seconds(30)) { 42 } == 42)
    }

    @Test("Time that runs out first gives nil, and the work is cancelled")
    func timerWins() async {
        let cancelled = Cancelled()
        let result = await TimeLimit.run(within: .milliseconds(10)) {
            // Only cancellation ends this sleep early.
            try? await Task.sleep(for: .seconds(600))
            if Task.isCancelled { cancelled.set() }
            return 1
        }
        #expect(result == nil)
        #expect(await eventually { cancelled.isSet })
    }

    @Test("A cancelled caller cancels the work and goes on without waiting for the time limit")
    func callerCancelled() async {
        let cancelled = Cancelled()
        let caller = Task {
            await TimeLimit.run(within: .seconds(600)) {
                try? await Task.sleep(for: .seconds(600))
                if Task.isCancelled { cancelled.set() }
                return 1
            }
        }
        caller.cancel()
        #expect(await caller.value == nil)
        #expect(await eventually { cancelled.isSet })
    }

    @Test("A caller cancelled before the race starts gets nil")
    func cancelledBefore() async {
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await TimeLimit.run(within: .seconds(600)) {
                try? await Task.sleep(for: .seconds(600))
                return 1
            }
        }
        #expect(await caller.value == nil)
    }

    @Test("Thousands of races at once from several actors each give one answer of their own")
    func manyAtOnce() async {
        let racers = (0..<8).map { _ in Racer() }
        let all = await withTaskGroup(of: (Int, Int?).self) { group in
            for index in 0..<4000 {
                let racer = racers[index % racers.count]
                group.addTask { (index, await racer.race(index)) }
            }
            var answers: [Int: Int?] = [:]
            for await (index, answer) in group { answers[index] = answer }
            return answers
        }
        #expect(all.count == 4000)
        #expect(all.allSatisfy { index, answer in answer == (index.isMultiple(of: 2) ? index : nil) })
    }
}
