#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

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
package struct SystemError: Error, Hashable, Sendable, CustomStringConvertible {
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
