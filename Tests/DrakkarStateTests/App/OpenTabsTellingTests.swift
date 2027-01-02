import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

@MainActor
@Suite("The open tabs this Mac's host is told", .hangGuard)
struct OpenTabsTellingTests {
    private func told(_ harness: Harness) async -> [OpenPlace] {
        guard let engine = harness.hooks.engine.withLock({ $0 }) else { return [] }
        return await engine.isolated { $0.openTabs.shown?.places ?? [] }
    }

    private func listed(_ project: ProjectStore) -> [[String]] {
        ([project.main] + project.workspaceTree.map(\.workspace)).compactMap { copy in
            let tabs = project.tabs(for: copy).filter { $0.agentPane != nil }
            guard !tabs.isEmpty else { return nil }
            return [copy.isMain ? project.mainName : copy.name] + tabs.map(project.tabState.title(of:))
        }
    }

    @Test("Names, numbers and order are the sidebar's; a rename, a closed tab and an ended agent are told")
    func asTheSidebar() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1", "ws-2"]))
        let project = await harness.open()
        let workspace = try #require(project.workspaces.last)
        project.tabState.open(workspace)
        project.tabState.newTab(.shell)
        let first = project.tabState.newTab(.claude)
        let second = project.tabState.newTab(.claude)
        let id = harness.store.knownProjects.projectId(ofProjectAt: project.project.root)

        #expect(await eventually { await told(harness).map { [$0.name] + $0.tabs.map(\.title) } == listed(project) })
        let places = await told(harness)
        #expect(places.first?.address == .main(project: id))
        #expect(places.allSatisfy { $0.project == id })
        #expect(places.first?.tabs.map(\.id) == [first.id, second.id])
        #expect(places.first?.tabs.map(\.title) == ["New session", "New session 2"])
        #expect(places.last?.note == project.rowNote(for: workspace))

        project.tabState.rename(first, to: "Totals")
        #expect(await eventually { await told(harness).first?.tabs.map(\.title) == ["Totals", "New session"] })
        let pane = try #require(second.agentPane)
        #expect(await eventually { pane.command != nil })
        project.panePrograms.paneExited(pane, code: 0)
        project.tabState.close(first, answer: .stop)
        #expect(
            await eventually {
                let tabs = await told(harness).first?.tabs ?? []
                return tabs.map(\.id) == [second.id] && tabs.first?.agents.map(\.isRunning) == [false]
            }
        )
    }

    @Test("An agent that runs without a word since its start is told as running, with the status of its dot")
    func silentAgent() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(project.tabState.newTab(.claude).agentPane)
        #expect(await eventually { pane.command != nil })
        #expect(await eventually { await agentTold(harness)?.status == .working })
        pane.isStarting = false
        pane.status = .idle
        #expect(await eventually { await agentTold(harness)?.status == .idle })
        let agent = await agentTold(harness)
        #expect(agent?.isRunning == true && agent?.agentID == pane.agentID && agent?.title == "New session")
    }

    private func agentTold(_ harness: Harness) async -> OpenTabAgent? {
        await told(harness).first?.tabs.first?.agents.first
    }

    @Test("The command of a running setup is not told; how one ended reads as on the row")
    func setups() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        project.tabState.open(workspace)
        project.setups.running[PathKey.normalized(workspace.path)] = "make up"
        #expect(project.rowNote(for: workspace) == "setting up · make up")
        #expect(await eventually { await told(harness).last?.note == "setting up" })
        project.setups.running = [:]
        project.setups.setStatus(
            .failed(SetupFailure(code: 1, date: Date(), output: "", agent: .claude, agentRuns: true)),
            at: workspace.path
        )
        #expect(await eventually { await told(harness).last?.note == "setup failed" })
    }

    @Test("A workspace whose agent waits for its setup is told without a tab, by the address its setup is told under")
    func awaitedAgent() async throws {
        let harness = Harness()
        let project = await harness.open()
        let id = harness.store.knownProjects.projectId(ofProjectAt: project.project.root)
        project.tabState.newTab(.claude)
        let marker = UUID()
        harness.worktrees.markerID.withLock { $0 = marker }
        harness.worktrees.setupRunsUntilStopped.withLock { $0 = ("make SECRET", "") }
        let request = ChildWorkspaceRequest(task: "Fix the cart", name: "cart", agent: .claude)
        let creation = Task { await project.creations.newChildWorkspaces(parent: project.main, requests: [request]) }

        let address = WorkspaceAddress.workspace(project: id, id: marker)
        func note(_ note: String) async -> Bool {
            let place = await told(harness).last
            return place?.address == address && place?.project == id && place?.note == note && place?.tabs == []
        }
        #expect(await eventually { await note("setting up") })
        #expect(await told(harness).count == 2)
        let engine = try #require(harness.hooks.engine.withLock { $0 })
        #expect(await eventually { await engine.isolated { $0.setups.shown[marker]?.address } == address })

        let folder = try #require(project.creations.pending.first?.addedFolder)
        #expect(project.act(.stop, onSetupAt: folder))
        #expect(await eventually { await note("setup stopped") })
        #expect(await eventually { await engine.isolated { $0.setups.shown[marker]?.setup.agent } == .held })
        _ = await creation.value

        #expect(project.act(.startAgent, onSetupAt: folder))
        #expect(await eventually { await told(harness).last?.tabs.count == 1 })
        #expect(await told(harness).last?.address == address)
    }

    @Test("A workspace without an agent, whose setup runs or not, is not told")
    func noAgent() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        workspace.record.id = UUID()
        project.tabState.newTab(.claude)
        #expect(await eventually { await told(harness).count == 1 })
        project.setups.running[PathKey.normalized(workspace.path)] = "make up"
        let engine = try #require(harness.hooks.engine.withLock { $0 })
        #expect(await eventually { await !engine.isolated { $0.setups.shown.isEmpty } })
        project.tabState.newTab(.claude)
        #expect(await eventually { await told(harness).first?.tabs.count == 2 })
        #expect(await told(harness).count == 1)
    }

    @Test("A list the host did not take is told again, without another change")
    func refusedOnce() async throws {
        let calls = HostCallLog()
        let harness = Harness(transport: calls.wrap)
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        pane.isStarting = false
        pane.status = .idle
        #expect(await eventually { await agentTold(harness)?.status == .idle })

        let method = RPCMethod<ProjectsCall, Empty>(ProjectsCall.tellTabs(nil).method, changesState: false)
        calls.refuseNext(method)
        project.tabState.rename(tab, to: "Totals")
        #expect(await eventually { await told(harness).first?.tabs.map(\.title) == ["Totals"] })
        #expect(calls.sent.contains { $0.method == method.name })
    }

    @Test("After a call that failed the host is told again, also when the tabs are back as they were")
    func toldAgainAfterAFailure() async throws {
        let calls = HostCallLog()
        let harness = Harness(transport: calls.wrap)
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        pane.isStarting = false
        pane.status = .idle
        project.tabState.rename(tab, to: "Totals")
        #expect(await eventually { await told(harness).first?.tabs.map(\.title) == ["Totals"] })

        let method = RPCMethod<ProjectsCall, Empty>(ProjectsCall.tellTabs(nil).method, changesState: false)
        let tells = { calls.sent.filter { $0.method == method.name }.count }
        #expect(await eventually { await agentTold(harness)?.status == .idle })
        let before = tells()
        calls.refuseNext(method)
        project.tabState.rename(tab, to: "Cart")
        #expect(await eventually { tells() == before + 1 })
        project.tabState.rename(tab, to: "Totals")
        #expect(await eventually { tells() == before + 2 })
    }

    @Test("With no paired device the tabs are not told; the first one paired gets them")
    func onlyForDevices() async throws {
        let harness = Harness()
        let project = await harness.open()
        project.tabState.newTab(.claude)
        #expect(await eventually { await told(harness).count == 1 })
        #expect(await harness.tell([]))
        #expect(await eventually { await told(harness).isEmpty })
        project.tabState.newTab(.claude)
        #expect(await harness.tell([.iPhone]))
        #expect(await eventually { await told(harness).first?.tabs.count == 2 })
    }

    @Test("A tab of Scratch is told before its agent starts, with the session it goes on with")
    func scratch() async throws {
        let harness = Harness()
        let session = UUID().uuidString.lowercased()
        let folder = URL(filePath: "/notes/", directoryHint: .isDirectory)
        let tab = ScratchTabRecord(id: UUID(), kind: .agent, session: session, sessionTitle: "Trip")
        let record = ScratchSessionRecord(id: session, agent: .codex, folder: folder)
        harness.appState.saved.withLock {
            $0 = AppState(scratch: ScratchState(tabs: [tab], activeTab: tab.id, sessions: [record]))
        }
        _ = await harness.open()
        let agent = OpenTabAgent(agentID: nil, agent: .codex, session: session, title: "Trip", isRunning: false)
        let place = OpenPlace(
            address: nil,
            name: "Scratch",
            note: nil,
            tabs: [OpenTab(id: tab.id, title: "Trip", agents: [agent])]
        )
        #expect(await eventually { await told(harness).last == place })
    }
}
