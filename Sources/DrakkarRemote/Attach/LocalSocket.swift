import Darwin
import DrakkarModel
import DrakkarProtocol
import Foundation

/// Why a local socket could not be opened.
package enum LocalSocketError: Error, Hashable, Sendable {
    /// The path does not fit `sun_path`.
    case pathTooLong(String)
    /// A system call failed, with its `errno`.
    case failed(String, Int32)
}

extension LocalSocketError: UserFacingError {
    package var sentence: String {
        switch self {
        case .pathTooLong: "The socket's path is too long."
        case .failed(let call, let code): "\(call): \(ErrorText.of(errno: code))"
        }
    }
}

/// A Unix socket of this user's: the app listens on one in a private folder, the attach helper dials it.
package enum LocalSocket {
    /// Dials a listening socket.
    ///
    /// - Returns: The connection as a transport.
    /// - Throws: `LocalSocketError` when nobody listens or the path is too long.
    package static func dial(_ path: String) throws(LocalSocketError) -> DescriptorTransport {
        let descriptor = try make()
        let status = withAddress(path) { address, length in connect(descriptor, address, length) }
        guard let status else {
            close(descriptor)
            throw .pathTooLong(path)
        }
        guard status == 0 else {
            let code = errno
            close(descriptor)
            throw .failed("connect", code)
        }
        return DescriptorTransport(descriptor: descriptor)
    }

    /// Opens a socket that listens on `path`, mode 0600; a socket left there by an earlier run is replaced.
    ///
    /// - Returns: The listening descriptor, close-on-exec.
    /// - Throws: `LocalSocketError` when it cannot listen there.
    package static func listen(_ path: String) throws(LocalSocketError) -> Int32 {
        let descriptor = try make()
        unlink(path)
        let status = withAddress(path) { address, length in bind(descriptor, address, length) }
        guard let status else {
            close(descriptor)
            throw .pathTooLong(path)
        }
        guard status == 0, chmod(path, 0o600) == 0, Darwin.listen(descriptor, 16) == 0 else {
            let code = errno
            close(descriptor)
            throw .failed("bind", code)
        }
        return descriptor
    }

    private static func make() throws(LocalSocketError) -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw .failed("socket", errno) }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        var one: Int32 = 1
        // A write to a peer that left fails with EPIPE instead of killing the process.
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        return descriptor
    }

    private static func withAddress(
        _ path: String,
        _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32
    ) -> Int32? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }
}

/// A transport over a connected stream socket: reads as bytes arrive, writes in order on a queue of its own,
/// so a write that waits for a slow peer never holds up reading.
package final class DescriptorTransport: HostTransport {
    package let incoming: AsyncStream<[UInt8]>
    private let handle: FileHandle
    private let writer = DispatchQueue(label: "dev.drakkar.attach.write")
    private let closed = Shared(false)

    package init(descriptor: Int32) {
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let (incoming, continuation) = AsyncStream.makeStream(of: [UInt8].self, bufferingPolicy: .unbounded)
        self.incoming = incoming
        handle.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                continuation.finish()
            } else {
                continuation.yield([UInt8](data))
            }
        }
    }

    package func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        guard !closed.withLock({ $0 }) else { throw TransportClosed() }
        let handle = handle
        let written: Bool = await withCheckedContinuation { continuation in
            writer.async {
                do {
                    try handle.write(contentsOf: Data(bytes))
                    continuation.resume(returning: true)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
        guard written else { throw TransportClosed() }
    }

    package func close() async {
        guard
            !closed.withLock({ closed in
                defer { closed = true }
                return closed
            })
        else { return }
        let handle = handle
        await withCheckedContinuation { continuation in
            // After the writes before it, which the queue keeps in order.
            writer.async {
                shutdown(handle.fileDescriptor, SHUT_RDWR)
                continuation.resume()
            }
        }
    }
}
