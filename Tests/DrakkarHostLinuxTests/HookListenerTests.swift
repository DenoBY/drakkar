import DrakkarHost
import DrakkarModel
import Foundation
import Glibc
import Logging
import NIOPosix
import Synchronization
import Testing

@testable import DrakkarHostLinux

/// The order the daemon's listener hands the agents' hooks to the engine in: the order they are read whole, set on
/// the listener's event loop before any task of its own starts.
///
/// A daemon's test from outside cannot see this: what it sends a moment apart the daemon has whole in that order
/// anyway. Here the client holds back the end of the first request.
@Suite(.hangGuard)
struct HookListenerTests {
    /// A request the listener handed on: which, and whether on an event loop, synchronously as it was read whole.
    private struct Served: Equatable, Sendable {
        var agentID: String
        var onEventLoop: Bool
    }

    /// What the listener handed on, and what the engine's order then ran.
    private final class Record: Sendable {
        let served = Mutex<[Served]>([])
        let ran = Mutex<[String]>([])
    }

    @Test func aHookIsQueuedWhenReadWholeNotWhenItBegins() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hooks-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = Record()
        let order = HookOrder()
        let serve: @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer> = { request in
            let agentID = request.agentID ?? ""
            let onEventLoop = MultiThreadedEventLoopGroup.currentEventLoop != nil
            record.served.withLock { $0.append(Served(agentID: agentID, onEventLoop: onEventLoop)) }
            return order.enqueue {
                record.ran.withLock { $0.append(agentID) }
                return HookAnswer.empty
            }
        }
        let file = folder.appending(path: "hooks.json").path
        let listener = try #require(await HookListener.start(keptIn: file, logger: Logger(label: "test"), serve: serve))
        let endpoint = listener.endpoint

        // A large `PostToolUse` whose last bytes are still on their way, and a small hook sent whole after it began.
        let large = Array(repeating: UInt8(ascii: "x"), count: 256 * 1024)
        let first = try RawConnection(port: endpoint.port)
        first.send(Self.head(agentID: "large", length: large.count, token: endpoint.token) + large.dropLast(1))
        let second = try RawConnection(port: endpoint.port)
        second.send(Self.head(agentID: "small", length: 2, token: endpoint.token) + Array("{}".utf8))
        #expect(await eventually { record.ran.withLock { $0 } == ["small"] })

        first.send([large[large.count - 1]])
        #expect(await eventually { record.ran.withLock { $0 } == ["small", "large"] })
        #expect(
            record.served.withLock { $0 } == [
                Served(agentID: "small", onEventLoop: true), Served(agentID: "large", onEventLoop: true),
            ]
        )
        #expect(second.response().hasPrefix("HTTP/1.1 200"))
        #expect(first.response().hasPrefix("HTTP/1.1 200"))
        await listener.close()
    }

    private static func head(agentID: String, length: Int, token: String) -> [UInt8] {
        let lines = [
            "POST \(HookRequest.Route.hook.rawValue) HTTP/1.1", "Host: 127.0.0.1", "\(HookHeader.token): \(token)",
            "\(HookHeader.agent): \(agentID)", "Content-Type: application/json", "Content-Length: \(length)",
        ]
        return Array((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }
}

/// A connection to 127.0.0.1 written byte by byte, as an agent's hook whose body is still on its way.
private final class RawConnection {
    private let descriptor: Int32

    init(port: Int) throws {
        descriptor = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        // A listener that never answers fails the read, not the run.
        var limit = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            close(descriptor)
            throw POSIXError(.ECONNREFUSED)
        }
    }

    deinit {
        close(descriptor)
    }

    func send<Bytes: Collection<UInt8>>(_ bytes: Bytes) {
        let bytes = Array(bytes)
        var offset = 0
        while offset < bytes.count {
            let sent = bytes[offset...].withUnsafeBytes {
                Glibc.send(descriptor, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL))
            }
            guard sent > 0 else { return }
            offset += sent
        }
    }

    /// What the listener answered, read until it closed the connection.
    func response() -> String {
        var bytes: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { recv(descriptor, $0.baseAddress, $0.count, 0) }
            guard count > 0 else { break }
            bytes += buffer[..<count]
        }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }
}
