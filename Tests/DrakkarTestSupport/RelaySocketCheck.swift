import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization
import Testing

package struct RelaySocketCheck: Sendable {
    package struct Request: Sendable {
        package var address: RelayAddress
        package var proxy: AgentProxy?
        package var limit: Duration
        package var pulse: RelayPulse.Timing

        package init(
            address: RelayAddress,
            limit: Duration = .seconds(60),
            pulse: RelayPulse.Timing = RelayPulse.Timing()
        ) {
            self.address = address
            self.limit = limit
            self.pulse = pulse
        }
    }

    package typealias Open = @Sendable (Request) async throws(RelayDialFailure) -> any RelaySocket

    package static let number = RoomNumber(Array(repeating: 9, count: 16)).unsafelyUnwrapped
    package static let room = RelayRoom.pair(number)

    /// A name only a proxy knows: a loopback address goes around every proxy.
    package static let farHost = "relay.test"

    let address: @Sendable (_ host: String, _ port: Int) throws -> RelayAddress
    let open: Open

    package init(address: @escaping @Sendable (String, Int) throws -> RelayAddress, open: @escaping Open) {
        self.address = address
        self.open = open
    }

    private func socket(
        to server: LocalServer,
        through proxy: LocalProxy? = nil,
        pulse: RelayPulse.Timing = RelayPulse.Timing()
    ) async throws -> any RelaySocket {
        let host = proxy == nil ? "localhost" : Self.farHost
        let proxy = proxy.map { AgentProxy(address: "http://127.0.0.1:\($0.port)") }
        var request = Request(address: try address(host, server.port), pulse: pulse)
        request.proxy = proxy
        return try await open(request)
    }

    private static func events(of socket: any RelaySocket) async -> [RelaySocketEvent] {
        var events: [RelaySocketEvent] = []
        for await event in socket.incoming { events.append(event) }
        return events
    }

    package func messagesPassBothWays() async throws {
        let heads = Mutex<[String]>([])
        let server = try LocalServer { connection in
            guard let head = connection.readHead(), let socket = LocalWebSocket(over: connection, head: head)
            else { return }
            heads.withLock { $0.append(head) }
            while let (kind, bytes) = socket.next(), kind != .close { socket.send(kind, bytes) }
        }
        let socket = try await socket(to: server)
        let sent: [RelaySocketMessage] =
            [.text("{\"type\":\"привет\"}"), .bytes([0])]
            + [125, 126, 65_535, 65_536].map { .bytes((0..<$0).map { UInt8(truncatingIfNeeded: $0 &* 31) }) }
        for message in sent { try await socket.send(message) }
        var received: [RelaySocketMessage] = []
        for await event in socket.incoming {
            if case .message(let message) = event { received.append(message) }
            if received.count == sent.count { break }
        }
        #expect(received == sent)
        await socket.close()
        let first = heads.withLock(\.first)
        let head = try #require(first)
        #expect(head.hasPrefix("GET /v1/pair/\(Self.number.hex) HTTP/1.1\r\n"))
    }

    package func piecesMakeOneMessageAndControlFramesComeBetweenThem() async throws {
        let answered = Mutex<[UInt8]>([])
        let server = try LocalServer { connection in
            guard let socket = LocalWebSocket(over: connection) else { return }
            socket.send(.bytes, [1, 2], isLast: false)
            socket.send(.ping, [7, 7])
            socket.send(.rest, [3], isLast: false)
            socket.send(.rest, [4])
            while let (kind, bytes) = socket.next() {
                guard kind == .pong else { continue }
                answered.withLock { $0 = bytes }
                break
            }
            socket.close(1001)
            connection.waitForEnd()
        }
        let events = await Self.events(of: try await socket(to: server))
        #expect(events == [.message(.bytes([1, 2, 3, 4])), .closed(code: 1001)])
        #expect(answered.withLock(\.self) == [7, 7])
    }

    package func messageOverTheLimitEndsTheSocket(inPieces: Bool) async throws {
        let server = try LocalServer { connection in
            guard let socket = LocalWebSocket(over: connection) else { return }
            socket.send(.bytes, [1])
            let piece = [UInt8](repeating: 0, count: inPieces ? 40_000 : 65_537)
            socket.send(.bytes, piece, isLast: !inPieces)
            if inPieces { socket.send(.rest, piece) }
            socket.send(.bytes, [2])
            connection.waitForEnd()
        }
        let events = await Self.events(of: try await socket(to: server))
        #expect(events == [.message(.bytes([1]))])
    }

    package func codeOfTheRelayComesAfterItsMessages(_ code: UInt16) async throws {
        let server = try LocalServer { connection in
            guard let socket = LocalWebSocket(over: connection) else { return }
            socket.send(.text, Array("last".utf8))
            socket.close(code)
            connection.waitForEnd()
        }
        let events = await Self.events(of: try await socket(to: server))
        #expect(events == [.message(.text("last")), .closed(code: code)])
    }

    package func droppedConnectionEndsWithoutACode() async throws {
        let server = try LocalServer { connection in
            LocalWebSocket(over: connection)?.send(.bytes, [1])
        }
        let events = await Self.events(of: try await socket(to: server))
        #expect(events == [.message(.bytes([1]))])
    }

    package func closeLetsAWaitingSenderGo() async throws {
        let (released, release) = AsyncStream.makeStream(of: Void.self)
        let server = try LocalServer { connection in
            guard LocalWebSocket(over: connection) != nil else { return }
            for _ in 0..<600 where !connection.isEnded { Thread.sleep(forTimeInterval: 0.1) }
        }
        let socket = try await socket(to: server)
        let sent = Mutex(0)
        let sending = Task {
            defer { release.finish() }
            let message = RelaySocketMessage.bytes([UInt8](repeating: 0, count: 60_000))
            while (try? await socket.send(message)) != nil { sent.withLock { $0 += 1 } }
        }
        var before = -1
        // Nobody reads: the messages the socket takes come to an end.
        while before != sent.withLock(\.self) {
            before = sent.withLock(\.self)
            try await Task.sleep(for: .milliseconds(500))
        }
        #expect(before < 1000)
        await socket.close()
        for await _ in released {}
        await sending.value
        #expect(await Self.events(of: socket).isEmpty)
        await #expect(throws: TransportClosed.self) { try await socket.send(.text("late")) }
    }

    package func refusedUpgradeTellsItsStatus() async throws {
        let answers: [(answer: String, failure: RelayDialFailure)] = [
            ("404 Not Found", .notUpgraded(status: 404, retryAfter: nil)),
            ("426 Upgrade Required", .notUpgraded(status: 426, retryAfter: nil)),
            ("302 Found\r\nLocation: /elsewhere", .notUpgraded(status: 302, retryAfter: nil)),
            ("429 Too Many Requests\r\nRetry-After: 60", .notUpgraded(status: 429, retryAfter: .seconds(60))),
            (
                "429 Too Many Requests\r\nRetry-After: 99999999999",
                .notUpgraded(status: 429, retryAfter: .seconds(3600))
            ),
        ]
        for (answer, failure) in answers {
            let server = try LocalServer { connection in
                guard connection.readHead() != nil else { return }
                connection.write("HTTP/1.1 \(answer)\r\nContent-Length: 0\r\n\r\n")
                connection.waitForEnd()
            }
            await #expect(throws: failure) { _ = try await socket(to: server) }
        }
    }

    package func answerToAnotherRequestIsRefused() async throws {
        let server = try LocalServer { connection in
            guard connection.readHead() != nil else { return }
            connection.write(
                "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                    + "Sec-WebSocket-Accept: AAAAAAAAAAAAAAAAAAAAAAAAAAA=\r\n\r\n"
            )
            connection.waitForEnd()
        }
        await #expect(throws: RelayDialFailure.unreachable) { _ = try await socket(to: server) }
    }

    package func silentServerIsGivenUp() async throws {
        let server = try LocalServer { $0.waitForEnd() }
        let request = Request(address: try address("localhost", server.port), limit: .seconds(1))
        await #expect(throws: RelayDialFailure.timedOut) { _ = try await open(request) }
        let tunnel = try LocalProxy(to: server.port)
        for port in [server.port, tunnel.port] {
            var request = Request(address: try address(Self.farHost, server.port), limit: .seconds(1))
            request.proxy = AgentProxy(address: "http://127.0.0.1:\(port)")
            await #expect(throws: RelayDialFailure.timedOut) { _ = try await open(request) }
        }
    }

    package func cancelledDialEndsAtOnce() async throws {
        let (taken, take) = AsyncStream.makeStream(of: Void.self)
        let server = try LocalServer { connection in
            take.yield()
            connection.waitForEnd()
            take.finish()
        }
        let request = Request(address: try address("localhost", server.port), limit: .seconds(3600))
        let dialling = Task { try await open(request) }
        var steps = taken.makeAsyncIterator()
        await steps.next()
        dialling.cancel()
        await #expect(throws: RelayDialFailure.cancelled) { _ = try await dialling.value }
        #expect(await steps.next() == nil)
    }

    package func dialCancelledBeforeItBeganEnds() async throws {
        let server = try LocalServer { $0.waitForEnd() }
        let request = Request(address: try address("localhost", server.port), limit: .seconds(3600))
        let dialling = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await open(request)
        }
        await #expect(throws: RelayDialFailure.cancelled) { _ = try await dialling.value }
    }

    package func messagesNobodyReadsEndTheSocket() async throws {
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        let server = try LocalServer { connection in
            guard let socket = LocalWebSocket(over: connection) else { return }
            let message = [UInt8](repeating: 0, count: 65_536)
            while socket.send(.bytes, message) {}
            end.finish()
        }
        let socket = try await socket(to: server)
        for await _ in ended {}
        #expect(await Self.events(of: socket) == [.overflowed])
        await #expect(throws: TransportClosed.self) { try await socket.send(.text("late")) }
    }

    package func nobodyListening() async throws {
        let request = Request(address: RelayAddress(host: "localhost", port: 1, isSecure: false))
        await #expect(throws: RelayDialFailure.unreachable) { _ = try await open(request) }
    }

    package func proxyOpensTheTunnel() async throws {
        let server = try LocalServer { connection in
            LocalWebSocket(over: connection)?.send(.bytes, [1])
            connection.waitForEnd()
        }
        let address = try address(Self.farHost, server.port)
        let credentials = "Basic " + Data("us er:p@ss:й".utf8).base64EncodedString()
        let proxy = try LocalProxy(authorization: credentials, to: address.port)
        let endpoint = "http://127.0.0.1:\(proxy.port)"
        var request = Request(address: address)
        request.proxy = AgentProxy(address: endpoint, user: "us er", password: "p@ss:й")
        let socket = try await open(request)
        for await event in socket.incoming {
            #expect(event == .message(.bytes([1])))
            break
        }
        await socket.close()
        #expect(proxy.heads.allSatisfy { $0.hasPrefix("CONNECT \(Self.farHost):\(address.port) HTTP/1.1\r\n") })

        request.proxy?.password = "wrong"
        await #expect(throws: RelayDialFailure.proxyRefused(status: 407)) { _ = try await open(request) }
        #expect(!proxy.heads.isEmpty)
    }

    package func proxyThatRefuses(tells failure: RelayDialFailure) async throws {
        let proxy = try LocalProxy(refusal: "502 Bad Gateway")
        var request = Request(address: try address(Self.farHost, 443))
        request.proxy = AgentProxy(address: "http://127.0.0.1:\(proxy.port)")
        await #expect(throws: failure) { _ = try await open(request) }
        #expect(!proxy.heads.isEmpty)
    }

    package func cutNetworkEndsTheSocket(byCheck: Bool) async throws {
        let pings = Mutex(0)
        let server = try LocalServer { connection in
            guard let socket = LocalWebSocket(over: connection) else { return }
            socket.send(.bytes, [1])
            while let (kind, bytes) = socket.next() {
                guard kind == .ping else { continue }
                socket.send(.pong, bytes)
                pings.withLock { $0 += 1 }
            }
        }
        let address = try address(Self.farHost, server.port)
        let proxy = try LocalProxy(to: address.port)
        var request = Request(address: address)
        request.proxy = AgentProxy(address: "http://127.0.0.1:\(proxy.port)")
        request.pulse = RelayPulse.Timing(
            interval: byCheck ? .seconds(3600) : .milliseconds(1500),
            patience: byCheck ? .seconds(1800) : .seconds(1)
        )
        let socket = try await open(request)
        var events = socket.incoming.makeAsyncIterator()
        #expect(await events.next() == .message(.bytes([1])))
        if byCheck { await socket.checkNow(within: .seconds(1)) }
        #expect(await eventually { pings.withLock(\.self) >= (byCheck ? 1 : 2) })
        try await socket.send(.text("still here"))
        proxy.cut()
        // The pong of the check before may come this late and pass for an answer to the next one.
        let checksUntilTheEnd = Task {
            while byCheck, !Task.isCancelled {
                await socket.checkNow(within: .seconds(1))
                try? await Task.sleep(for: .seconds(2))
            }
        }
        defer { checksUntilTheEnd.cancel() }
        #expect(await events.next() == nil)
        await #expect(throws: TransportClosed.self) { try await socket.send(.text("late")) }
    }
}
