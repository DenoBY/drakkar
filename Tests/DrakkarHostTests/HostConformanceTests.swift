import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

extension HostSuites {
    /// What every host does the same, whatever its machine and transport: each test runs against every
    /// ``HostKind``, the Linux ones on each machine.
    @Suite(HangGuard.linuxHost)
    struct HostConformanceTests {
        /// A client of the host's own build.
        func client(of host: any HostUnderTest) -> HostClient {
            HostClient(
                identity: HostClient.Identity(
                    build: host.identity.build,
                    client: ClientInfo(kind: .mac, id: "conformance", name: "Conformance"),
                    requiresExactBuild: true
                ),
                configuration: .linuxTests
            )
        }

        /// The first message the host sends after `json` on a new connection made without a handshake.
        func reply(to json: String, from host: any HostUnderTest) async throws -> RPCEnvelope {
            let connection = FrameConnection(
                transport: try await host.connect(),
                role: .client,
                configuration: HostClient.Configuration.linuxTests.connection
            )
            await connection.start()
            defer { Task { await connection.close() } }
            try connection.sendRPC(Array(json.utf8))
            var replies = connection.rpcMessages.makeAsyncIterator()
            let message = try #require(await replies.next())
            return try RPCEnvelope(json: message)
        }

        @Test(arguments: HostKind.allCases)
        func handshakeTellsWhoTheHostIs(kind: HostKind) async throws {
            let host = try kind.start()
            let client = client(of: host)
            let before = Timestamp(Date())
            let result = try await client.connect(over: try await host.connect())
            #expect(result.hostId == host.identity.hostId)
            #expect(result.build == host.identity.build)
            #expect(result.protocolVersion == ProtocolVersion.current)
            #expect(result.capabilities == Capability.current)
            #expect(["macos", "linux"].contains(result.os))
            #expect(["aarch64", "x86_64"].contains(result.arch))
            // Loose: the clocks of a client and a remote host may differ a little.
            #expect(abs(result.hostTime.rawValue - before.rawValue) < 60_000)
            #expect(await client.state == .connected(result, .compatible(capabilities: Capability.current)))
        }

        @Test(arguments: HostKind.allCases)
        func everyConnectionMeetsTheSameHost(kind: HostKind) async throws {
            let host = try kind.start()
            let first = try await client(of: host).connect(over: try await host.connect())
            let second = try await client(of: host).connect(over: try await host.connect())
            #expect(first.hostId == second.hostId)
        }

        /// A Mac's sandbox is the system's; a server tells what Claude Code's lacks, here everything: the machines of
        /// the tests have neither bubblewrap nor socat.
        @Test(arguments: HostKind.allCases)
        func checkTellsWhetherCommandsCanRun(kind: HostKind) async throws {
            let host = try kind.start()
            let client = client(of: host)
            try await client.connect(over: try await host.connect())
            let check = try await client.call(.hostCheck, Empty())
            switch kind {
            case .inProcess:
                #expect(check.sandbox == nil)
            case .linuxStdio:
                let sandbox = try #require(check.sandbox)
                #expect(!sandbox.bwrap && !sandbox.socat && !sandbox.isReady, "\(kind)")
            }
        }

        /// Settings › Machines tells the machine's system, whether systemd keeps the host there, its time zone, and
        /// how long the host is up: a Mac has launchd, the machines of the tests' Linux no systemd.
        @Test(arguments: HostKind.allCases)
        func checkTellsTheMachineAndTheHostsStart(kind: HostKind) async throws {
            let host = try kind.start()
            let client = client(of: host)
            try await client.connect(over: try await host.connect())
            let check = try await client.call(.hostCheck, Empty())
            // The host's own start: the same at each look while it runs.
            let started = try #require(check.startedAt)
            #expect(try await client.call(.hostCheck, Empty()).startedAt == started, "\(kind)")
            let machine = try #require(check.machine)
            switch kind {
            case .inProcess:
                // On macOS the app's own platform; on Linux the tests' platform, which tells only its zone.
                #if os(macOS)
                    #expect(machine.system?.hasPrefix("macOS ") == true)
                #endif
                #expect(machine.systemd == nil)
                #expect(machine.timeZone == TimeZone.current.identifier)
            case .linuxStdio:
                #expect(machine.system?.isEmpty == false, "\(kind)")
                #expect(machine.systemd == false, "\(kind)")
            }
        }

        @Test(arguments: HostKind.allCases)
        func hostAnswersPings(kind: HostKind) async throws {
            let host = try kind.start()
            let client = client(of: host)
            try await client.connect(over: try await host.connect())
            #expect(await eventually { await client.minRTT() != nil })
        }

        @Test(arguments: HostKind.allCases)
        func methodTheHostLacksIsAVersionMismatch(kind: HostKind) async throws {
            let host = try kind.start()
            let client = client(of: host)
            try await client.connect(over: try await host.connect())
            let missing = RPCMethod<Empty, Empty>("conformance.missing", changesState: false)
            await #expect(throws: HostError.versionMismatch) { try await client.call(missing, Empty()) }
        }

        @Test(arguments: HostKind.allCases)
        func callBeforeTheHandshakeIsRefused(kind: HostKind) async throws {
            let envelope = try await reply(
                to: #"{"jsonrpc":"2.0","id":7,"method":"conformance.missing","params":{}}"#,
                from: try kind.start()
            )
            guard case .failure(let id, let error) = envelope else {
                Issue.record("expected a failure, got \(envelope)")
                return
            }
            #expect(id == RequestID(rawValue: 7))
            #expect(error.hostError == .unauthorized)
        }

        @Test(arguments: HostKind.allCases)
        func unreadableMessageIsAnsweredWithoutAnID(kind: HostKind) async throws {
            let envelope = try await reply(to: "{", from: try kind.start())
            guard case .failure(let id, let error) = envelope else {
                Issue.record("expected a failure, got \(envelope)")
                return
            }
            #expect(id == nil)
            #expect(error.code == RPCErrorObject.parseError)
        }
    }
}
