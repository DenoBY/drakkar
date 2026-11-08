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

    /// Reads a whole small file.
    ///
    /// - Parameter path: The file.
    /// - Returns: Its bytes.
    /// - Throws: `SystemError` when the file cannot be opened or read.
    static func readAll(_ path: String) throws(SystemError) -> [UInt8] {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw SystemError("open", path: path) }
        defer { close(descriptor) }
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

    /// Captures `errno` of the call that just failed.
    init(_ call: String, path: String? = nil) {
        self.call = call
        self.path = path
        code = errno
    }

    package var description: String {
        let reason = String(cString: strerror(code))
        guard let path else { return "\(call): \(reason)" }
        return "\(call) \(path): \(reason)"
    }
}
