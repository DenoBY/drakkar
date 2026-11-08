import Dispatch

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// The bytes between `proxy --stdio`'s stdin and stdout and the daemon's socket, copied as they come: the proxy
/// reads no frame, so a newer Mac's protocol passes through it as well.
///
/// Each direction is a thread of its own with blocking reads: reading stdin never waits for a write to stdout,
/// and the other way round.
enum Relay {
    /// Copies stdin to the socket and the socket to stdout until the socket closes: the daemon hangs up, or ends
    /// the connection after stdin ended and the end reached it.
    ///
    /// - Parameter socket: A connected socket, which the relay takes over.
    static func run(socket: Int32) async {
        UnixSocket.makeBlocking(socket)
        DispatchQueue.global().async {
            copy(from: STDIN_FILENO, to: socket)
            // stdin ended: the daemon reads the end and closes its side, which ends the other direction.
            shutdown(socket, Int32(SHUT_WR))
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                copy(from: socket, to: STDOUT_FILENO)
                continuation.resume()
            }
        }
        POSIX.closeDescriptor(socket)
    }

    /// Whether `descriptor` can carry the protocol: a pipe, a socket or a terminal, not a regular file.
    static func isStream(_ descriptor: Int32) -> Bool {
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { return false }
        let kind = status.st_mode & S_IFMT
        return kind == S_IFIFO || kind == S_IFSOCK || kind == S_IFCHR
    }

    /// Copies until `input` ends or either side fails.
    private static func copy(from input: Int32, to output: Int32) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(input, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                // A descriptor another process left non-blocking.
                if errno == EAGAIN, wait(for: input, events: Int16(POLLIN)) { continue }
                return
            }
            if count == 0 { return }
            guard send(buffer[..<count], to: output) else { return }
        }
    }

    private static func send(_ bytes: ArraySlice<UInt8>, to descriptor: Int32) -> Bool {
        bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return true }
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, base + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN, wait(for: descriptor, events: Int16(POLLOUT)) { continue }
                    return false
                }
                offset += written
            }
            return true
        }
    }

    /// Waits until `descriptor` is ready for `events`.
    private static func wait(for descriptor: Int32, events: Int16) -> Bool {
        var entry = pollfd(fd: descriptor, events: events, revents: 0)
        while poll(&entry, 1, -1) < 0 {
            guard errno == EINTR else { return false }
        }
        return true
    }
}
