import DrakkarModel
import Synchronization

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// A log file that several processes append to: the app and its helpers on a Mac, every process of a host on a server.
///
/// It is created 0600 and only as a regular file of this user's, never through a link. Past ``limit`` bytes it moves
/// to `<file>.1`, `<file>.1` to `<file>.2` and so on up to `<file>.<kept>`, and the oldest goes.
package final class RotatingLogFile: Sendable {
    /// The size past which the file moves aside.
    package static let rotationBytes = 2 * 1024 * 1024
    /// The files kept besides the one written: `.1` and `.2`.
    package static let keptFiles = 2

    package let path: String
    private let limit: Int
    private let kept: Int
    private let descriptor: Mutex<Int32?>
    /// Why the file cannot be written, once it could not.
    private let lastFailure = Mutex<LogFileError?>(nil)

    /// Opens the file, moving it aside first when it is already past `limit`.
    ///
    /// - Parameters:
    ///   - path: The file.
    ///   - limit: The size past which it moves aside.
    ///   - kept: The files kept aside, at least 1.
    package init(path: String, limit: Int = rotationBytes, kept: Int = keptFiles) {
        self.path = path
        self.limit = limit
        self.kept = max(1, kept)
        var opened: Int32?
        var failure: LogFileError?
        do throws(LogFileError) {
            let file = try LogFileOps.open(path)
            opened = file
            if try LogFileOps.needsRotation(file, path: path, limit: limit) {
                opened = try LogFileOps.rotate(file, path: path, limit: limit, kept: self.kept)
            }
        } catch {
            if let opened { close(opened) }
            opened = nil
            failure = error
        }
        descriptor = Mutex(opened)
        lastFailure.withLock { $0 = failure }
    }

    deinit {
        if let file = descriptor.withLock({ $0 }) { close(file) }
    }

    /// Why the file cannot be written; `nil` while it can.
    package var failure: LogFileError? {
        lastFailure.withLock { $0 }
    }

    /// Appends one line, a whole one in one write, and moves the file aside once it passed the limit.
    ///
    /// - Returns: Why the file cannot be written from now on, the first time it cannot; `nil` otherwise.
    @discardableResult
    package func write(_ line: [UInt8]) -> LogFileError? {
        let failure = descriptor.withLock { (descriptor: inout Int32?) -> LogFileError? in
            guard let current = descriptor else { return nil }
            LogFileOps.writeAll(current, line)
            do throws(LogFileError) {
                if try LogFileOps.needsRotation(current, path: path, limit: limit) {
                    descriptor = try LogFileOps.rotate(current, path: path, limit: limit, kept: kept)
                }
                return nil
            } catch {
                close(current)
                descriptor = nil
                return error
            }
        }
        if let failure { lastFailure.withLock { $0 = failure } }
        return failure
    }
}

/// Why a log file cannot be written: the call that failed, the file and `errno`, or what was wrong with the file.
package struct LogFileError: Error, Hashable, Sendable, UserFacingError, CustomStringConvertible {
    package var call: String
    package var path: String
    package var reason: String

    /// The failure of `call` on `path` with the current `errno`.
    init(_ call: String, path: String) {
        self.init(call, path: path, reason: String(cString: strerror(errno)))
    }

    init(_ call: String, path: String, reason: String) {
        self.call = call
        self.path = path
        self.reason = reason
    }

    package var description: String {
        "\(call) \(path): \(reason)"
    }
}

/// The log file's operations, which several processes may run on the same file at once.
enum LogFileOps {
    /// Opens `path` to append, 0600.
    ///
    /// - Throws: `LogFileError` for a link, a file that is not a regular one or that another user owns.
    static func open(_ path: String) throws(LogFileError) -> Int32 {
        let file = openFile(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard file >= 0 else { throw LogFileError("open", path: path) }
        var status = stat()
        guard fstat(file, &status) == 0 else {
            let error = LogFileError("fstat", path: path)
            close(file)
            throw error
        }
        guard status.st_mode & S_IFMT == S_IFREG, status.st_uid == geteuid() else {
            close(file)
            throw LogFileError("open", path: path, reason: "not a file of this user's")
        }
        if status.st_mode & 0o777 != 0o600, fchmod(file, 0o600) != 0 {
            let error = LogFileError("fchmod", path: path)
            close(file)
            throw error
        }
        return file
    }

    /// Whether the file `descriptor` writes to has grown past `limit` or is no longer the one at `path`.
    static func needsRotation(_ descriptor: Int32, path: String, limit: Int) throws(LogFileError) -> Bool {
        var own = stat()
        guard fstat(descriptor, &own) == 0 else { throw LogFileError("fstat", path: path) }
        var named = stat()
        guard stat(path, &named) == 0, named.st_ino == own.st_ino, named.st_dev == own.st_dev else { return true }
        return Int(own.st_size) > limit
    }

    /// Moves the files aside, unless another process already did, and opens the file now at `path`.
    ///
    /// - Returns: The new file's descriptor; `descriptor` is closed once it is open, and left open on failure.
    static func rotate(_ descriptor: Int32, path: String, limit: Int, kept: Int) throws(LogFileError) -> Int32 {
        // Under the old file's lock only the process whose file is still the one at `path` moves it: another
        // that moved it first left a new file there, which this one opens instead of moving it as well.
        _ = flock(descriptor, LOCK_EX)
        var own = stat()
        var named = stat()
        if fstat(descriptor, &own) == 0, stat(path, &named) == 0, named.st_ino == own.st_ino,
            named.st_dev == own.st_dev, Int(own.st_size) > limit
        {
            for index in stride(from: kept - 1, through: 1, by: -1) {
                _ = rename("\(path).\(index)", "\(path).\(index + 1)")
            }
            _ = rename(path, path + ".1")
        }
        _ = flock(descriptor, LOCK_UN)
        let next = try open(path)
        close(descriptor)
        return next
    }

    /// Writes all of `bytes`, retrying short writes and interruptions.
    static func writeAll(_ descriptor: Int32, _ bytes: [UInt8]) {
        bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, base + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return
                }
                offset += written
            }
        }
    }

    /// libc's `open`, which ``open(_:)`` hides.
    private static func openFile(_ path: String, _ flags: Int32, _ mode: mode_t) -> Int32 {
        #if canImport(Darwin)
            Darwin.open(path, flags, mode)
        #elseif canImport(Glibc)
            Glibc.open(path, flags, mode)
        #else
            Musl.open(path, flags, mode)
        #endif
    }
}
