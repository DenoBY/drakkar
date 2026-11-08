import Synchronization

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// Where the log's lines go: stderr, and the log file when there is one.
///
/// stdout is never written: under `proxy --stdio` it carries only the protocol's frames.
final class LogSink: Sendable {
    /// The size past which the file is moved aside to `<file>.1` when a process opens it.
    static let rotationBytes = 8 * 1024 * 1024

    private let file = Mutex<Int32?>(nil)

    /// Opens the log.
    ///
    /// - Parameter path: The log file, created 0600; `nil`, or a file that cannot be opened, leaves stderr alone.
    init(file path: String?) {
        guard let path else { return }
        var status = stat()
        if stat(path, &status) == 0, Int(status.st_size) > Self.rotationBytes {
            _ = rename(path, path + ".1")
        }
        let descriptor = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        if descriptor >= 0 { file.withLock { $0 = descriptor } }
    }

    deinit {
        if let descriptor = file.withLock({ $0 }) { close(descriptor) }
    }

    /// Writes one line to each destination.
    func write(_ line: [UInt8]) {
        file.withLock { descriptor in
            POSIX.writeAll(STDERR_FILENO, line)
            if let descriptor { POSIX.writeAll(descriptor, line) }
        }
    }
}
