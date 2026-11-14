import Testing

@testable import DrakkarHostLinux

#if canImport(Glibc)
    import Glibc
#endif

/// Pipes, socket pairs and bare listeners for the tests of the proxy, the sockets and the sessions: close-on-exec,
/// so a program another test starts meanwhile inherits none.
enum Descriptors {
    /// A pipe: what is written to `write` is read from `read`.
    static func pipe() throws -> (read: Int32, write: Int32) {
        var ends: [Int32] = [-1, -1]
        // pipe2 needs _GNU_SOURCE, which Swift's Glibc does not set; a program the host starts gets no descriptor
        // of its anyway (`Spawn`).
        try #require(Glibc.pipe(&ends) == 0)
        for end in ends {
            _ = fcntl(end, F_SETFD, FD_CLOEXEC)
        }
        return (ends[0], ends[1])
    }

    /// Two connected unix stream sockets.
    static func socketPair() throws -> (Int32, Int32) {
        var ends: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, streamType, 0, &ends) == 0)
        return (ends[0], ends[1])
    }

    /// A unix socket that listens at `path` with `backlog` and never accepts, made by hand as no host code would.
    static func listener(at path: String, backlog: Int32) throws -> Int32 {
        let descriptor = socket(AF_UNIX, streamType, 0)
        try #require(descriptor >= 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        try #require(bytes.count < MemoryLayout.size(ofValue: address.sun_path))
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0)
        try #require(listen(descriptor, backlog) == 0)
        return descriptor
    }

    /// A listener at `path` that hangs: it accepts nothing, and connections it never took fill its backlog.
    ///
    /// - Returns: The listener and the connections that filled it, for the test to close.
    static func fullListener(at path: String) throws -> [Int32] {
        var descriptors = [try listener(at: path, backlog: 0)]
        for _ in 0..<8 {
            do throws(UnixSocketError) {
                descriptors.append(try UnixSocket.dial(path).descriptor)
            } catch .unanswered {
                return descriptors
            } catch {
                break
            }
        }
        descriptors.forEach { close($0) }
        Issue.record("The backlog of \(path) did not fill")
        throw CancellationError()
    }

    /// Makes `descriptor` non-blocking, as a process that shares it may leave it.
    static func makeNonBlocking(_ descriptor: Int32) throws {
        let flags = fcntl(descriptor, F_GETFL)
        try #require(flags >= 0 && fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0)
    }

    /// Reads `descriptor` to its end on a thread of its own.
    static func readToEnd(_ descriptor: Int32) async throws -> [UInt8] {
        let read = await BlockingThread.run { try? POSIX.readAll(descriptor, path: "descriptor \(descriptor)") }
        return try #require(read ?? nil)
    }

    /// Writes all of `bytes` to `descriptor` on a thread of its own: more than a pipe or a socket holds waits for
    /// its reader.
    static func writeAll(_ descriptor: Int32, _ bytes: [UInt8]) async throws {
        try #require(await BlockingThread.run { POSIX.writeAll(descriptor, bytes) } == true)
    }

    /// Sends all of `bytes` on `socket` on a thread of its own; a peer gone fails the send, not the test process
    /// with SIGPIPE.
    ///
    /// - Returns: Whether everything was sent.
    @discardableResult
    static func sendAll(_ socket: Int32, _ bytes: [UInt8]) async -> Bool {
        await BlockingThread.run {
            bytes.withUnsafeBytes { buffer in
                guard let base = buffer.baseAddress else { return true }
                var offset = 0
                while offset < buffer.count {
                    let sent = send(socket, base + offset, buffer.count - offset, Int32(MSG_NOSIGNAL))
                    if sent < 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    offset += sent
                }
                return true
            }
        } == true
    }

    /// `count` bytes no two runs of which repeat early, so a lost or doubled chunk shows.
    static func pattern(_ count: Int, seed: UInt8 = 0) -> [UInt8] {
        (0..<count).map { UInt8(truncatingIfNeeded: $0 / 7 &+ $0 &* 31) &+ seed }
    }

    private static var streamType: Int32 {
        Int32(bitPattern: SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue)
    }
}
