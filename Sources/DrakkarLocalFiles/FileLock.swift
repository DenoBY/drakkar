#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The lock of a small file that several writers read, change and write back: the app and the host of this Mac, a
/// background program.
package enum FileLock {
    private static let attempts = 100
    private static let pause: Duration = .milliseconds(10)

    /// Runs `body` holding the exclusive lock of `file`, the lock file `<file>.lock` next to it.
    ///
    /// The lock is waited for without blocking a thread. One that can't be opened, or is not free within a second,
    /// as when its holder is stopped, leaves `body` to run without it: the change matters more than the race.
    package static func holding<Value, Failure: Error>(
        _ file: URL,
        _ body: () throws(Failure) -> Value
    ) async throws(Failure) -> Value {
        guard let descriptor = await take(file) else { return try body() }
        defer {
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
        return try body()
    }

    private static func take(_ file: URL) async -> Int32? {
        let path = file.path(percentEncoded: false) + ".lock"
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return nil }
        for _ in 0..<attempts {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return descriptor }
            try? await Task.sleep(for: pause)
        }
        close(descriptor)
        return nil
    }
}
