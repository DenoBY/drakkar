import Foundation

/// Starts the tests' programs one at a time.
///
/// On Linux Foundation's `Process` closes in its child the descriptors it found open before `posix_spawn`, so a
/// pipe or socket another thread made meanwhile for a program of its own goes to this child too, and to what that
/// child starts. Foundation tells a program ended, and its pipes reach their end, only once every holder let go: a
/// short program whose pipe went to a git hook that waits, or to a proxy that runs for the whole test, never ends.
/// Each start makes its descriptors in its turn, and the ends this process keeps are close-on-exec before the next.
package enum ProcessStarts {
    private static let turn = NSLock()

    /// Runs `process` in the start's turn.
    ///
    /// - Parameters:
    ///   - process: The program, all but its stdio set up.
    ///   - prepare: Makes the program's stdio and sets it on `process`; returns what the caller keeps, and the ends of
    ///     it this process keeps, which no later program may get.
    /// - Returns: What `prepare` returned.
    /// - Throws: What `prepare` or `run()` throws.
    package static func run<Kept>(
        _ process: Process,
        prepare: () throws -> (Kept, [FileHandle])
    ) throws -> Kept {
        turn.lock()
        defer { turn.unlock() }
        let (kept, ends) = try prepare()
        try process.run()
        for end in ends {
            let descriptor = end.fileDescriptor
            _ = fcntl(descriptor, F_SETFD, fcntl(descriptor, F_GETFD) | FD_CLOEXEC)
        }
        return kept
    }
}
