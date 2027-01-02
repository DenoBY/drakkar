#if canImport(DrakkarHostLinux) && DEBUG
    import DrakkarModel
    import DrakkarProtocol
    import DrakkarTestSupport
    import Foundation
    import Testing

    @testable import DrakkarHost
    @testable import DrakkarHostLinux

    extension HostSuites {
        @Suite(HangGuard.linuxHost)
        struct ServerAgentTerminalsTests {
            private static let pane = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"
            private static let device = HostEngine.Peer.device(HostEngine.DeviceID(rawValue: "one"))
            private static let away = TerminalSize(cols: 49, rows: 40)
            private static let window = TerminalSize(cols: 100, rows: 30)
            private static let program = """
                stty -echo; seq 1 200; n=0
                while read -r line; do
                n=$((n + 1))
                case $line in size) echo "$n: $(stty size)";; exit) exit;; *) echo "$n: got $line";; esac
                done
                """

            private struct Server {
                let sessions: SessionSupervisor
                let host: InProcessHost

                init(home: URL) async throws {
                    let folder = HostFolder(home: home.path)
                    try folder.ownProcesses().enroll()
                    sessions = SessionSupervisor(
                        folder: try folder.runFolder() + "/sessions",
                        oldFiles: folder.oldSessionFilesFolder,
                        log: .silent
                    )
                    var terminals = SessionTerminals(
                        folder: folder,
                        sessions: sessions,
                        pastes: nil,
                        log: .silent
                    )
                    terminals.hostProgram = try LinuxMachines.require("local").hostProgram
                    host = InProcessHost(
                        role: .server,
                        platform: RecordingPlatform(terminals: terminals),
                        liveSessions: { AsyncStream { _ in } }
                    )
                    await sessions.onNews { [engine = host.engine] in engine.queueTerminalNews($0) }
                    await sessions.refresh()
                    await host.engine.waitForQueued()
                }

                func client(_ peer: HostEngine.Peer) async throws -> HostClient {
                    try await MacWithDevices.client(of: host, as: peer)
                }

                func stop() async {
                    await host.engine.stop()
                    for session in await sessions.running {
                        guard let id = SessionID(session.sessionId.rawValue) else { continue }
                        await sessions.link(id)?.connection.close()
                    }
                }
            }

            private func start(on window: HostClient, home: URL) async throws -> TerminalSessionID {
                var agent = TerminalConformanceTests.agent(["sh", "-c", Self.program])
                agent.environment["HOME"] = home.path
                agent.placement = AgentPlacement(
                    agentID: Self.pane,
                    workspace: AgentWorkspace(project: "/tmp/project", folder: "/tmp/project/ws", id: "w")
                )
                guard case .session(let id) = try await window.call(.agentStart, agent) else {
                    throw FixtureError(description: "A server's agent.start gave no session.")
                }
                return id
            }

            private func seesNoShell(
                _ device: HostClient,
                besides agent: TerminalSessionID,
                openedBy window: HostClient,
                home: URL
            ) async throws {
                let params = TerminalOpenParams(
                    cwd: "/tmp",
                    command: ["cat"],
                    environment: ["HOME": home.path],
                    size: Self.window
                )
                guard case .session(let shell) = try await window.call(.terminalOpen, params) else {
                    throw FixtureError(description: "A server's terminal.open gave no session.")
                }
                #expect(try await Set(window.call(.terminalList, Empty()).map(\.sessionId)) == [agent, shell])
                #expect(try await device.call(.terminalList, Empty()).map(\.sessionId) == [agent])
                await #expect(throws: HostError.notFound) {
                    try await TerminalScreen.attach(shell, resume: nil, size: Self.away, on: device)
                }
                await #expect(throws: HostError.notFound) { try await take(shell, by: device) }
                await #expect(throws: HostError.notFound) {
                    try await device.call(.terminalSignal, TerminalSignalParams(sessionId: shell, signal: .kill))
                }
                _ = try await window.call(.terminalClose, TerminalCloseParams(sessionId: shell))
            }

            private func terminals(_ client: HostClient) async throws -> [AgentTerminalState] {
                try await client.snapshot(of: .terminals, as: [AgentTerminalState].self)
            }

            private func take(_ id: TerminalSessionID, by client: HostClient) async throws -> UInt32 {
                try await client.call(
                    .terminalControlTake,
                    TerminalControlTakeParams(sessionId: id, size: Self.away)
                ).control
            }

            @Test func clientWithoutTabsRunsTheTerminalOfAnAgentAcrossDaemons() async throws {
                let home = URL(filePath: "/tmp/dh-" + UUID().uuidString.prefix(8).lowercased())
                try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: home) }
                let server = try await Server(home: home)
                let (window, phone) = (try await server.client(.socket), try await server.client(Self.device))
                let id = try await start(on: window, home: home)
                let tab = try await TerminalScreen.attach(id, resume: nil, size: Self.window, on: window)
                #expect(await eventually { try await terminals(phone).map(\.sessionId) == [id] })
                try await seesNoShell(phone, besides: id, openedBy: window, home: home)

                let control = try await take(id, by: phone)
                let screen = try await TerminalScreen.attach(id, resume: nil, size: Self.window, on: phone)
                #expect(await eventually { screen.text.contains("200") })
                #expect(!screen.text.contains("\n7\r\n"))
                try screen.type("early\r")
                try screen.type("size\r", under: control)
                #expect(await eventually { screen.text.contains("1: 40 49") })
                #expect(await eventually { tab.text.contains("1: 40 49") })

                let wider = TerminalSize(cols: 60, rows: 20)
                _ = try await phone.call(
                    .terminalResize,
                    TerminalResizeParams(sessionId: id, size: wider, control: control)
                )
                _ = try await window.call(.terminalResize, TerminalResizeParams(sessionId: id, size: Self.window))
                #expect(await eventually { try await terminals(phone).first?.size == wider })
                try screen.type("size\r", under: control)
                #expect(await eventually { screen.text.contains("2: 20 60") })
                let history = TerminalSnapshotParams(sessionId: id, streamId: screen.streamId)
                _ = try await phone.call(.terminalSnapshot, history)
                #expect(await eventually { screen.text.contains("\n7\r\n") })
                #expect(screen.gaps.isEmpty)

                await server.stop()
                #expect(await eventually { screen.ended })
                let next = try await Server(home: home)
                let (nextWindow, back) = (try await next.client(.socket), try await next.client(Self.device))
                #expect(try await terminals(back).map(\.agentID) == [Self.pane])
                let state = try #require(try await terminals(back).first)
                #expect(state.sessionId == id && state.controller == nil)
                let record = try #require(try await back.snapshot(of: .agents, as: [AgentRecord].self).first)
                #expect(record.terminal == id && record.workspace?.folder == "/tmp/project/ws")
                let again = try await TerminalScreen.attach(id, resume: nil, size: Self.window, on: back)
                #expect(await eventually { again.text.contains("2: 20 60") })
                let nextTab = try await TerminalScreen.attach(id, resume: nil, size: Self.window, on: nextWindow)
                try nextTab.type("size\r")
                #expect(await eventually { again.text.contains("3: 30 100") })

                let retaken = try await take(id, by: back)
                try again.type("size\r", under: retaken)
                #expect(await eventually { again.text.contains("4: 40 49") })
                await back.disconnect()
                #expect(await eventually { nextTab.snapshots == 2 })
                try nextTab.type("size\r")
                #expect(await eventually { nextTab.text.contains("5: 30 100") })

                try nextTab.type("exit\r")
                #expect(await eventually { nextTab.ended })
                #expect(await eventually { try await terminals(nextWindow).isEmpty })
                await next.stop()
                withExtendedLifetime(tab) {}
            }
        }
    }
#endif
