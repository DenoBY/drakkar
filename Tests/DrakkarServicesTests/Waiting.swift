import Foundation
import Synchronization
import Testing

/// Tells whether `condition` comes to hold within `looks` looks, `pause` apart; a look that throws is a no.
///
/// The limit counts looks, not time: in a parallel run other tests hold the main actor for
/// seconds at a time, and a deadline runs out while a test does not get to look at all.
nonisolated(nonsending) func eventually(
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

/// The first element of `sequence` that `match` turns into a value, looking for it as ``eventually(looks:every:_:)``
/// does; `nil` when none comes within `looks` looks.
nonisolated(nonsending) func eventually<S: AsyncSequence & Sendable, T: Sendable>(
    looks: Int = 6000,
    every pause: Duration = .milliseconds(5),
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

/// Runs `process` to its end and returns what it wrote to a `Pipe` set as its standard output, read
/// alongside the wait.
///
/// The end is awaited, not waited for in `waitUntilExit()`: a thread held there is one the other tests of a
/// parallel run lack, the main actor itself for a test on it.
@discardableResult
nonisolated(nonsending) func runToEnd(_ process: Process) async throws -> Data {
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

/// Fails a test that does not end within `looks` looks, `pause` apart, as `.timeLimit` does by time.
///
/// Each look takes a turn of the main actor after its pause: in a parallel run under load other
/// tests hold the main actor and the cores for minutes, and a wall-clock limit fails a test that
/// only waited for its turn. A hung test leaves the main actor free, so the looks run out.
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
