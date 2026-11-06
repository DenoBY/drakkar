import Testing

/// Tells whether `condition` comes to hold within `looks` looks, `pause` apart; a look that throws is a no.
///
/// The limit counts looks, not time: in a parallel run other tests hold the main actor for
/// seconds at a time, and a deadline runs out while a test does not get to look at all.
func eventually(
    looks: Int = 6000,
    every pause: Duration = .milliseconds(5),
    _ condition: () async throws -> Bool
) async -> Bool {
    for _ in 0..<looks {
        if (try? await condition()) == true { return true }
        try? await Task.sleep(for: pause)
    }
    return (try? await condition()) == true
}

/// Fails a test that does not end within `looks` looks, `pause` apart, as `.timeLimit` does by time.
///
/// Each look takes a turn of the main actor after its pause: in a parallel run under load other
/// tests hold the main actor and the cores for minutes, and a wall-clock limit fails a test that
/// only waited for its turn. A hung test leaves the main actor free, so the looks run out.
struct HangGuard: SuiteTrait, TestTrait, TestScoping {
    var looks = 600
    var pause = Duration.milliseconds(200)

    var isRecursive: Bool { true }

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        try await withoutActuallyEscaping(function) { body in
            try await withThrowingTaskGroup { group in
                group.addTask { try await body() }
                group.addTask {
                    for _ in 0..<looks {
                        try await Task.sleep(for: pause)
                        await MainActor.run {}
                    }
                    Issue.record("No end within \(looks) looks \(pause) apart: the test hangs")
                }
                try await group.next()
                group.cancelAll()
            }
        }
    }
}

extension Trait where Self == HangGuard {
    /// Fails a test that hangs, counting looks rather than time (``HangGuard``).
    static var hangGuard: Self { HangGuard() }
}
