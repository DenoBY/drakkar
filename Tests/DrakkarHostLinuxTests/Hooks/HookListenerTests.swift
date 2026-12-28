import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Glibc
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

    private final class HeldCalls: Sendable {
        let started = Mutex(0)
        let (ended, end) = AsyncStream.makeStream(of: String.self)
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
        let listener = try #require(
            await HookListener.start(
                keptIn: file,
                log: DrakkarLog.silent,
                routes: HookRoute.withoutShim,
                agents: [.claude],
                serve: serve
            )
        )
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

    @Test func aRequestWithoutTheTokenIsRefusedOnItsHeadersNotItsBody() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let served = Mutex(0)
        let order = HookOrder()
        let serve: @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer> = { _ in
            served.withLock { $0 += 1 }
            return order.enqueue { HookAnswer.empty }
        }
        let file = folder.appending(path: "hooks.json").path
        let listener = try #require(
            await HookListener.start(
                keptIn: file,
                log: DrakkarLog.silent,
                routes: HookRoute.withoutShim,
                agents: [.claude],
                serve: serve
            )
        )
        let endpoint = listener.endpoint

        // A body that never comes whole: the refusal does not wait for it.
        let wrong = try RawConnection(port: endpoint.port)
        wrong.send(Self.head(agentID: "a", length: 1024 * 1024, token: String(repeating: "0", count: 64)) + [0x7B])
        #expect(wrong.response().hasPrefix("HTTP/1.1 403"))
        let unknown = try RawConnection(port: endpoint.port)
        unknown.send(Self.head(agentID: "a", length: 1024 * 1024, token: endpoint.token, path: "/elsewhere") + [0x7B])
        #expect(unknown.response().hasPrefix("HTTP/1.1 404"))
        #expect(served.withLock { $0 } == 0)
        await listener.close()
    }

    @Test func refusalsHaveTheCodesOfTheSharedGate() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let served = Mutex(0)
        let order = HookOrder()
        let serve: @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer> = { _ in
            served.withLock { $0 += 1 }
            return order.enqueue { HookAnswer.empty }
        }
        let file = folder.appending(path: "hooks.json").path
        let listener = try #require(
            await HookListener.start(
                keptIn: file,
                log: DrakkarLog.silent,
                routes: HookRoute.withoutShim,
                agents: [.claude],
                serve: serve
            )
        )
        let endpoint = listener.endpoint
        func answer(_ bytes: [UInt8]) throws -> String {
            let connection = try RawConnection(port: endpoint.port)
            connection.send(bytes)
            return connection.response()
        }
        let get = Array("GET /hook HTTP/1.1\r\n\(HookHeader.token): \(endpoint.token)\r\n\r\n".utf8)
        let refusedGet = try answer(get)
        #expect(refusedGet.hasPrefix("HTTP/1.1 405"))
        #expect(refusedGet.contains("Allow: POST\r\n"))
        let env = Self.head(agentID: "a", length: 0, token: endpoint.token, path: "/env")
        #expect(try answer(env).hasPrefix("HTTP/1.1 404"))
        let unexpanded = Self.head(agentID: "a", length: 0, token: HookGate.unexpandedToken)
        #expect(try answer(unexpanded).hasPrefix("HTTP/1.1 403"))
        let wrong = Self.head(agentID: "a", length: 0, token: "wrong", path: "/elsewhere")
        #expect(try answer(wrong).hasPrefix("HTTP/1.1 403"))
        let long = Self.head(
            agentID: String(repeating: "a", count: HookLimits.standard.headBytes),
            length: 0,
            token: endpoint.token
        )
        #expect(try answer(long).hasPrefix("HTTP/1.1 431"))
        let fields = (0..<HookLimits.standard.headerFields).map { "X-\($0): 1\r\n" }.joined()
        let many = Array("POST /hook HTTP/1.1\r\n\(HookHeader.token): \(endpoint.token)\r\n\(fields)\r\n".utf8)
        #expect(try answer(many).hasPrefix("HTTP/1.1 431"))
        #expect(try answer(Array("NONSENSE\r\n\r\n".utf8)).hasPrefix("HTTP/1.1 400"))
        #expect(served.withLock { $0 } == 0)
        await listener.close()
    }

    @Test func aRequestNotReadWholeInTimeIsClosedHoweverSteadilyItsBytesCome() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let served = Mutex(0)
        let order = HookOrder()
        let listener = try #require(
            await HookListener.start(
                keptIn: folder.appending(path: "hooks.json").path,
                log: DrakkarLog.silent,
                routes: HookRoute.withoutShim,
                agents: [.claude],
                limits: HookLimits(requestTimeout: .seconds(1))
            ) { _ in
                served.withLock { $0 += 1 }
                return order.enqueue { HookAnswer.empty }
            }
        )
        let endpoint = listener.endpoint

        // A byte every 50 ms, far within any idle time, of a body that would take a minute: the hang guard fails a
        // listener that never closes it.
        let slow = try RawConnection(port: endpoint.port)
        slow.send(Self.head(agentID: "slow", length: 1200, token: endpoint.token))
        while !slow.isClosedByPeer {
            slow.send([0x20])
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(served.withLock { $0 } == 0)
        await listener.close()
    }

    @Test func toolCallsHaveSlotsOfTheirOwnAndOneTooManyGets503WhileHooksAreAnswered() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let served = Mutex(0)
        let order = HookOrder()
        let hooks = HookOrder()
        let serve: @Sendable (HookRequest) -> HookOrder.Pending<HookAnswer> = { request in
            guard request.route == .mcp else { return hooks.enqueue { HookAnswer.empty } }
            served.withLock { $0 += 1 }
            return order.enqueue {
                for await _ in gate {}
                return HookAnswer.empty
            }
        }
        let file = folder.appending(path: "hooks.json").path
        let limits = HookLimits(generalConnections: 4, toolCalls: 3)
        let listener = try #require(
            await HookListener.start(
                keptIn: file,
                log: DrakkarLog.silent,
                routes: HookRoute.withoutShim,
                agents: [.claude],
                limits: limits,
                serve: serve
            )
        )
        let endpoint = listener.endpoint
        let route = HookRoute.mcp.rawValue

        var calls: [RawConnection] = []
        for index in 0..<limits.toolCalls {
            let call = try RawConnection(port: endpoint.port)
            call.send(Self.head(agentID: "a\(index)", length: 2, token: endpoint.token, path: route) + Array("{}".utf8))
            calls.append(call)
        }
        #expect(await eventually { served.withLock { $0 } == limits.toolCalls })
        let tooMany = try RawConnection(port: endpoint.port)
        tooMany.send(Self.head(agentID: "late", length: 2, token: endpoint.token, path: route) + Array("{}".utf8))
        #expect(tooMany.response().hasPrefix("HTTP/1.1 503"))
        for index in 0..<limits.generalConnections + 1 {
            let hook = try RawConnection(port: endpoint.port)
            hook.send(Self.head(agentID: "h\(index)", length: 2, token: endpoint.token) + Array("{}".utf8))
            #expect(hook.response().hasPrefix("HTTP/1.1 200"))
        }

        open.finish()
        for call in calls { #expect(call.response().hasPrefix("HTTP/1.1 200")) }
        await listener.close()
    }

    private func holdingCalls(
        in folder: URL,
        limits: HookLimits = .standard
    ) async throws -> (listener: HookListener, calls: HeldCalls) {
        let calls = HeldCalls()
        let listener = try #require(
            await HookListener.start(
                keptIn: folder.appending(path: "hooks.json").path,
                log: DrakkarLog.silent,
                routes: HookRoute.withoutShim,
                agents: [.claude],
                limits: limits
            ) { request in
                .now {
                    calls.started.withLock { $0 += 1 }
                    try? await Task.sleep(for: .seconds(3600))
                    calls.end.yield(request.agentID ?? "")
                    return .empty
                }
            }
        )
        return (listener, calls)
    }

    private func call(_ tool: String, from agentID: String, at endpoint: HookEndpoint) throws -> RawConnection {
        let body = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(tool)","arguments":{}}}"#
        let connection = try RawConnection(port: endpoint.port)
        let head = Self.head(
            agentID: agentID,
            length: body.utf8.count,
            token: endpoint.token,
            path: HookRoute.mcp.rawValue
        )
        connection.send(head + Array(body.utf8))
        return connection
    }

    @Test func aCallOfAConnectionStopsOnceItsAgentHangsUp() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (listener, calls) = try await holdingCalls(in: folder)
        var ends = calls.ended.makeAsyncIterator()
        do {
            let caller = try call("connection_call", from: "gone", at: listener.endpoint)
            #expect(await eventually { calls.started.withLock { $0 } == 1 })
            withExtendedLifetime(caller) {}
        }
        #expect(await ends.next() == "gone")
        await listener.close()
    }

    @Test func aToolCallPastItsTimeIsClosedWithoutAnAnswer() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let limits = HookLimits(toolCall: .milliseconds(300), connectionCall: .seconds(3600))
        let (listener, calls) = try await holdingCalls(in: folder, limits: limits)
        let connection = try call("connection_call", from: "box", at: listener.endpoint)
        #expect(await eventually { calls.started.withLock { $0 } == 1 })
        #expect(try call("list_workspaces", from: "slow", at: listener.endpoint).response().isEmpty)
        #expect(!connection.isClosedByPeer)
        await listener.close()
    }

    private func engine(in temp: TempFolder) -> HostEngine {
        HostEngine.serverForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test"),
            platform: LinuxPlatform(logFile: nil, process: "test"),
            storage: .inMemory,
            adapters: HostAgentAdapters([ClaudeHostAdapter(folders: ClaudeFolders(root: temp.url))]),
            home: temp.url
        )
    }

    private func listener(of engine: HostEngine, in temp: TempFolder) async throws -> HookListener {
        try #require(
            await HookListener.start(
                keptIn: temp.url.appending(path: "hooks.json").path,
                log: DrakkarLog.silent,
                routes: engine.hookRoutes,
                agents: engine.hookAgents
            ) { engine.queueHook($0) }
        )
    }

    #if DEBUG
        @Test func aQuestionIsHeldForItsAnswerAndEndsOnceItsAgentHangsUp() async throws {
            let temp = try TempFolder()
            let engine = engine(in: temp)
            let listener = try await listener(of: engine, in: temp)
            let asks = try await ClaudeAskOverHTTP(on: engine)
            func ask() async throws -> (RawConnection, PendingAsk) {
                let connection = try RawConnection(port: listener.endpoint.port)
                connection.send(asks.bytes(token: listener.endpoint.token))
                #expect(await eventually { try await asks.pending().count == 1 })
                return (connection, try #require(try await asks.pending().first))
            }
            let lost = try await ask().1
            #expect(await eventually { try await asks.pending().isEmpty })
            #expect(try await asks.allow(lost) == .agentGone)

            let (connection, held) = try await ask()
            #expect(try await asks.allow(held) == .accepted)
            #expect(connection.response().contains(#""behavior":"allow""#))
            await listener.close()
        }
    #endif

    @Test func everyRouteIsAnsweredAsOnEveryMachine() async throws {
        let temp = try TempFolder()
        let engine = engine(in: temp)
        let listener = try await listener(of: engine, in: temp)
        for exchange in HookExchange.onEveryMachine {
            let connection = try RawConnection(port: listener.endpoint.port)
            connection.send(exchange.bytes(token: listener.endpoint.token))
            #expect(exchange.mismatch(in: connection.response()) == nil, "\(exchange.testDescription)")
        }
        await listener.close()
    }

    private static func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hooks-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func head(
        agentID: String,
        length: Int,
        token: String,
        path: String = HookRoute.hook.rawValue
    ) -> [UInt8] {
        let lines = [
            "POST \(path) HTTP/1.1", "Host: 127.0.0.1", "\(HookHeader.token): \(token)",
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

    /// True once the listener closed the connection: a read that would wait finds its end instead.
    var isClosedByPeer: Bool {
        var byte: UInt8 = 0
        let count = recv(descriptor, &byte, 1, Int32(MSG_DONTWAIT))
        return count == 0 || (count < 0 && errno != EAGAIN && errno != EWOULDBLOCK)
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
