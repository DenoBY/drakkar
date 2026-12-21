import DrakkarModel
import Foundation
import Synchronization

/// What a second launch asks of the Drakkar that holds the data folder.
package struct LaunchRequest: Codable, Sendable, Hashable {
    /// Absolute paths of the folders to open as projects; empty only brings the app forward.
    package var folders: [String]

    package init(folders: [String]) {
        self.folders = folders
    }
}

/// The running Drakkar's end of a Unix socket in the data folder, where later launches hand over
/// what they were asked to open.
///
/// Only the holder of the ``InstanceLock`` listens, so a socket file left by a crashed holder is
/// replaced without asking whether it is still in use.
package final class InstanceChannel: Sendable {
    /// The socket's name in the data folder.
    package static let fileName = "instance.sock"
    /// Largest request read; a request is a few paths.
    static let requestLimit = 64 * 1024
    /// How long a launch may take to send its request.
    static let readTimeout = DispatchTimeInterval.seconds(2)

    private static let log = DrakkarLog(.app)

    /// Requests in arrival order; one consumer.
    package let requests: AsyncStream<LaunchRequest>
    private let source: any DispatchSourceRead

    private init(source: any DispatchSourceRead, requests: AsyncStream<LaunchRequest>) {
        self.source = source
        self.requests = requests
    }

    deinit {
        stop()
    }

    /// Starts listening in `folder`.
    ///
    /// - Parameters:
    ///   - folder: The data folder.
    ///   - lock: This process's hold on `folder`.
    /// - Returns: The channel; requests arrive until it stops or is released.
    /// - Throws: `InstanceError.pathTooLong` or `.listenFailed`.
    package static func listen(in folder: AppSupportFolder, holding lock: InstanceLock) throws(InstanceError)
        -> InstanceChannel
    {
        let path = folder.file(fileName).path(percentEncoded: false)
        var address = try socketAddress(path)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw .listenFailed(path: path, reason: InstanceLock.lastError()) }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        unlink(path)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(descriptor, generic, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(descriptor, 8) == 0,
            fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0
        else {
            let reason = InstanceLock.lastError()
            close(descriptor)
            throw .listenFailed(path: path, reason: reason)
        }
        let (requests, continuation) = AsyncStream.makeStream(of: LaunchRequest.self)
        let queue = DispatchQueue(label: "dev.drakkar.instance")
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler {
            while true {
                let connection = accept(descriptor, nil, nil)
                guard connection >= 0 else { return }
                read(connection, on: queue, into: continuation)
            }
        }
        source.setCancelHandler {
            close(descriptor)
            continuation.finish()
        }
        source.activate()
        return InstanceChannel(source: source, requests: requests)
    }

    /// Stops listening; `requests` ends.
    package func stop() {
        source.cancel()
    }

    /// Hands `request` to the Drakkar that holds `folder`.
    ///
    /// - Parameters:
    ///   - request: What to open there.
    ///   - folder: The data folder.
    ///   - timeout: How long to wait for a holder that is still starting to listen.
    ///   - retrying: Called each time the holder was not reached and the launch tries again.
    /// - Throws: `InstanceError.pathTooLong` or `.sendFailed`.
    @concurrent
    package static func send(
        _ request: LaunchRequest,
        to folder: AppSupportFolder,
        waitingUpTo timeout: Duration,
        retrying: @Sendable () -> Void = {}
    ) async throws(InstanceError) {
        let path = folder.file(fileName).path(percentEncoded: false)
        let body: Data
        do {
            body = try JSONEncoder().encode(request)
        } catch {
            Self.log.error("A launch request did not encode", error: error)
            throw .sendFailed(path: path, reason: ErrorText.of(error))
        }
        let deadline = ContinuousClock.now + timeout
        while true {
            do {
                try deliver(body, to: path)
                return
            } catch .sendFailed(_, let reason) where ContinuousClock.now < deadline {
                Self.log.debug("Instance not listening yet: \(reason)")
                retrying()
                do {
                    try await Task.sleep(for: .milliseconds(50))
                } catch {
                    throw .sendFailed(path: path, reason: "cancelled")
                }
            }
        }
    }

    // MARK: - Sockets

    private static func socketAddress(_ path: String) throws(InstanceError) -> sockaddr_un {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        // One byte stays for the terminating NUL.
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw .pathTooLong(path: path) }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    /// Connects to `path` and writes `body` whole; the holder reads to the end of the stream.
    private static func deliver(_ body: Data, to path: String) throws(InstanceError) {
        var address = try socketAddress(path)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw .sendFailed(path: path, reason: InstanceLock.lastError()) }
        defer { close(descriptor) }
        var on: Int32 = 1
        // A holder that quits mid-request must not kill this launch with SIGPIPE.
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                connect(descriptor, generic, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw .sendFailed(path: path, reason: InstanceLock.lastError()) }
        let written = body.withUnsafeBytes { buffer in
            guard let start = buffer.baseAddress else { return true }
            var offset = 0
            while offset < buffer.count {
                let count = write(descriptor, start + offset, buffer.count - offset)
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard written else { throw .sendFailed(path: path, reason: InstanceLock.lastError()) }
    }

    /// Reads one request from `connection` without blocking `queue`, and closes it.
    private static func read(
        _ connection: Int32,
        on queue: DispatchQueue,
        into continuation: AsyncStream<LaunchRequest>.Continuation
    ) {
        _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
        guard fcntl(connection, F_SETFL, O_NONBLOCK) == 0 else {
            close(connection)
            return
        }
        let received = ReceivedBytes()
        let source = DispatchSource.makeReadSource(fileDescriptor: connection, queue: queue)
        source.setEventHandler {
            var chunk = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = Darwin.read(connection, &chunk, chunk.count)
                if count > 0 {
                    let size = received.bytes.withLock {
                        $0.append(contentsOf: chunk.prefix(count))
                        return $0.count
                    }
                    if size > requestLimit {
                        source.cancel()
                        return
                    }
                } else if count == 0 {
                    let body = received.bytes.withLock { $0 }
                    if let request = try? JSONDecoder().decode(LaunchRequest.self, from: body) {
                        continuation.yield(request)
                    } else {
                        log.error("Unreadable launch request of \(body.count) bytes")
                    }
                    source.cancel()
                    return
                } else {
                    if errno != EAGAIN { source.cancel() }
                    return
                }
            }
        }
        source.setCancelHandler { close(connection) }
        source.activate()
        // A launch that connects and never finishes its request gives the descriptor up.
        queue.asyncAfter(deadline: .now() + readTimeout) { source.cancel() }
    }
}

/// What a connection sent so far; only the channel's queue touches it.
private final class ReceivedBytes: Sendable {
    let bytes = Mutex(Data())
}
