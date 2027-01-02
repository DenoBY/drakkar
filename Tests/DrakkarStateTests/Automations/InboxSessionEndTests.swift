import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

@Suite(.hangGuard, .serialized)
@MainActor
struct InboxSessionEndTests {
    private static let limit: TimeInterval = 600

    private static func timings() -> AgentTurnTimings { .harness(checkInterval: .milliseconds(20)) }

    // MARK: - This Mac

    private struct Mac {
        let fixture: AutomationsFixture
        let item: InboxItem
        let session = UUID().uuidString.lowercased()

        var app: AppStore { fixture.app }
        var panes: InboxPanes { app.inboxPanes }
        var pane: PaneModel? { panes.pane(ofItem: item.id) }

        @MainActor
        init(startGrace: Duration? = nil, isReport: Bool = false) async throws {
            var timings = InboxSessionEndTests.timings()
            timings.startGrace = startGrace
            fixture = try AutomationsFixture(turns: timings)
            _ = await fixture.harness.open()
            fixture.inbox.screenOpened()
            var item = try fixture.question(of: try await fixture.create(), session: session)
            if isReport {
                item.kind = .report(plan: [], startedTasks: [])
                try fixture.folder.write(item)
            }
            self.item = item
            await fixture.inbox.reload()
            fixture.inbox.select(item.id)
            fixture.harness.clock.date = Date()
        }

        @MainActor
        func goOn() async throws -> PaneModel {
            #expect(await panes.open(item.id) == nil)
            let pane = try #require(pane)
            #expect(await eventually { pane.command != nil })
            app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
            return pane
        }

        @MainActor
        func turn(of pane: PaneModel) async {
            for name in [ClaudeHookEvent.Name.userPromptSubmit, .stop] {
                app.handle(ClaudeHookEvent(name: name, sessionID: session, agentID: pane.agentID))
            }
            await fixture.harness.noticesTold()
        }

        @MainActor
        func pass(_ seconds: TimeInterval = InboxSessionEndTests.limit) {
            fixture.harness.clock.date += seconds
        }

        @MainActor
        func staysPastItsTime() async -> Bool {
            for _ in 0..<3 {
                pass()
                await fixture.harness.noticesTold()
                try? await Task.sleep(for: .milliseconds(60))
            }
            return pane != nil
        }

        @MainActor
        func hostKnows(_ pane: PaneModel, isInSight: Bool) async -> Bool {
            let agentID = pane.agentID
            let engine = fixture.harness.hooks.engine.withLock { $0 }
            return await eventually {
                await engine?.isolated {
                    let views = $0.idleEnds.views
                    return views.isInSight(agentID) == isInSight && !views.hasUnsentText(agentID)
                } == true
            }
        }

        @MainActor
        var saysSessionEnded: Bool { InboxSessionEndTests.saysSessionEnded(app) }
    }

    private static func saysSessionEnded(_ app: AppStore) -> Bool {
        app.noticeCenter.firstNotice { content in
            if case .message(let message) = content { return message.title == "Session ended" }
            return false
        } != nil
    }

    @Test("Out of sight for its time, the terminal closes without a word; the next Continue resumes the same session")
    func closesAndResumes() async throws {
        let mac = try await Mac()
        let pane = try await mac.goOn()
        #expect(mac.app.agentRuns.agentPlacement(of: pane).inboxItem == mac.item.id)
        #expect(pane.command?.command?.contains("--resume \(mac.session)") == true)
        await mac.turn(of: pane)
        #expect(await mac.hostKnows(pane, isInSight: true))
        mac.panes.showCard(ofItem: mac.item.id)
        #expect(await mac.hostKnows(pane, isInSight: false))
        mac.pass()
        #expect(await eventually { mac.pane == nil })
        #expect(await eventually { await mac.fixture.harness.hostTurn(of: pane) == nil })
        #expect(!mac.saysSessionEnded)
        #expect(mac.fixture.inbox.item(mac.item.id) != nil)
        mac.panes.paneExited(pane, code: 129)
        #expect(!mac.saysSessionEnded)

        let next = try await mac.goOn()
        #expect(next !== pane)
        #expect(next.command?.command?.contains("--resume \(mac.session)") == true)
        #expect(next.command?.command?.contains("--fork-session") == false)
    }

    @Test("What Claude asks before its session starts marks the item and the rail until it is answered")
    func startAsks() async throws {
        let mac = try await Mac(startGrace: .milliseconds(50), isReport: true)
        let inbox = mac.fixture.inbox
        inbox.markSeen(mac.item.id)
        #expect(inbox.askingCount == 0)
        #expect(await mac.panes.open(mac.item.id) == nil)
        let pane = try #require(mac.pane)
        #expect(await eventually { mac.panes.state(ofItem: mac.item.id) == .needsYou })
        #expect(pane.isStarting && pane.displayStatus == .needsYou && pane.statusWord == "needs you")
        #expect(inbox.askingCount == 1)

        let started = ClaudeHookEvent(name: .sessionStart, sessionID: mac.session, agentID: pane.agentID)
        mac.app.handle(started)
        #expect(mac.panes.state(ofItem: mac.item.id) == .idle && inbox.askingCount == 0)
    }

    @Test("In front of the user, and with text not sent, the terminal stays; another row, a prompt let it go")
    func windowKeeps() async throws {
        let mac = try await Mac()
        let pane = try await mac.goOn()
        await mac.turn(of: pane)
        #expect(await mac.staysPastItsTime())

        pane.noteTextEntered()
        mac.app.appWindows.isActive = false
        #expect(await mac.staysPastItsTime())

        await mac.turn(of: pane)
        #expect(!pane.hasUnsentText)
        #expect(await mac.hostKnows(pane, isInSight: false))
        mac.pass()
        #expect(await eventually { mac.pane == nil })
    }

    @Test("The window looks again before it closes: what the host did not hear of yet keeps the terminal")
    func windowLooksAgain() async throws {
        let mac = try await Mac()
        let pane = try await mac.goOn()
        await mac.turn(of: pane)
        let lapsed = AgentTurnFact.idleLapsed(isEnded: false)
        mac.app.agentRuns.take(lapsed, ofAgent: pane.agentID)
        #expect(mac.pane === pane)
        mac.panes.showCard(ofItem: mac.item.id)
        pane.noteTextEntered()
        mac.app.agentRuns.take(lapsed, ofAgent: pane.agentID)
        #expect(mac.pane === pane)
        pane.textSent()
        mac.app.agentRuns.take(lapsed, ofAgent: pane.agentID)
        #expect(mac.pane == nil)
    }

    @Test("Keys that answer the agent's question are no text left in it")
    func answersAreNoText() async throws {
        let mac = try await Mac()
        let pane = try await mac.goOn()
        mac.app.handle(
            ClaudeHookEvent(name: .permissionRequest, sessionID: mac.session, agentID: pane.agentID, toolName: "Bash")
        )
        pane.noteTextEntered()
        #expect(!pane.hasUnsentText)
    }

    @Test("A tab's agent and Scratch's are never closed, whatever a host tells")
    func othersStay() async throws {
        let mac = try await Mac()
        let project = try #require(mac.app.appWindows.projects.first)
        let tab = project.tabState.addTab(in: project.main.path, kind: .claude, start: .new())
        let agentID = try #require(await mac.fixture.harness.scratchAgent())
        let pane = try #require(tab.agentPane)
        for id in [pane.agentID, agentID] {
            for isEnded in [false, true] { mac.app.agentRuns.take(.idleLapsed(isEnded: isEnded), ofAgent: id) }
        }
        #expect(project.tabs.contains { $0 === tab } && tab.agentPane === pane)
        #expect(mac.app.scratch.activeTab?.pane?.agentID == agentID)
    }

    // MARK: - A server

    private struct Server {
        let harness: Harness
        let server: PlaceStoresTests.Server
        let hooks = EngineHookRelay()
        let clock = TaskClock()
        let item = UUID()
        let session = UUID().uuidString.lowercased()
        let pane: PaneModel

        var panes: InboxPanes { harness.store.inboxPanes }
        var isShown: Bool { panes.pane(ofItem: item) != nil }

        @MainActor
        init() async throws {
            let clock = clock
            var timings = InboxSessionEndTests.timings()
            timings.now = { clock.date }
            clock.date = Date()
            server = PlaceStoresTests.Server(
                workspaces: [],
                hooks: hooks,
                turns: timings,
                connections: ConnectionStore(folder: nil, log: DrakkarLog.silent)
            )
            harness = Harness(
                supportFolder: URL(filePath: "/support/", directoryHint: .isDirectory),
                servers: server.parts
            )
            let project = await harness.open()
            let result = try await server.add(to: harness, project: project)
            server.answers(harness, result)
            let session = InboxContinuation(
                itemID: item,
                sessionID: session,
                automation: Automation(id: UUID(), name: "Night logs"),
                folder: URL(filePath: "/home/dev/.drakkar-host/automations/logs/", directoryHint: .isDirectory),
                server: result.hostId
            )
            harness.store.inboxPanes.startOnServer(session, result.hostId, through: server.client)
            let pane = try #require(harness.store.inboxPanes.pane(ofItem: item))
            self.pane = pane
            // The in-process host launches no agent: once it refused, the test starts one there and shows its session.
            #expect(await eventually { pane.status == .error })
            try await start()
        }

        @MainActor
        private func start() async throws {
            let params = AgentStartParams(
                agent: .claude,
                sessionID: session,
                cwd: "/",
                command: ["claude"],
                commandLine: "claude",
                environment: [:],
                size: TerminalSize(cols: 80, rows: 24),
                placement: AgentPlacement(agentID: pane.agentID, workspace: nil),
                endsWhenIdle: true
            )
            let callsAfterTheFailedLaunch = harness.store.serverAgents.placements(of: pane)
            guard case .session(let id) = try await callsAfterTheFailedLaunch.start(params) else { return }
            pane.serverSession = ServerSession(id: id, client: server.client)
            pane.command = PaneCommand(command: "attach", directory: URL(filePath: "/"))
            for hook in [#""UserPromptSubmit","prompt":"go on""#, #""Stop","last_assistant_message":"Done.""#] {
                let body = #"{"session_id":"\#(session)","cwd":"/","hook_event_name":\#(hook)}"#
                _ = await hooks.receiveHook(Data(body.utf8), of: .claude, agentID: pane.agentID)
            }
            let pane = pane
            #expect(await eventually { pane.status == .done })
        }

        @MainActor
        func passItsTime() async {
            // The host counts the time from the moment it takes the window for gone.
            #expect(await eventually { await hostHasNoWindow })
            clock.date += InboxSessionEndTests.limit
            #expect(await eventually { server.terminals.closed.withLock { !$0.isEmpty } })
        }

        @MainActor
        func reconnect() async throws {
            try await server.client.connect(over: await server.host.connect())
        }

        @MainActor
        var hostSeesIt: Bool {
            get async {
                let agentID = pane.agentID
                return await hooks.engine.withLock { $0 }?.isolated { $0.idleEnds.views.isInSight(agentID) } == true
            }
        }

        @MainActor
        private var hostHasNoWindow: Bool {
            get async {
                let agentID = pane.agentID
                return await hooks.engine.withLock { $0 }?.isolated {
                    $0.connectionCount == 0 && !$0.idleEnds.views.isInSight(agentID)
                } == true
            }
        }

        @MainActor
        var forgotten: Bool {
            get async {
                let asked = AgentIdleEndParams(agentID: pane.agentID)
                return (try? await server.client.call(.agentIdleEnd, asked).isIdleEnd) == false
            }
        }
    }

    @Test("The server ended it while the Mac was away: the fact comes first, then the terminal's end; nothing is said")
    func factBeforeExit() async throws {
        let stand = try await Server()
        stand.panes.showCard(ofItem: stand.item)
        await stand.server.client.disconnect()
        await stand.passItsTime()
        #expect(stand.isShown)
        try await stand.reconnect()
        #expect(await eventually { !stand.isShown })
        stand.panes.paneExited(stand.pane, code: 0)
        #expect(await eventually { await stand.forgotten })
        #expect(!Self.saysSessionEnded(stand.harness.store))
        await stand.server.client.disconnect()
    }

    @Test("The terminal's end comes first, the server unreachable: the window waits for its word and says nothing")
    func exitBeforeFact() async throws {
        let stand = try await Server()
        stand.panes.showCard(ofItem: stand.item)
        await stand.server.client.disconnect()
        await stand.passItsTime()
        stand.panes.paneExited(stand.pane, code: 0)
        #expect(!stand.isShown)
        #expect(stand.panes.serverPanes.count == 1)
        try await stand.reconnect()
        #expect(await eventually { stand.panes.serverPanes.isEmpty })
        #expect(!Self.saysSessionEnded(stand.harness.store))
        #expect(await eventually { await stand.forgotten })
        await stand.server.client.disconnect()
    }

    @Test("A session the user ended on a server says so")
    func userEnds() async throws {
        let stand = try await Server()
        stand.panes.paneExited(stand.pane, code: 0)
        #expect(!stand.isShown)
        #expect(await eventually { Self.saysSessionEnded(stand.harness.store) })
        #expect(stand.server.terminals.closed.withLock { $0.isEmpty })
        await stand.server.client.disconnect()
    }

    @Test("Each connection tells the server anew what the window shows: its session in front of the user stays")
    func toldAgain() async throws {
        let stand = try await Server()
        let store = stand.harness.store
        store.inbox.screenOpened()
        store.inbox.select(stand.item)
        #expect(await eventually { await stand.hostSeesIt })
        await stand.server.client.disconnect()
        #expect(await eventually { await !stand.hostSeesIt })
        try await stand.reconnect()
        #expect(await eventually { await stand.hostSeesIt })
        await stand.server.client.disconnect()
    }
}
