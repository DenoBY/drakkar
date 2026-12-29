import Foundation
import Synchronization
import Testing

/// Tells whether `condition` comes to hold within `looks` looks, `pause` apart; a look that throws is a no.
///
/// The limit counts looks, not time: in a parallel run other tests hold the main actor for
/// seconds at a time, and a deadline runs out while a test does not get to look at all.
package func eventually(
    looks: Int = 6000,
    every pause: Duration = .milliseconds(5),
    isolation: isolated (any Actor)? = #isolation,
    _ condition: () async throws -> Bool
) async -> Bool {
    for _ in 0..<looks {
        // A cancelled test's sleeps end at once: looking on would only spin.
        guard !Task.isCancelled else { break }
        if (try? await condition()) == true { return true }
        try? await Task.sleep(for: pause)
    }
    return (try? await condition()) == true
}

/// What `read` comes to give within the looks of ``eventually(looks:every:isolation:_:)``, `nil` when it gives
/// nothing.
package func eventuallyRead<Value>(
    looks: Int = 6000,
    every pause: Duration = .milliseconds(5),
    isolation: isolated (any Actor)? = #isolation,
    _ read: () async throws -> Value?
) async -> Value? {
    var found: Value?
    _ = await eventually(looks: looks, every: pause) {
        found = try await read()
        return found != nil
    }
    return found
}

/// The first element of `sequence` that `match` turns into a value, looking for it as
/// ``eventually(looks:every:isolation:_:)`` does; `nil` when none comes within `looks` looks.
package func eventually<S: AsyncSequence & Sendable, T: Sendable>(
    looks: Int = 6000,
    every pause: Duration = .milliseconds(5),
    isolation: isolated (any Actor)? = #isolation,
    first sequence: S,
    _ match: @escaping @Sendable (S.Element) -> T?
) async -> T? where S.Element: Sendable {
    let found = Found<T>()
    let reader = Task {
        for try await element in sequence {
            if let value = match(element) {
                found.value.withLock { $0 = value }
                return
            }
        }
    }
    defer { reader.cancel() }
    _ = await eventually(looks: looks, every: pause) { found.value.withLock { $0 } != nil }
    return found.value.withLock { $0 }
}

/// What a reader of a sequence found, for the looks to see.
private final class Found<T: Sendable>: Sendable {
    let value = Mutex<T?>(nil)
}

/// Fails a test that does not end within `looks` looks, `pause` apart, as `.timeLimit` does by time.
///
/// Each look takes a turn of the main actor after its pause, so a run under load that only
/// delays the test does not fail it. The guard then cancels the test; one that has not ended `grace` later never
/// resumes, and would hold the run forever, so the guard names it on stderr and ends the test process with a failure.
package struct HangGuard: SuiteTrait, TestTrait, TestScoping {
    package var looks: Int
    package var pause: Duration
    package var grace: Duration

    package init(looks: Int = 600, pause: Duration = .milliseconds(200), grace: Duration = .seconds(120)) {
        self.looks = looks
        self.pause = pause
        self.grace = grace
    }

    package var isRecursive: Bool { true }

    package func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        let stuck = StuckTestExit(test: "\(test.id)", grace: grace)
        defer { stuck.disarm() }
        try await withoutActuallyEscaping(function) { body in
            try await withThrowingTaskGroup { group in
                group.addTask { try await body() }
                group.addTask {
                    for _ in 0..<looks {
                        try await Task.sleep(for: pause)
                        await MainActor.run {}
                    }
                    Issue.record("No end within \(looks) looks \(pause) apart: the test hangs")
                    stuck.arm()
                }
                try await group.next()
                group.cancelAll()
            }
        }
    }
}

/// Ends the test process when a test the hang guard cancelled has not ended within its grace.
///
/// It waits on a thread of its own, not a task: a body stuck on the cooperative pool must not keep it from looking.
private final class StuckTestExit: Sendable {
    private let test: String
    private let grace: Duration
    private let ended = Mutex(false)

    init(test: String, grace: Duration) {
        self.test = test
        self.grace = grace
    }

    func arm() {
        let seconds = Double(grace.components.seconds) + Double(grace.components.attoseconds) / 1e18
        Thread.detachNewThread { [self] in
            Thread.sleep(forTimeInterval: seconds)
            guard !ended.withLock({ $0 }) else { return }
            let line = "HangGuard: \(test) did not end within \(grace) of its cancellation; ending the test run.\n"
            FileHandle.standardError.write(Data(line.utf8))
            // Aside: the parent of an exit test holds the lock of the pipe it reads until its child ends.
            Thread.detachNewThread { fflush(nil) }
            Thread.sleep(forTimeInterval: 2)
            _exit(1)
        }
    }

    func disarm() {
        ended.withLock { $0 = true }
    }
}

extension Trait where Self == HangGuard {
    /// Fails a test that hangs, counting looks rather than time (``HangGuard``).
    package static var hangGuard: Self { HangGuard() }
}

#if canImport(Darwin)
    /// Runs `process` to its end and returns what it wrote to a `Pipe` set as its standard output, read
    /// alongside the wait.
    ///
    /// The end is awaited, not waited for in `waitUntilExit()`: a thread held there is one the other tests of a
    /// parallel run lack, the main actor itself for a test on it. Only on macOS: Linux's Foundation has no
    /// `FileHandle.bytes`.
    @discardableResult
    package func runToEnd(_ process: Process, isolation: isolated (any Actor)? = #isolation) async throws -> Data {
        let (ended, ending) = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in ending.finish() }
        try process.run()
        var output = Data()
        if let pipe = process.standardOutput as? Pipe {
            for try await byte in pipe.fileHandleForReading.bytes {
                output.append(byte)
            }
        }
        for await _ in ended {}
        return output
    }
#endif
