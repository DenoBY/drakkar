import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

#if DEBUG
    @Suite(.hangGuard)
    struct AgentTerminalCallsTests {
        private static let pane = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"
        private let session = TerminalSessionID(rawValue: Self.pane)
        private let size = TerminalSize(cols: 49, rows: 40)

        private func connect(to host: InProcessHost, as peer: HostEngine.Peer) async throws
            -> HostClient
        {
            let client = HostClient(
                identity: HostClient.Identity(
                    build: host.identity.build,
                    client: ClientInfo(kind: .mac, id: "terminal", name: "Terminal"),
                    requiresExactBuild: true
                )
            )
            _ = try await client.connect(over: await host.engine.connectInMemory(as: peer))
            return client
        }

        private func start(on window: HostClient) async throws {
            var agent = HostSuites.TerminalConformanceTests.agent(["claude"])
            agent.placement = AgentPlacement(agentID: Self.pane, workspace: nil)
            guard case .direct = try await window.call(.agentStart, agent) else {
                Issue.record("A Mac's agent.start gave a session.")
                return
            }
        }

        private func attachOnceTheEngineIsTold(on client: HostClient) async throws -> TerminalScreen {
            try #require(
                await eventuallyRead { try await TerminalScreen.attach(session, resume: nil, size: size, on: client) }
            )
        }

        @Test func agentsTerminalOpensToAClientWithoutTabsUntilTheAgentEnds() async throws {
            let terminals = PlayedAgentTerminals()
            let host = InProcessHost(
                platform: RecordingPlatform(terminals: terminals),
                liveSessions: { AsyncStream { _ in } }
            )
            let (window, away) = (
                try await connect(to: host, as: .window), try await connect(to: host, as: .responder)
            )
            await #expect(throws: HostError.notFound) {
                try await TerminalScreen.attach(session, resume: nil, size: size, on: away)
            }
            try await start(on: window)
            let screen = try await attachOnceTheEngineIsTold(on: away)
            terminals.terminal.print("hello")
            #expect(await eventually { screen.text.contains("hello") })
            #expect(screen.gaps.isEmpty)
            let keyWithoutControl = "y"
            try screen.type(keyWithoutControl)
            await #expect(throws: HostError.refused(.notInControl)) {
                try await away.call(.terminalResize, TerminalResizeParams(sessionId: session, size: size))
            }
            await #expect(throws: HostError.notFound) {
                try await TerminalScreen.attach(session, resume: nil, size: size, on: window)
            }
            _ = try await window.call(
                .agentTurn,
                AgentTurnParams(agentID: Self.pane, fact: .exited(code: 0))
            )
            #expect(await eventually { screen.ended })
            #expect(terminals.terminal.acts.isEmpty)
            #expect(await eventually { terminals.terminal.copy?.isClosed == true })
        }

        @Test func clientThatGoesGivesTheTerminalBack() async throws {
            let terminals = PlayedAgentTerminals()
            let host = InProcessHost(
                platform: RecordingPlatform(terminals: terminals),
                liveSessions: { AsyncStream { _ in } }
            )
            let (window, away) = (
                try await connect(to: host, as: .window), try await connect(to: host, as: .responder)
            )
            try await start(on: window)
            let screen = try await attachOnceTheEngineIsTold(on: away)
            await away.disconnect()
            #expect(await eventually { terminals.terminal.copy?.isClosed == true })
            withExtendedLifetime(screen) {}
        }
    }
#endif
