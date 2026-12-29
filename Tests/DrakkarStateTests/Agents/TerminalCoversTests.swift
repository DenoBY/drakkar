#if DEBUG
    import DrakkarHost
    import DrakkarModel
    import DrakkarProtocol
    import DrakkarTestSupport
    import Foundation
    import Testing

    @testable import DrakkarState

    private struct ControlledMachine {
        let id = HostID(rawValue: UUID().uuidString)
        let agent = UUID().uuidString.lowercased()
        let terminals = PlayedAgentTerminals()
        let window: HostClient
        let away: HostClient
        private let host: LocalHost
        private let session: TerminalSessionID
        private static let size = TerminalSize(cols: 49, rows: 40)

        init(windowAs peer: HostEngine.Peer = .window) async throws {
            let hooks = EngineHookRelay()
            host = LocalHost.inProcess(hooks: hooks, terminals: terminals)
            let engine = try #require(hooks.engine.withLock { $0 })
            window = try await Self.connect(to: engine, as: peer)
            away = try await Self.connect(to: engine, as: .responder)
            session = TerminalSessionID(pane: agent)
            var start = AgentStartParams(
                agent: .claude,
                sessionID: agent,
                cwd: "/tmp",
                command: ["claude"],
                commandLine: "claude",
                environment: [:],
                size: TerminalSize(cols: 120, rows: 40)
            )
            start.placement = AgentPlacement(agentID: agent, workspace: nil)
            _ = try await window.call(.agentStart, start)
        }

        private static func connect(to engine: HostEngine, as peer: HostEngine.Peer) async throws -> HostClient {
            let client = HostClient(
                identity: HostClient.Identity(
                    build: engine.identity.build,
                    client: ClientInfo(kind: .mac, id: "covers", name: "Covers"),
                    requiresExactBuild: true
                )
            )
            _ = try await client.connect(over: await engine.connectInMemory(as: peer))
            return client
        }

        @discardableResult
        func controlFromAway() async throws -> UInt32 {
            let params = TerminalControlTakeParams(sessionId: session, size: Self.size)
            return try #require(
                await eventuallyRead { try await away.call(.terminalControlTake, params).control }
            )
        }

        var state: AgentTerminalState? {
            get async throws {
                for await delivery in window.follow([.terminals], afterLag: .fromSnapshots) {
                    guard case .snapshot(_, let snapshots) = delivery else { continue }
                    let states = try snapshots.first?.payload.decode([AgentTerminalState].self) ?? []
                    return states.first { $0.agentID == agent }
                }
                return nil
            }
        }
    }

    @MainActor
    @Suite(.hangGuard)
    struct TerminalCoversTests {
        private let limit = Latch()

        private func covers(over machines: ControlledMachine...) -> TerminalCovers {
            let covers = TerminalCovers(sleep: { [limit] _ in await limit.wait() })
            covers.follow(Dictionary(uniqueKeysWithValues: machines.map { ($0.id, $0.window) }))
            return covers
        }

        private func redraw(_ covers: TerminalCovers, of agent: String) -> Int? {
            if case .redrawing(let number) = covers.shown[agent]?.stage { number } else { nil }
        }

        @Test(arguments: [HostEngine.Peer.window, .socket])
        func terminalIsCoveredWhileADeviceControlsItAndUntilItIsDrawnAgain(window: HostEngine.Peer) async throws {
            let (machine, other) = (try await ControlledMachine(windowAs: window), try await ControlledMachine())
            let covers = covers(over: machine, other)
            try await machine.controlFromAway()
            #expect(await eventually { covers.shown[machine.agent]?.stage == .controlled })
            #expect(covers.shown[machine.agent]?.word == "iPhone")
            #expect(covers.shown[other.agent] == nil)

            covers.takeBack(agent: machine.agent, size: nil)
            #expect(covers.shown[machine.agent]?.stage == .takingBack)
            covers.takeBack(agent: machine.agent, size: nil)
            #expect(await eventually { redraw(covers, of: machine.agent) != nil })
            #expect(try await machine.state?.controller == nil)
            #expect(machine.terminals.terminal.holds == [TerminalSize(cols: 49, rows: 40), nil])
            covers.drawn(0, agent: machine.agent)
            #expect(covers.shown[machine.agent] != nil)
            covers.drawn(try #require(redraw(covers, of: machine.agent)), agent: machine.agent)
            #expect(covers.shown[machine.agent] == nil)

            try await machine.controlFromAway()
            #expect(await eventually { covers.shown[machine.agent]?.stage == .controlled })
            covers.stop()
        }

        @Test func deviceThatLeavesUncoversTheTerminalOnceDrawnOrAtTheLimit() async throws {
            let machine = try await ControlledMachine()
            let covers = covers(over: machine)
            try await machine.controlFromAway()
            #expect(await eventually { covers.shown[machine.agent]?.stage == .controlled })
            await machine.away.disconnect()
            #expect(await eventually { redraw(covers, of: machine.agent) != nil })
            limit.open()
            #expect(await eventually { covers.shown[machine.agent] == nil })
            covers.stop()
        }

        @Test func userIsNotKeptOutByAMachineThatDoesNotAnswer() async throws {
            let machine = try await ControlledMachine()
            let covers = covers(over: machine)
            try await machine.controlFromAway()
            #expect(await eventually { covers.shown[machine.agent]?.stage == .controlled })
            await machine.window.disconnect()
            covers.takeBack(agent: machine.agent, size: nil)
            limit.open()
            #expect(await eventually { covers.shown[machine.agent] == nil })
            covers.stop()
        }

        @Test func lateWordOfTheControlTheUserEndedCoversNothing() async throws {
            let machine = try await ControlledMachine()
            let covers = covers(over: machine)
            try await machine.controlFromAway()
            #expect(await eventually { covers.shown[machine.agent]?.stage == .controlled })
            var state = try #require(try await machine.state)
            covers.takeBack(agent: machine.agent, size: nil)
            covers.take(state, from: machine.id)
            #expect(covers.shown[machine.agent]?.stage == .takingBack)
            state.control += 100
            covers.take(state, from: machine.id)
            #expect(covers.shown[machine.agent]?.stage == .controlled)
            covers.stop()
        }

        @Test func machineThatIsGoneLeavesNoCover() async throws {
            let machine = try await ControlledMachine()
            let covers = covers(over: machine)
            try await machine.controlFromAway()
            #expect(await eventually { covers.shown[machine.agent]?.stage == .controlled })
            covers.follow([:])
            limit.open()
            #expect(await eventually { covers.shown[machine.agent] == nil })
            covers.stop()
        }
    }
#endif
