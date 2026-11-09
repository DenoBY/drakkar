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
/// delays the test does not fail it.
struct HangGuard: SuiteTrait, TestTrait, TestScoping {
    var looks = 300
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
