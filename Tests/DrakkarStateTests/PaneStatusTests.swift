import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Agent status beyond the hooks")
struct PaneStatusTests {
    /// A claude tab whose agent started session `s` and reported `event`.
    private func agent(
        _ harness: Harness,
        in project: ProjectStore,
        after event: HookEvent.Name = .userPromptSubmit,
        tool: String? = nil
    ) async -> PaneModel? {
        let tab = project.newTab(.claude)
        guard let pane = tab.agentPane, await eventually({ pane.command != nil }) else { return nil }
        harness.store.handle(HookEvent(name: .sessionStart, sessionID: "s", agentID: pane.agentID))
        harness.store.handle(HookEvent(name: event, sessionID: "s", agentID: pane.agentID, toolName: tool))
        return pane
    }

    private func registry(_ status: LiveSession.Status, changedIn seconds: Double, pid: Int32 = 7) -> LiveSession {
        LiveSession(pid: pid, sessionID: "s", status: status, statusUpdatedAt: Date().addingTimeInterval(seconds))
    }

    @Test("Esc sends no Stop: a working agent goes idle once the registry says so")
    func escapeGoesIdle() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project))
        #expect(pane.displayStatus == .working)
        harness.store.adoptRegistry([registry(.idle, changedIn: -5)])
        #expect(pane.displayStatus == .working)
        harness.store.adoptRegistry([registry(.idle, changedIn: 1)])
        #expect(pane.displayStatus == .idle)
        #expect(!harness.store.isAnyAgentWorking)
    }

    @Test("An answered permission prompt is working again once the registry says busy")
    func permissionGranted() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project, after: .permissionRequest, tool: "Bash"))
        #expect(pane.displayStatus == .needsYou)
        harness.store.adoptRegistry([registry(.busy, changedIn: 1)])
        #expect(pane.displayStatus == .working)
    }

    @Test("The registry leaves finished agents, unknown states and doubled sessions alone")
    func registryLeavesOthers() async throws {
        let harness = Harness()
        let project = await harness.open()
        let done = try #require(await agent(harness, in: project, after: .stop))
        harness.store.adoptRegistry([registry(.busy, changedIn: 1)])
        #expect(done.displayStatus == .done)
        let working = try #require(await agent(harness, in: project))
        harness.store.adoptRegistry([registry(.other("dreaming"), changedIn: 1)])
        harness.store.adoptRegistry([registry(.idle, changedIn: 1), registry(.idle, changedIn: 1, pid: 8)])
        harness.store.adoptRegistry([LiveSession(pid: 7, sessionID: "s", status: .idle)])
        #expect(working.displayStatus == .working)
    }

    @Test("A hook that arrives after claude exited keeps the pane exited")
    func hookAfterExit() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project))
        project.paneExited(pane, code: 0)
        harness.store.handle(
            HookEvent(name: .permissionRequest, sessionID: "s", agentID: pane.agentID, toolName: "Bash")
        )
        #expect(pane.status == .exited(code: 0))
    }

    @Test("Restart of a session that runs in another pane forks it instead of resuming it twice")
    func restartForksRunningSession() async throws {
        let harness = Harness()
        let project = await harness.open()
        let running = try #require(await agent(harness, in: project))
        let exited = try #require(await agent(harness, in: project))
        project.paneExited(exited, code: 0)
        project.restart(exited)
        #expect(await eventually { exited.command?.command?.contains("--fork-session") == true })
        #expect(exited.command?.command?.contains("--resume s") == true)
        #expect(exited.sessionID != running.sessionID)
    }

    @Test("Restart resumes the session when nothing else runs it")
    func restartResumesFreeSession() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project))
        project.paneExited(pane, code: 0)
        let generation = pane.generation
        project.restart(pane)
        #expect(await eventually { pane.generation > generation })
        #expect(pane.command?.command?.contains("--resume s") == true)
        #expect(pane.command?.command?.contains("--fork-session") == false)
    }
}

@MainActor
@Suite("Closing and the tab's status")
struct TabCloseStatusTests {
    @Test("Keep running shows the tab next to the closed one, not the first")
    func keepRunningShowsNeighbour() async {
        let harness = Harness()
        let project = await harness.open()
        _ = project.newTab(.shell)
        let middle = project.newTab(.shell)
        let last = project.newTab(.shell)
        project.activate(middle)
        project.close(middle, answer: .keepRunning)
        #expect(!middle.isOpen)
        #expect(project.activeTabID == last.id)
    }

    @Test("⌘W on a busy agent in a split asks even after Don't ask again")
    func busySplitAsks() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.newTab(.shell)
        let agent = try #require(project.split(.sideBySide, kind: .claude, in: tab))
        #expect(await eventually { agent.command != nil })
        harness.store.handle(HookEvent(name: .userPromptSubmit, sessionID: "s", agentID: agent.agentID))
        harness.store.stopAskingBeforeClose()
        #expect(await eventually { !harness.store.settings.askBeforeClosingRunningPane })
        project.requestCloseFocusedPane()
        #expect(project.dialog == .close(CloseRequest(tabIDs: [tab.id], paneID: agent.id)))
        #expect(tab.panes[agent.id] != nil)
    }

    @Test("The row of a workspace speaks of its agent that matters most, not of the first")
    func rowShowsWorstAgent() async throws {
        let harness = Harness()
        let project = await harness.open()
        await project.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        let tab = try #require(project.tab(for: workspace))
        let first = try #require(tab.agentPane)
        let second = try #require(project.split(.sideBySide, kind: .claude, in: tab))
        #expect(await eventually { first.command != nil && second.command != nil })
        harness.store.handle(HookEvent(name: .stop, sessionID: "a", agentID: first.agentID))
        harness.store.handle(
            HookEvent(name: .permissionRequest, sessionID: "b", agentID: second.agentID, toolName: "Bash")
        )
        #expect(tab.statusPane === second)
        #expect(project.note(for: workspace) == "claude · needs you")
    }
}
