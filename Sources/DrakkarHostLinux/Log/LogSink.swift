import DrakkarHost
import DrakkarModel

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// Where the log's lines go: stderr, and the log file when there is one.
///
/// stdout is never written: under `proxy --stdio` it carries only the protocol's frames. Every process of the
/// host appends to the same file, which moves aside as a ``RotatingLogFile`` does: past 2 MB, `.1` and `.2` kept.
final class LogSink: Sendable {
    private let file: RotatingLogFile?

    /// Opens the log.
    ///
    /// - Parameters:
    ///   - path: The log file, created 0600; `nil` for stderr alone.
    ///   - limit: The size past which the file moves aside.
    init(file path: String?, limit: Int = RotatingLogFile.rotationBytes) {
        file = path.map { RotatingLogFile(path: $0, limit: limit) }
    }

    /// Why the log file cannot be written, when it cannot.
    var failure: LogFileError? {
        file?.failure
    }

    /// Writes one line to each destination.
    func write(_ line: [UInt8]) {
        // A line is one write to stderr, which other threads' lines do not split: no lock for it.
        POSIX.writeAll(STDERR_FILENO, line)
        if let failure = file?.write(line) {
            POSIX.writeAll(STDERR_FILENO, Array("drakkar-host: log file: \(ErrorText.of(failure))\n".utf8))
        }
    }
}
