import Synchronization

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// Where the log's lines go: stderr, and the log file when there is one.
///
/// stdout is never written: under `proxy --stdio` it carries only the protocol's frames. Every process of the
/// host appends to the same file; past ``rotationBytes`` it moves to `<file>.1`, replacing the one before.
final class LogSink: Sendable {
    /// The size past which the file moves aside.
    static let rotationBytes = 8 * 1024 * 1024

    private let path: String?
    private let limit: Int
    private let file: Mutex<Int32?>
    /// Why the log file cannot be written, when it cannot.
    let failure: SystemError?

    /// Opens the log.
    ///
    /// - Parameters:
    ///   - path: The log file, created 0600; `nil` for stderr alone.
    ///   - limit: The size past which the file moves aside.
    init(file path: String?, limit: Int = rotationBytes) {
        self.path = path
        self.limit = limit
        guard let path else {
            file = Mutex(nil)
            failure = nil
            return
        }
        var opened: Int32?
        var failure: SystemError?
        do throws(SystemError) {
            let descriptor = try LogFile.open(path)
            opened = descriptor
            if try LogFile.needsRotation(descriptor, path: path, limit: limit) {
                opened = try LogFile.rotate(descriptor, path: path, limit: limit)
            }
        } catch {
            if let opened { close(opened) }
            opened = nil
            failure = error
        }
        file = Mutex(opened)
        self.failure = failure
    }

    deinit {
        if let descriptor = file.withLock({ $0 }) { close(descriptor) }
    }

    /// Writes one line to each destination.
    func write(_ line: [UInt8]) {
        // A line is one write to stderr, which other threads' lines do not split: no lock for it.
        POSIX.writeAll(STDERR_FILENO, line)
        guard let path else { return }
        let failure = file.withLock { (descriptor: inout Int32?) -> SystemError? in
            guard let current = descriptor else { return nil }
            POSIX.writeAll(current, line)
            do throws(SystemError) {
                if try LogFile.needsRotation(current, path: path, limit: limit) {
                    descriptor = try LogFile.rotate(current, path: path, limit: limit)
                }
                return nil
            } catch {
                close(current)
                descriptor = nil
                return error
            }
        }
        if let failure { POSIX.writeAll(STDERR_FILENO, Array("drakkar-host: log file: \(failure)\n".utf8)) }
    }
}

/// The log file's operations, which every process of the host may run on the same file at once.
enum LogFile {
    /// Opens `path` to append, 0600.
    ///
    /// - Throws: `SystemError` for a link, a file that is not a regular one or that another user owns.
    static func open(_ path: String) throws(SystemError) -> Int32 {
        let descriptor = POSIX.openDescriptor(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw SystemError("open", path: path) }
        do {
            try POSIX.requireOwnFile(descriptor, path: path)
        } catch {
            close(descriptor)
            throw error
        }
        return descriptor
    }

    /// Whether the file `descriptor` writes to has grown past `limit` or is no longer the one at `path`.
    static func needsRotation(_ descriptor: Int32, path: String, limit: Int) throws(SystemError) -> Bool {
        var own = stat()
        guard fstat(descriptor, &own) == 0 else { throw SystemError("fstat", path: path) }
        var named = stat()
        guard stat(path, &named) == 0, named.st_ino == own.st_ino, named.st_dev == own.st_dev else { return true }
        return Int(own.st_size) > limit
    }

    /// Moves the file aside, unless another process already did, and opens the file now at `path`.
    ///
    /// - Returns: The new file's descriptor; `descriptor` is closed once it is open, and left open on failure.
    static func rotate(_ descriptor: Int32, path: String, limit: Int) throws(SystemError) -> Int32 {
        // Under the old file's lock only the process whose file is still the one at `path` moves it: another
        // that moved it first left a new file there, which this one opens instead of moving it as well.
        _ = flock(descriptor, LOCK_EX)
        var own = stat()
        var named = stat()
        if fstat(descriptor, &own) == 0, stat(path, &named) == 0, named.st_ino == own.st_ino,
            named.st_dev == own.st_dev, Int(own.st_size) > limit
        {
            _ = rename(path, path + ".1")
        }
        _ = flock(descriptor, LOCK_UN)
        let next = try open(path)
        close(descriptor)
        return next
    }
}
