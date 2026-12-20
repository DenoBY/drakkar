import DrakkarModel

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// libc read, for code where a `read()` of its own hides it.
private func readDescriptor(_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int {
    read(descriptor, buffer, count)
}

/// Small helpers over libc.
package enum POSIX {
    /// Writes all of `bytes` to `descriptor`, retrying short writes and interruptions.
    ///
    /// - Returns: Whether everything was written.
    @discardableResult
    package static func writeAll(_ descriptor: Int32, _ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return true }
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, base + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += written
            }
            return true
        }
    }

    /// What one read of a descriptor gave.
    enum Read: Sendable {
        case bytes([UInt8])
        /// Nothing came within the wait.
        case idle
        /// The other end closed, or the read failed.
        case closed
    }

    /// The most bytes one read takes.
    static let readSize = 64 * 1024

    /// Reads what is there, blocking for at most `wait`: a reader that must stop can look between reads.
    static func readAvailable(_ descriptor: Int32, waitingAtMost wait: Duration) -> Read {
        var watched = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        let (seconds, attoseconds) = wait.components
        let milliseconds = Int32(clamping: seconds * 1000 + attoseconds / 1_000_000_000_000_000)
        while true {
            let ready = poll(&watched, 1, milliseconds)
            if ready == 0 { return .idle }
            if ready > 0 { break }
            guard errno == EINTR else { return .closed }
        }
        var buffer = [UInt8](repeating: 0, count: readSize)
        while true {
            let count = buffer.withUnsafeMutableBytes { readDescriptor(descriptor, $0.baseAddress, $0.count) }
            if count > 0 { return .bytes(Array(buffer.prefix(count))) }
            guard count < 0, errno == EINTR else { return .closed }
        }
    }

    /// Closes `descriptor`, for code where a `close()` of its own hides libc's.
    static func closeDescriptor(_ descriptor: Int32) {
        close(descriptor)
    }

    /// Opens `path`, for code where an `open()` of its own hides libc's.
    static func openDescriptor(_ path: String, _ flags: Int32, _ mode: mode_t) -> Int32 {
        open(path, flags, mode)
    }

    /// Checks that `descriptor` is a regular file of this user's and makes it 0600.
    ///
    /// - Throws: `SystemError` for another kind of file or another user's.
    static func requireOwnFile(_ descriptor: Int32, path: String) throws(SystemError) {
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw SystemError("fstat", path: path) }
        guard status.st_mode & S_IFMT == S_IFREG else { throw SystemError("open", path: path, reason: "not a file") }
        guard status.st_uid == geteuid() else {
            throw SystemError("open", path: path, reason: "owned by uid \(status.st_uid)")
        }
        if status.st_mode & 0o777 != 0o600, fchmod(descriptor, 0o600) != 0 {
            throw SystemError("fchmod", path: path)
        }
    }

    /// The target of a symbolic link, such as `/proc/<pid>/exe`.
    ///
    /// - Returns: The target, `nil` when `path` cannot be read as a link.
    package static func readLink(_ path: String) -> String? {
        let linuxPathMax = 4096
        var buffer = [CChar](repeating: 0, count: linuxPathMax + 1)
        let count = readlink(path, &buffer, buffer.count - 1)
        guard count > 0 else { return nil }
        return String(validating: buffer[..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Whether the process `pid` runs: one that ended and that its parent has not reaped yet does not.
    static func isRunning(_ pid: Int32) -> Bool {
        guard let bytes = try? readAll("/proc/\(pid)/stat") else { return false }
        // `<pid> (<name>) <state> …`, where the name may hold spaces and parentheses.
        guard let close = bytes.lastIndex(of: UInt8(ascii: ")")), close + 2 < bytes.count else { return false }
        let state = bytes[close + 2]
        return state != UInt8(ascii: "Z") && state != UInt8(ascii: "X")
    }

    /// The names in a folder, without `.` and `..`.
    ///
    /// - Returns: The names, empty when the folder cannot be read.
    static func names(in folder: String) -> [String] {
        guard let directory = opendir(folder) else { return [] }
        defer { closedir(directory) }
        var names: [String] = []
        while let entry = readdir(directory) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
                String(validating: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            guard let name, name != ".", name != ".." else { continue }
            names.append(name)
        }
        return names
    }

    /// Removes a folder and what it holds, following no link.
    ///
    /// - Returns: Whether it is gone.
    static func removeTree(_ path: String) -> Bool {
        for name in names(in: path) {
            let entry = path + "/" + name
            var status = stat()
            guard lstat(entry, &status) == 0 else { return false }
            if status.st_mode & S_IFMT == S_IFDIR {
                guard removeTree(entry) else { return false }
            } else if unlink(entry) != 0 {
                return false
            }
        }
        return rmdir(path) == 0
    }

    /// Reads a whole small file.
    ///
    /// - Parameter path: The file.
    /// - Returns: Its bytes.
    /// - Throws: `SystemError` when the file cannot be opened or read.
    static func readAll(_ path: String) throws(SystemError) -> [UInt8] {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw SystemError("open", path: path) }
        defer { close(descriptor) }
        return try readAll(descriptor, path: path)
    }

    /// Reads what is left of an open file.
    ///
    /// - Parameters:
    ///   - descriptor: The file, which stays open.
    ///   - path: Its path, for the error.
    /// - Returns: Its bytes.
    /// - Throws: `SystemError` when the file cannot be read.
    static func readAll(_ descriptor: Int32, path: String) throws(SystemError) -> [UInt8] {
        var bytes: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = chunk.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw SystemError("read", path: path)
            }
            if count == 0 { return bytes }
            bytes += chunk[..<count]
        }
    }
}

/// A libc call failed.
package struct SystemError: Error, Hashable, Sendable, UserFacingError, CustomStringConvertible {
    /// The call.
    package var call: String
    /// The file it was given, if any.
    package var path: String?
    /// `errno` after the call.
    package var code: Int32
    /// What went wrong when the call itself succeeded but its result does not do.
    package var reason: String?

    /// Captures `errno` of the call that just failed.
    init(_ call: String, path: String? = nil) {
        self.call = call
        self.path = path
        code = errno
    }

    /// A call that failed with `code`, a call that returns its error rather than setting `errno`.
    init(_ call: String, path: String?, code: Int32) {
        self.call = call
        self.path = path
        self.code = code
    }

    /// A call that succeeded with a result the host refuses.
    init(_ call: String, path: String?, reason: String) {
        self.call = call
        self.path = path
        code = 0
        self.reason = reason
    }

    package var description: String {
        let reason = reason ?? String(cString: strerror(code))
        guard let path else { return "\(call): \(reason)" }
        return "\(call) \(path): \(reason)"
    }
}

/// Which file a path named once: its device and inode, to tell later whether the path still names it.
struct FileIdentity: Hashable, Sendable {
    var device: UInt64
    var inode: UInt64

    /// The file at `path`, not following a link; `nil` when there is none.
    init?(of path: String) {
        var status = stat()
        guard lstat(path, &status) == 0 else { return nil }
        device = UInt64(status.st_dev)
        inode = UInt64(status.st_ino)
    }
}
