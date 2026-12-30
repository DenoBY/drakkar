import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

@MainActor
@Suite(.hangGuard, .serialized)
struct WindowAppliesTests {
    private typealias Begin = WorkspaceToolApply.BeginAgent
    private static let notes = URL(filePath: "/notes/", directoryHint: .isDirectory)

    private struct Mac {
        let harness: Harness
        let project: ProjectStore
        let engine: HostEngine

        var app: AppStore { harness.store }
        var scratch: ScratchStore { harness.store.scratch }

        @MainActor
        init(_ harness: Harness) async throws {
            self.harness = harness
            project = await harness.open()
            let engine = try #require(harness.hooks.engine.withLock { $0 })
            self.engine = engine
            #expect(await eventually { await engine.windowClient != nil })
        }

        @MainActor
        init(
            repository: FakeRepository = FakeRepository(),
            root: URL? = nil,
            scratch: ScratchState? = nil
        ) async throws {
            let harness = Harness(
                repository: repository,
                root: root,
                writeHookSettings: { _ in
                    ClaudeLaunchFiles(
                        settings: URL(filePath: "/hooks.json"),
                        cleanSettings: URL(filePath: "/hooks-clean.json")
                    )
                },
                supportFolder: URL(filePath: "/support/", directoryHint: .isDirectory)
            )
            if let scratch { harness.appState.saved.withLock { $0 = AppState(scratch: scratch) } }
            harness.files.add(WindowAppliesTests.notes, .folder)
            try await self.init(harness)
        }

        @MainActor
        func ask(_ apply: WorkspaceToolApply) async throws -> WorkspaceToolApplied.Outcome {
            let word = await engine.isolated { await $0.toolApplies.ask(apply, on: $0) }
            guard case .told(let outcome) = word else {
                Issue.record("The window told nothing: \(word)")
                throw CancellationError()
            }
            return outcome
        }

        @MainActor
        func begin(
            _ place: WorkspaceToolApply.BeginAgent.Place,
            agent: AgentKind? = nil,
            model: String? = nil,
            text: String? = nil
        ) async throws -> WorkspaceToolApplied.BegunInWindow {
            let outcome = try await outcome(place, agent: agent, model: model, text: text)
            guard case .agentBegun(let begun) = outcome else {
                Issue.record("No agent began: \(outcome)")
                throw CancellationError()
            }
            return begun
        }

        @MainActor
        func outcome(
            _ place: WorkspaceToolApply.BeginAgent.Place,
            agent: AgentKind? = nil,
            model: String? = nil,
            text: String? = nil,
            device: String? = nil
        ) async throws -> WorkspaceToolApplied.Outcome {
            let begin = WorkspaceToolApply.BeginAgent(
                id: UUID(),
                place: place,
                agent: agent,
                model: model,
                text: text,
                device: device
            )
            return try await ask(.beginAgent(begin))
        }

        @MainActor
        func close(_ agentID: String?) async throws -> WorkspaceToolApplied.Outcome {
            let close = WorkspaceToolApply.CloseChat(id: UUID(), agentID: try #require(agentID))
            return try await ask(.closeChat(close))
        }

        @MainActor
        func pane(_ agentID: String?) throws -> PaneModel {
            let agentID = try #require(agentID)
            return try #require(app.agentRuns.runningAgent(agentID)?.pane)
        }
    }

    private static func summary(_ id: String, in cwd: URL) -> SessionSummary {
        SessionSummary(
            id: id,
            agent: .claude,
            cwd: cwd,
            title: "Fix the form",
            titleSource: .generated,
            branch: "main",
            messageCount: 4,
            startedAt: nil,
            updatedAt: Date(),
            isHeadless: false,
            transcript: URL(filePath: "/t/\(id).jsonl")
        )
    }

    private static func refusal(_ outcome: WorkspaceToolApplied.Outcome) throws -> AgentBeginRefusal {
        guard case .agentNotBegun(let refusal) = outcome else {
            Issue.record("Not refused: \(outcome)")
            throw CancellationError()
        }
        return refusal
    }

    @Test("A chat in main starts on its text and model in a tab behind the one in front; Restart takes no model again")
    func folder() async throws {
        let mac = try await Mac()
        let shown = mac.project.tabState.newTab(.shell)
        let begun = try await mac.begin(
            .folder(mac.harness.root, project: mac.harness.root),
            model: "opus",
            text: "Fix the form"
        )
        let pane = try mac.pane(begun.agentID)
        #expect(begun.name == "main" && begun.folder == mac.project.main.path)
        #expect(mac.project.activeTabID == shown.id)
        #expect(mac.project.mainTabs.count == 2)
        #expect(await eventually { pane.command != nil })
        let command = try #require(pane.command?.command)
        #expect(command.contains("--model opus") && command.hasSuffix(" -- 'Fix the form'"), "\(command)")

        mac.project.panePrograms.paneExited(pane, code: 1)
        let generation = pane.generation
        mac.project.panePrograms.restart(pane)
        #expect(await eventually { pane.generation > generation })
        #expect(pane.command?.command?.contains("--model") == false)
    }

    @Test("A chat without a text starts a new session in the workspace")
    func workspaceFolder() async throws {
        let mac = try await Mac(repository: FakeRepository(workspaces: ["ws-1"]))
        let workspace = try #require(mac.project.workspaces.first)
        let begun = try await mac.begin(.folder(workspace.path, project: mac.harness.root))
        let pane = try mac.pane(begun.agentID)
        #expect(mac.project.tabs(for: workspace).first?.agentPane === pane)
        #expect(await eventually { pane.command?.command?.contains("--session-id") == true })
    }

    @Test("A project closed on the Mac and an agent not installed refuse with what to do")
    func refusals() async throws {
        let mac = try await Mac()
        let gone = URL(filePath: "/projects/shop/", directoryHint: .isDirectory)
        let closed = try Self.refusal(await mac.outcome(.folder(gone, project: gone)))
        #expect(closed == AgentBeginRefusal(.projectClosed, "shop is closed. Open it in Drakkar on your Mac."))

        mac.harness.locator.missing.withLock { $0 = true }
        let places: [Begin.Place] = [
            .scratch, .folder(mac.harness.root, project: mac.harness.root),
            .newWorkspace(project: mac.harness.root, name: "form", backlogTask: nil),
        ]
        for place in places {
            #expect(try Self.refusal(await mac.outcome(place, text: "Go")).reason == .agentNotReady)
        }
        #expect(mac.scratch.tabs.isEmpty && mac.project.tabs.isEmpty && mac.project.workspaces.isEmpty)
    }

    @Test("What a removed device asked for opens nothing")
    func removedDevice() async throws {
        let mac = try await Mac()
        let (app, engine) = (mac.app, mac.engine)
        #expect(
            await eventually {
                await engine.isolated { $0.publish(.devices(DevicesState()), key: "") }
                return app.devices.isRemoved("one")
            }
        )
        for place in [Begin.Place.scratch, .folder(mac.harness.root, project: mac.harness.root)] {
            #expect(try Self.refusal(await mac.outcome(place, text: "Go", device: "one")).reason == .notStarted)
        }
        #expect(mac.scratch.tabs.isEmpty && mac.project.tabs.isEmpty)
    }

    @Test(
        "A new workspace takes a number when its name is taken, the backlog task and the model; no notice tells of it"
    )
    func newWorkspace() async throws {
        let mac = try await Mac()
        let shown = mac.project.tabState.newTab(.shell)
        let notices = mac.app.noticeCenter.history.count
        let backlog = try #require(mac.project.rootBacklog)
        await backlog.load()
        let task = try backlog.add(title: "Login form")
        mac.project.creations.reservedChildNames = ["login-form"]
        let place = Begin.Place.newWorkspace(project: mac.harness.root, name: "Login form", backlogTask: task.number)
        let begun = try await mac.begin(place, model: "opus", text: "Build it")
        #expect(begun.name == "login-form-2" && begun.agentID == nil && !begun.waitsForSetup)

        #expect(await eventually { !mac.project.workspaces.isEmpty })
        let workspace = try #require(mac.project.workspaces.first { $0.path == begun.folder })
        #expect(backlog.task(task.number)?.link == mac.project.backlogLink(of: workspace))
        #expect(await eventually { mac.project.tabState.tab(for: workspace)?.agentPane?.command != nil })
        let command = try #require(mac.project.tabState.tab(for: workspace)?.agentPane?.command?.command)
        #expect(command.contains("--model opus") && command.hasSuffix(" -- 'Build it'"), "\(command)")
        #expect(mac.project.activeTabID == shown.id)
        #expect(mac.app.noticeCenter.history.count == notices)
    }

    @Test("A setup that waits for the user is told at once; the model reaches the agent after it")
    func waitingSetup() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-begins-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"setup": "make up"}"#.utf8).write(to: folder.appending(path: "workspace.json"))
        let mac = try await Mac(root: root)
        let commands = try #require(mac.project.settings.snapshot().repositoryCommands)
        mac.harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }

        let place = Begin.Place.newWorkspace(project: root, name: "form", backlogTask: nil)
        let begun = try await mac.begin(place, model: "opus", text: "Build it")
        #expect(begun.waitsForSetup)
        #expect(await eventually { mac.project.setups.approval != nil })
        await mac.project.setups.approveSetup(hash: try #require(mac.project.setups.approval).hash)
        let workspace = try #require(mac.project.workspaces.first)
        #expect(await eventually { mac.project.tabState.tab(for: workspace)?.agentPane?.command != nil })
        let command = mac.project.tabState.tab(for: workspace)?.agentPane?.command?.command
        #expect(command?.contains("--model opus") == true)
    }

    @Test("A Scratch chat starts on its text behind the tab in front, with the window left as it was")
    func scratch() async throws {
        let mac = try await Mac()
        mac.scratch.show()
        let shown = try #require(mac.scratch.activeTab)
        mac.scratch.hide()
        let begun = try await mac.begin(.scratch, model: "opus", text: "Plan the trip")
        let pane = try mac.pane(begun.agentID)
        #expect(begun.folder == nil)
        #expect(mac.scratch.activeTab === shown && !mac.scratch.isShown && !mac.scratch.wantsKeyboard)
        #expect(pane.launch.startsUnseen)
        #expect(await eventually { pane.command != nil })
        let command = try #require(pane.command?.command)
        #expect(command.contains("--model opus") && command.hasSuffix(" -- 'Plan the trip'"), "\(command)")
    }

    @Test("A Scratch session goes on in its saved tab, or in a new one of the history; a second ask finds its agent")
    func scratchSession() async throws {
        let record = { ScratchSessionRecord(id: $0, agent: .claude, folder: Self.notes) }
        let tabs = ["s-1", "s-2"].map { ScratchTabRecord(id: UUID(), kind: .agent, session: $0) }
        let state = ScratchState(tabs: tabs, activeTab: tabs[0].id, sessions: ["s-1", "s-2", "s-3"].map(record))
        let mac = try await Mac(scratch: state)

        let kept = try await mac.begin(.session(Self.summary("s-2", in: Self.notes), project: nil))
        #expect(mac.scratch.tabs.count == 2 && mac.scratch.tabs[1].pane?.agentID == kept.agentID)
        let begun = try await mac.begin(.session(Self.summary("s-3", in: Self.notes), project: nil))
        #expect(mac.scratch.tabs.count == 3)
        #expect(mac.scratch.activeTab === mac.scratch.tabs[0] && mac.scratch.tabs[0].pane == nil)
        let pane = try mac.pane(begun.agentID)
        #expect(await eventually { pane.command?.command?.contains("--resume s-3") == true })

        let again = try await mac.begin(.session(Self.summary("s-3", in: Self.notes), project: nil))
        #expect(again.agentID == begun.agentID && mac.scratch.tabs.count == 3)
        let lost = try Self.refusal(await mac.outcome(.session(Self.summary("s-9", in: Self.notes), project: nil)))
        #expect(lost.reason == .notStarted)
    }

    @Test("A session goes on in a tab of its own behind, beside the workspace's; a second ask finds its agent")
    func session() async throws {
        let mac = try await Mac(repository: FakeRepository(workspaces: ["ws-1"]))
        let workspace = try #require(mac.project.workspaces.first)
        mac.harness.files.add(workspace.path, .folder)
        mac.project.tabState.open(workspace)
        let shown = try #require(mac.project.activeTab)
        let id = UUID().uuidString.lowercased()
        let session = Begin.Place.session(Self.summary(id, in: workspace.path), project: mac.harness.root)
        let begun = try await mac.begin(session)
        let pane = try mac.pane(begun.agentID)
        #expect(begun.folder == workspace.path)
        #expect(mac.project.activeTabID == shown.id && shown.orderedPanes.count == 1)
        #expect(mac.project.tabs(for: workspace).count == 2)
        #expect(await eventually { pane.command?.command?.contains("--resume \(id)") == true })
        #expect(try await mac.begin(session).agentID == begun.agentID)
        #expect(mac.project.tabs(for: workspace).count == 2)

        let removed = mac.harness.root.appending(path: ".worktrees/ws-9", directoryHint: .isDirectory)
        let gone = Self.summary(UUID().uuidString.lowercased(), in: removed)
        let inMain = try await mac.begin(.session(gone, project: mac.harness.root))
        #expect(inMain.name == "main")
    }

    @Test("A session whose agent ended goes on in the tab it was left in, named as before")
    func sessionOfEndedAgent() async throws {
        let mac = try await Mac()
        let id = UUID().uuidString.lowercased()
        let session = Begin.Place.session(Self.summary(id, in: mac.harness.root), project: mac.harness.root)
        let pane = try mac.pane(try await mac.begin(session).agentID)
        #expect(await eventually { pane.command != nil })
        let shown = mac.project.tabState.newTab(.shell)
        mac.project.panePrograms.paneExited(pane, code: 0)
        let (generation, tabs) = (pane.generation, mac.project.tabs.count)

        let again = try await mac.begin(session, model: "opus")
        #expect(again.agentID == pane.agentID)
        #expect(mac.project.tabs.count == tabs && mac.project.activeTabID == shown.id)
        #expect(await eventually { pane.generation > generation && pane.exit == nil })
        let command = try #require(pane.command?.command)
        #expect(command.contains("--resume \(id)") && command.contains("--model opus"), "\(command)")
    }

    @Test("An Inbox item's chat goes on behind its card, which the user goes on reading")
    func inboxItem() async throws {
        let fixture = try AutomationsFixture()
        let mac = try await Mac(fixture.harness)
        let item = try fixture.question(of: try await fixture.create(), session: UUID().uuidString.lowercased())
        await fixture.inbox.reload()
        fixture.inbox.screenOpened()
        fixture.inbox.select(item.id)

        let begun = try await mac.begin(.inboxItem(item.id))
        let panes = mac.app.inboxPanes
        let pane = try #require(panes.pane(ofItem: item.id))
        #expect(pane.agentID == begun.agentID)
        #expect(!panes.showsTerminal(ofItem: item.id) && pane.launch.startsUnseen)
        #expect(await eventually { pane.command?.command?.contains("--resume") == true })
        #expect(try await mac.begin(.inboxItem(item.id)).agentID == begun.agentID)

        #expect(try Self.refusal(await mac.outcome(.inboxItem(UUID()))).message == "This item is gone.")
        #expect(try await mac.close(begun.agentID) == .chatClosed(true))
        #expect(panes.pane(ofItem: item.id) == nil)
    }

    @Test("A chat closes with its tab, or alone when others share it; Scratch keeps its session; no such chat is told")
    func closes() async throws {
        let mac = try await Mac()
        let alone = try await mac.begin(.folder(mac.harness.root, project: mac.harness.root), text: "One")
        #expect(try await mac.close(alone.agentID) == .chatClosed(true))
        #expect(mac.project.tabs.isEmpty)
        mac.project.tabState.reopenClosedTab()
        let tab = try #require(mac.project.activeTab)

        let split = try #require(mac.project.tabState.split(.sideBySide, kind: .claude, in: tab))
        #expect(try await mac.close(split.agentID) == .chatClosed(true))
        #expect(mac.project.tabs.count == 1 && tab.orderedPanes.count == 1)

        let scratch = try await mac.begin(.scratch, text: "Two")
        let pane = try mac.pane(scratch.agentID)
        #expect(await eventually { pane.command != nil })
        for name in [ClaudeHookEvent.Name.sessionStart, .userPromptSubmit] {
            mac.app.handle(ClaudeHookEvent(name: name, sessionID: pane.sessionID ?? "", agentID: pane.agentID))
        }
        let session = try #require(pane.sessionID)
        #expect(try await mac.close(scratch.agentID) == .chatClosed(true))
        #expect(mac.scratch.tabs.isEmpty && mac.scratch.canReopenClosedTab)
        #expect(mac.scratch.record(ofSession: session) != nil)

        #expect(try await mac.close(UUID().uuidString.lowercased()) == .chatClosed(false))
    }
}
