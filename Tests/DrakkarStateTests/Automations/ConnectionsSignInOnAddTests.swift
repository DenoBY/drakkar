import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Network
import Synchronization
import Testing

@testable import DrakkarState

/// An MCP server on 127.0.0.1 that answers every request with 401, as one asking for a sign-in does; an answer waits
/// for `hold` while it is closed.
nonisolated private final class SignInAskingServer: Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "dev.drakkar.tests.sign-in-asking")
    private let received = Received()
    let hold = Latch(isOpen: true)

    private final class Received: Sendable {
        let count = Mutex(0)
    }

    /// How many requests came.
    var requests: Int { received.count.withLock { $0 } }
    var url: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)/mcp" }

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        let (queue, received, hold) = (queue, received, hold)
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Self.read(connection, into: Data()) {
                received.count.withLock { $0 += 1 }
                Task {
                    await hold.wait()
                    let answer = "HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    connection.send(
                        content: Data(answer.utf8),
                        completion: .contentProcessed { _ in connection.cancel() }
                    )
                }
            }
        }
        let listener = listener
        let started = Mutex(false)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            listener.stateUpdateHandler = { state in
                let result: Result<Void, any Error>
                switch state {
                case .ready: result = .success(())
                case .failed(let error): result = .failure(error)
                default: return
                }
                let isFirst = started.withLock { was in
                    let isFirst = !was
                    was = true
                    return isFirst
                }
                if isFirst { continuation.resume(with: result) }
            }
            listener.start(queue: queue)
        }
    }

    deinit {
        listener.cancel()
    }

    /// Reads until the head and the body as long as its `Content-Length` are in.
    private static func read(_ connection: NWConnection, into data: Data, then done: @escaping @Sendable () -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { chunk, _, isComplete, error in
            var data = data
            if let chunk { data.append(chunk) }
            if isWhole(data) {
                done()
            } else if !isComplete, error == nil {
                read(connection, into: data, then: done)
            } else {
                connection.cancel()
            }
        }
    }

    private static func isWhole(_ data: Data) -> Bool {
        guard let end = data.firstRange(of: Data("\r\n\r\n".utf8)),
            let head = String(bytes: data[data.startIndex..<end.lowerBound], encoding: .utf8)
        else { return false }
        let length =
            head.components(separatedBy: "\r\n").lazy.compactMap { line -> Int? in
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, parts[0].lowercased() == "content-length" else { return nil }
                return Int(parts[1].trimmingCharacters(in: .whitespaces))
            }.first ?? 0
        return data[end.upperBound...].count >= length
    }
}

/// An HTTP MCP server without a key of its own is tested by itself as the user adds or allows it, so that SIGN-IN
/// shows at once; Add connection's test of one that asks for a sign-in is no failure.
@MainActor
@Suite(.hangGuard)
struct ConnectionsSignInOnAddTests {
    private struct Setup {
        let fixture: AutomationsFixture
        let server: SignInAskingServer

        var connections: ConnectionsStore { fixture.connections }

        func open(_ name: String) -> Connection {
            Connection(name: name, kind: .mcpHTTP(MCPHTTPServer(url: server.url)))
        }

        func keyed(_ name: String) -> Connection {
            Connection(
                name: name,
                kind: .mcpHTTP(MCPHTTPServer(url: server.url, headers: ["Authorization": "Bearer ${KEYED_KEY}"]))
            )
        }

        func asksSignIn(_ name: String) -> Bool {
            if case .failed(let failure) = connections.testing.states[name] {
                failure.cause == .needsSignIn
            } else {
                false
            }
        }
    }

    private func setup() async throws -> Setup {
        let fixture = try AutomationsFixture(signIns: FakeSignIns(), testLimit: .seconds(600))
        _ = await fixture.harness.open()
        return Setup(fixture: fixture, server: try await SignInAskingServer())
    }

    @Test func addingAServerWithoutAKeyTestsItAndShowsSignIn() async throws {
        let setup = try await setup()
        let connections = setup.connections

        #expect(try await connections.add([.init(setup.open("tracker"))]) { true })
        #expect(connections.testing.states["tracker"] == .running)
        #expect(await eventually { setup.asksSignIn("tracker") })
        #expect(connections.signIns.showsGroup(of: "tracker"))
        #expect(connections.signIns.rows(of: "tracker").first?.action == .signIn)
        connections.stop()
    }

    @Test func allowTestsAServerWithoutAKey() async throws {
        let setup = try await setup()
        let connections = setup.connections
        let config = ConnectionsConfig(folder: setup.fixture.support, keychain: setup.fixture.keychain)
        try await config.editFile(setup.open("tracker"))
        await connections.refresh()
        let entry = try #require(connections.entry(named: "tracker"))
        #expect(entry.allowed == nil)
        #expect(connections.testing.states["tracker"] == nil)

        try await connections.allow("tracker", shown: entry.current)
        #expect(await eventually { setup.asksSignIn("tracker") })
        #expect(connections.signIns.showsGroup(of: "tracker"))
        connections.stop()
    }

    @Test func aTestUnderWayIsNotStartedAgainByAllow() async throws {
        let setup = try await setup()
        let connections = setup.connections
        try await connections.save(setup.open("tracker"), replacing: nil)
        let config = ConnectionsConfig(folder: setup.fixture.support, keychain: setup.fixture.keychain)
        var changed = setup.open("tracker")
        changed.kind = .mcpHTTP(MCPHTTPServer(url: setup.server.url + "?v=2"))
        try await config.editFile(changed)
        await connections.refresh()
        setup.server.hold.close()
        connections.testing.test("tracker")
        #expect(await eventually { setup.server.requests == 1 })

        try await connections.allow("tracker", shown: try #require(connections.entry(named: "tracker")).current)
        setup.server.hold.open()
        #expect(await eventually { setup.asksSignIn("tracker") })
        #expect(setup.server.requests == 1)
        connections.stop()
    }

    @Test func aServerWithItsOwnKeyAndAStdioServerAreNotTestedOnAdd() async throws {
        let setup = try await setup()
        let connections = setup.connections
        let stdio = Connection(name: "logs", kind: .mcpStdio(MCPStdioServer(command: "/usr/bin/true")))

        let additions: [ConnectionsStore.Addition] = [
            .init(setup.keyed("keyed"), values: ["KEYED_KEY": "secret"]), .init(stdio),
        ]
        #expect(try await connections.add(additions) { true })
        #expect(connections.testing.states["keyed"] == nil)
        #expect(connections.testing.states["logs"] == nil)
        #expect(setup.server.requests == 0)
        connections.stop()
    }

    @Test func addConnectionsTestOfAServerAskingForASignInIsNoFailure() async throws {
        let setup = try await setup()
        let connections = setup.connections

        let open = await connections.testing.test(.mcp([setup.open("tracker")], values: [:]))
        #expect(open.state == .passed(.needsSignIn))
        #expect(ConnectionTestPass.needsSignIn.words == "Needs sign-in — sign in after adding")

        let keyed = await connections.testing.test(.mcp([setup.keyed("keyed")], values: ["KEYED_KEY": "secret"]))
        let refused: ConnectionFailure? = if case .failed(let failure) = keyed.state { failure } else { nil }
        #expect(refused?.cause == .keyNotAccepted)
        connections.stop()
    }
}
