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
        after event: ClaudeHookEvent.Name = .userPromptSubmit,
        tool: String? = nil
    ) async -> PaneModel? {
        let tab = project.newTab(.claude)
        guard let pane = tab.agentPane, await eventually({ pane.command != nil }) else { return nil }
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "s", agentID: pane.agentID))
        harness.store.handle(ClaudeHookEvent(name: event, sessionID: "s", agentID: pane.agentID, toolName: tool))
        return pane
    }

    private func registry(_ status: AgentPresence.Status, changedIn seconds: Double, pid: Int32 = 7) -> AgentPresence {
        AgentPresence(pid: pid, sessionID: "s", status: status, statusUpdatedAt: Date().addingTimeInterval(seconds))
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

    @Test("An agent the registry finds waiting while hidden is notified; one it finds idle loses its tool")
    func registryNotifiesAndClears() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.store.isActive = false
        let pane = try #require(await agent(harness, in: project, after: .preToolUse, tool: "Bash"))
        harness.store.adoptRegistry([registry(.waiting, changedIn: 1)])
        #expect(pane.displayStatus == .needsYou)
        #expect(await eventually { harness.notifier.posted.withLock { $0.count } == 1 })
        #expect(harness.notifier.posted.withLock { $0.first?.kind } == .needsYou)
        harness.store.adoptRegistry([registry(.idle, changedIn: 2)])
        #expect(pane.displayStatus == .idle)
        #expect(pane.statusDetail == nil)
    }

    @Test("The registry leaves finished agents, unknown states and doubled sessions alone")
    func registryLeavesOthers() async throws {
        let harness = Harness()
        let project = await harness.open()
        let done = try #require(await agent(harness, in: project, after: .stop))
        harness.store.adoptRegistry([registry(.busy, changedIn: 1)])
        #expect(done.displayStatus == .done)
        let working = try #require(await agent(harness, in: project))
        harness.store.adoptRegistry([registry(.unknown, changedIn: 1)])
        harness.store.adoptRegistry([registry(.idle, changedIn: 1), registry(.idle, changedIn: 1, pid: 8)])
        harness.store.adoptRegistry([AgentPresence(pid: 7, sessionID: "s", status: .idle)])
        #expect(working.displayStatus == .working)
    }

    @Test("A hook that arrives after claude exited keeps the pane exited")
    func hookAfterExit() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project))
        project.paneExited(pane, code: 0)
        harness.store.handle(
            ClaudeHookEvent(name: .permissionRequest, sessionID: "s", agentID: pane.agentID, toolName: "Bash")
        )
        #expect(pane.status == .exited(code: 0))
    }

    @Test("An agent that exits with code 0 shows the idle dot everywhere, as an `/exit` does; Restart stays")
    func cleanExitIsIdle() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project, after: .stop))
        let tab = try #require(project.tab(of: pane))
        project.paneExited(pane, code: 0)
        #expect(pane.status == .exited(code: 0))
        #expect(pane.displayStatus == .idle)
        #expect(pane.statusWord == "exited")
        #expect(tab.status == .idle)
        #expect(project.status == .idle)
        #expect(project.status(of: project.main) == .idle)
        #expect(project.counts.failures.isEmpty)
        #expect(pane.exit?.code == 0)
    }

    @Test("An Inbox task whose agent exited needs the user even at code 0, though the dot is idle")
    func cleanExitTaskNeedsYou() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project))
        project.paneExited(pane, code: 0)
        #expect(InboxStore.status(of: project.main, in: project, was: .working) == .needsYou)
    }

    @Test("An agent that exits with another code stays red and counts in the status bar")
    func failedExitIsRed() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project, after: .stop))
        let tab = try #require(project.tab(of: pane))
        project.paneExited(pane, code: 1)
        #expect(pane.displayStatus == .exited(code: 1))
        #expect(pane.displayStatus.isFailure)
        #expect(pane.statusWord == "exited")
        #expect(tab.status == .exited(code: 1))
        #expect(project.status == .exited(code: 1))
        #expect(project.counts.failures == ["exited"])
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

    @Test("Restart forks a session a claude outside Drakkar runs")
    func restartForksForeignSession() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project))
        project.paneExited(pane, code: 0)
        harness.sessions.live.withLock { $0 = [AgentPresence(pid: 99, sessionID: "s")] }
        project.restart(pane)
        #expect(await eventually { pane.command?.command?.contains("--fork-session") == true })
    }

    @Test("⇧⌘T right after Stop resumes the session while the closed claude is still on its way out")
    func reopenAfterStopResumes() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project))
        let tab = try #require(project.tab(of: pane))
        let dying = AgentPresence(pid: 4242, sessionID: "s")
        harness.store.adoptRegistry([dying])
        harness.sessions.live.withLock { $0 = [dying] }
        project.close(tab, answer: .stop)
        project.reopenClosedTab()
        let reopened = try #require(project.activeTab?.agentPane)
        #expect(reopened !== pane)
        #expect(await eventually { reopened.command?.command?.contains("--resume s") == true })
        #expect(reopened.command?.command?.contains("--fork-session") == false)
    }

    @Test("A starting pane does not take the pid of a claude elsewhere that runs its session")
    func startingPaneKeepsNoForeignPID() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        let session = try #require(pane.sessionID)
        #expect(pane.isStarting)
        harness.store.adoptRegistry([AgentPresence(pid: 77, sessionID: session)])
        project.close(tab, answer: .stop)
        #expect(harness.store.stoppedAgentPIDs.isEmpty)
    }

    @Test("Closing a project remembers its agents' processes, so reopening it resumes")
    func projectCloseRemembersProcesses() async throws {
        let harness = Harness()
        let project = await harness.open()
        _ = try #require(await agent(harness, in: project))
        harness.store.adoptRegistry([AgentPresence(pid: 4242, sessionID: "s")])
        project.close()
        #expect(harness.store.stoppedAgentPIDs == [4242])
    }

    @Test("Two resumes of one session started together: one resumes, the other forks")
    func concurrentResumes() async throws {
        let harness = Harness()
        let project = await harness.open()
        let one = try #require(await agent(harness, in: project))
        let other = try #require(await agent(harness, in: project))
        project.paneExited(one, code: 0)
        project.paneExited(other, code: 0)
        let generations = (one.generation, other.generation)
        project.restart(one)
        project.restart(other)
        #expect(await eventually { one.generation > generations.0 && other.generation > generations.1 })
        let forks = [one, other].filter { $0.command?.command?.contains("--fork-session") == true }
        #expect(forks.count == 1)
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

    @Test("⌘W on a busy agent in a split asks, unless Settings say not to")
    func busySplitFollowsSetting() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.newTab(.shell)
        let agent = try #require(project.split(.sideBySide, kind: .claude, in: tab))
        #expect(await eventually { agent.command != nil })
        harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "s", agentID: agent.agentID))
        project.requestCloseFocusedPane(.prompt)
        #expect(project.dialog == .close(CloseRequest(tabIDs: [tab.id], paneID: agent.id)))
        project.answerClose(.cancel)
        harness.store.stopAskingBeforeClosingTab()
        #expect(await eventually { !harness.store.settings.askBeforeClosingWorkingAgent })
        project.requestCloseFocusedPane(.prompt)
        #expect(project.dialog == nil)
        #expect(tab.panes[agent.id] == nil)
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
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: "a", agentID: first.agentID))
        harness.store.handle(
            ClaudeHookEvent(name: .permissionRequest, sessionID: "b", agentID: second.agentID, toolName: "Bash")
        )
        #expect(tab.statusPane === second)
        #expect(project.note(for: workspace) == "needs you")
    }
}
