import Foundation
import Synchronization
import Testing

/// Tells whether `condition` comes to hold within `looks` looks, `pause` apart.
///
/// The limit counts looks, not time: under a parallel run a deadline runs out while a test does
/// not get to look at all.
func eventually(
    looks: Int = 6000,
    every pause: Duration = .milliseconds(5),
    _ condition: () async -> Bool
) async -> Bool {
    for _ in 0..<looks {
        // A cancelled test's sleeps end at once: looking on would only spin.
        guard !Task.isCancelled else { break }
        if await condition() { return true }
        try? await Task.sleep(for: pause)
    }
    return await condition()
}

/// Fails a test that does not end within `looks` looks, `pause` apart, as `.timeLimit` does by time.
///
/// Each look takes a turn of the main actor after its pause, so a run under load that only
/// delays the test does not fail it. The guard then cancels the test; one that has not ended `grace` later never
/// resumes, and would hold the run forever, so the guard names it on stderr and ends the test process with a failure.
struct HangGuard: SuiteTrait, TestTrait, TestScoping {
    var looks = 300
    var pause = Duration.milliseconds(200)
    var grace = Duration.seconds(120)

    var isRecursive: Bool { true }

    func provideScope(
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
            fflush(nil)
            _exit(1)
        }
    }

    func disarm() {
        ended.withLock { $0 = true }
    }
}

extension Trait where Self == HangGuard {
    /// Fails a test that hangs, counting looks rather than time (``HangGuard``).
    static var hangGuard: Self { HangGuard() }
}
