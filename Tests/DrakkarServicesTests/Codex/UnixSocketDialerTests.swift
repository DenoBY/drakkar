import Darwin
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Unix socket dialer", .hangGuard)
struct UnixSocketDialerTests {
    @Test("A missing socket and one nobody listens on throw instead of waiting")
    func refusedConnections() async throws {
        let folder = try ShortFolder()
        await #expect(throws: (any Error).self) { try await UnixSocketDialer().link(to: folder.path("none")) }

        let abandoned = folder.path("old")
        try UnixListener(path: abandoned).stop()
        #expect(FileManager.default.fileExists(atPath: abandoned))
        await #expect(throws: (any Error).self) { try await UnixSocketDialer().link(to: abandoned) }
    }

    @Test("A path as long as a socket's can be connects, a longer one throws")
    func longPaths() async throws {
        let folder = try ShortFolder()
        let longest = folder.path(String(repeating: "x", count: 103 - folder.path("").utf8.count))
        let listener = try UnixListener(path: longest)
        defer { listener.stop() }
        try await UnixSocketDialer().link(to: longest).close()
        await #expect(throws: POSIXError(.ENAMETOOLONG)) { try await UnixSocketDialer().link(to: longest + "x") }
    }

    @Test("Bytes go both ways, and the other end's close ends the reading")
    func echoes() async throws {
        let folder = try ShortFolder()
        let listener = try UnixListener(path: folder.path("echo"))
        defer { listener.stop() }
        let link = try await UnixSocketDialer().link(to: folder.path("echo"))
        let peer = try listener.accept()

        let sent = (0..<200_000).map { UInt8(truncatingIfNeeded: $0) }
        let echo = Thread { Self.echo(on: peer, count: sent.count) }
        echo.start()
        // More than the socket's buffers hold: the write ends only as the reading goes on.
        async let written: Void = link.write(sent)
        var received: [UInt8] = []
        while let bytes = try await link.read() { received += bytes }
        try await written
        #expect(received == sent)
        #expect(try await link.read() == nil)
        link.close()
    }

    @Test("Cancelling a read ends it and closes the connection")
    func cancelledRead() async throws {
        let folder = try ShortFolder()
        let listener = try UnixListener(path: folder.path("quiet"))
        defer { listener.stop() }
        let link = try await UnixSocketDialer().link(to: folder.path("quiet"))
        let peer = try listener.accept()
        defer { Darwin.close(peer) }

        let (firstRead, told) = AsyncStream.makeStream(of: Void.self)
        let reading = Task {
            _ = try await link.read()
            told.finish()
            return try await link.read()
        }
        _ = Darwin.write(peer, "a", 1)
        for await _ in firstRead {}
        reading.cancel()
        await #expect(throws: CancellationError.self) { try await reading.value }
        await #expect(throws: (any Error).self) { try await link.write([1]) }
    }

    @Test("Closing the link ends a waiting read")
    func closedWhileReading() async throws {
        let folder = try ShortFolder()
        let listener = try UnixListener(path: folder.path("shut"))
        defer { listener.stop() }
        let link = try await UnixSocketDialer().link(to: folder.path("shut"))
        let peer = try listener.accept()
        defer { Darwin.close(peer) }
        let (firstRead, told) = AsyncStream.makeStream(of: Void.self)
        let reading = Task {
            _ = try await link.read()
            told.finish()
            return try await link.read()
        }
        _ = Darwin.write(peer, "a", 1)
        for await _ in firstRead {}
        link.close()
        _ = await reading.result
    }

    @Test("A cancelled task does not connect")
    func cancelledConnect() async throws {
        let folder = try ShortFolder()
        let listener = try UnixListener(path: folder.path("late"))
        defer { listener.stop() }
        let path = folder.path("late")
        let connecting = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await UnixSocketDialer().link(to: path)
        }
        await #expect(throws: CancellationError.self) { try await connecting.value }
    }

    /// Sends the first `count` bytes back and hangs up.
    private static func echo(on descriptor: Int32, count: Int) {
        defer { close(descriptor) }
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        var left = count
        while left > 0 {
            let size = read(descriptor, &buffer, buffer.count)
            guard size > 0 else { return }
            var offset = 0
            while offset < size {
                let written = buffer[offset..<size].withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
                guard written > 0 else { return }
                offset += written
            }
            left -= size
        }
    }
}

/// A folder for sockets: the path of one holds under 104 bytes, fewer than the user's temporary folder leaves.
private final class ShortFolder {
    private let root = "/tmp/drk-\(UUID().uuidString.prefix(8))"

    init() throws {
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: false)
    }

    deinit {
        try? FileManager.default.removeItem(atPath: root)
    }

    func path(_ name: String) -> String {
        "\(root)/\(name)"
    }
}

private struct UnixListener {
    private let descriptor: Int32

    init(path: String) throws {
        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(descriptor, 4) == 0 else {
            let code = errno
            close(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// The other end of a connection already made.
    func accept() throws -> Int32 {
        let peer = Darwin.accept(descriptor, nil, nil)
        guard peer >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return peer
    }

    /// Leaves the socket's file behind, as a program that crashed does.
    func stop() {
        close(descriptor)
    }
}
