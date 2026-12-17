import DrakkarModel

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// Who is on the other end of a unix socket, as the kernel says: `SO_PEERCRED`, the layout of `struct ucred`.
package struct PeerCredentials: Sendable, Hashable {
    package var pid: Int32
    package var uid: UInt32
    package var gid: UInt32
}

/// A unix socket of this user's to connect to cannot be used.
package enum UnixSocketError: Error, Hashable, Sendable, UserFacingError, CustomStringConvertible {
    /// Nobody listens there: no socket, or one its listener left behind.
    case absent
    /// The listener does not take the connection now: its backlog is full, it hangs.
    case unanswered
    /// Another user is on the other end.
    case foreign(uid: UInt32)
    /// The path does not fit a socket address.
    case tooLong
    case failed(SystemError)

    package var description: String {
        switch self {
        case .absent: "nobody listens"
        case .unanswered: "the listener does not answer"
        case .foreign(let uid): "the listener is uid \(uid)"
        case .tooLong: "the path is too long for a socket"
        case .failed(let error): ErrorText.of(error)
        }
    }
}

/// Connections to unix sockets made by hand, so the peer's credentials are read before NIO takes the socket.
enum UnixSocket {
    /// Connects to the socket at `path` without waiting, and checks that this user listens there.
    ///
    /// - Returns: The connected socket, non-blocking and close-on-exec, and who listens.
    /// - Throws: `UnixSocketError`.
    static func dial(_ path: String) throws(UnixSocketError) -> (descriptor: Int32, peer: PeerCredentials) {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw .tooLong }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        let descriptor = socket(AF_UNIX, streamSocketType, 0)
        guard descriptor >= 0 else { throw .failed(SystemError("socket", path: path)) }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                connect(descriptor, address, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connected != 0 {
            let code = errno
            POSIX.closeDescriptor(descriptor)
            switch code {
            case ENOENT, ECONNREFUSED: throw .absent
            // A non-blocking connect to a listener whose backlog is full.
            case EAGAIN: throw .unanswered
            default: throw .failed(SystemError("connect", path: path, code: code))
            }
        }
        var peer = PeerCredentials(pid: 0, uid: 0, gid: 0)
        var size = socklen_t(MemoryLayout<PeerCredentials>.size)
        guard getsockopt(descriptor, SOL_SOCKET, SO_PEERCRED, &peer, &size) == 0 else {
            let error = SystemError("getsockopt", path: path)
            POSIX.closeDescriptor(descriptor)
            throw .failed(error)
        }
        guard peer.uid == geteuid() else {
            POSIX.closeDescriptor(descriptor)
            throw .foreign(uid: peer.uid)
        }
        return (descriptor, peer)
    }

    /// Makes a descriptor blocking again, for a thread that reads it with plain `read`.
    static func makeBlocking(_ descriptor: Int32) {
        let flags = fcntl(descriptor, F_GETFL)
        if flags >= 0, flags & O_NONBLOCK != 0 { _ = fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK) }
    }

    /// A stream socket that does not wait to connect and that a started program does not inherit.
    private static var streamSocketType: Int32 {
        #if canImport(Glibc)
            Int32(bitPattern: SOCK_STREAM.rawValue | SOCK_NONBLOCK.rawValue | SOCK_CLOEXEC.rawValue)
        #else
            SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC
        #endif
    }
}

/// Removes the socket at `path` if it is still the one `identity` names: another process may have put its own
/// there since.
func removeSocket(_ path: String, ifStill identity: FileIdentity?) {
    guard let identity, FileIdentity(of: path) == identity else { return }
    unlink(path)
}
