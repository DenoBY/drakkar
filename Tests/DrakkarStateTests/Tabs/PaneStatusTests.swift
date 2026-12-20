import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Agent status beyond the hooks")
struct PaneStatusTests {
    /// A claude tab whose agent started the session Drakkar gave it, or resumed `resumed` with `/resume`, and
    /// reported `event`.
    private func agent(
        _ harness: Harness,
        in project: ProjectStore,
        after event: ClaudeHookEvent.Name = .userPromptSubmit,
        tool: String? = nil,
        resuming resumed: String? = nil
    ) async -> PaneModel? {
        let tab = project.tabState.newTab(.claude)
        guard let pane = tab.agentPane, await eventually({ pane.command != nil }),
            let session = resumed ?? pane.sessionID
        else { return nil }
        let source = resumed == nil ? "startup" : "resume"
        harness.store.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID, source: source)
        )
        harness.store.handle(ClaudeHookEvent(name: event, sessionID: session, agentID: pane.agentID, toolName: tool))
        return pane
    }

    /// The registry's entry for the session of `pane`.
    private func registry(
        _ status: AgentPresence.Status,
        changedIn seconds: Double,
        of pane: PaneModel,
        pid: Int32 = 7
    ) -> AgentPresence {
        AgentPresence(
            pid: pid,
            sessionID: pane.sessionID ?? "",
            status: status,
            statusUpdatedAt: Date().addingTimeInterval(seconds)
        )
    }

    @Test("Esc sends no Stop: a working agent goes idle once the registry says so")
    func escapeGoesIdle() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project))
        #expect(pane.displayStatus == .working)
        #expect(await harness.list([registry(.idle, changedIn: -5, of: pane)]))
        #expect(await harness.hostTurn(of: pane)?.status == .working)
        #expect(pane.displayStatus == .working)
        #expect(await harness.list([registry(.idle, changedIn: 1, of: pane)]))
        #expect(await eventually { pane.displayStatus == .idle })
        // No Stop came: the host's count of this Mac's work follows the idle too, so the Mac may sleep.
        #expect(await eventually { await harness.hostAwake()?.agents == 0 })
    }

    @Test("An answered permission prompt is working again once the registry says busy")
    func permissionGranted() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project, after: .permissionRequest, tool: "Bash"))
        #expect(pane.displayStatus == .needsYou)
        #expect(await harness.list([registry(.busy, changedIn: 1, of: pane)]))
        #expect(await eventually { pane.displayStatus == .working })
    }

    @Test("An agent the registry finds waiting while hidden is notified; one it finds idle loses its tool")
    func registryNotifiesAndClears() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.store.appWindows.isActive = false
        let pane = try #require(await agent(harness, in: project, after: .preToolUse, tool: "Bash"))
        #expect(await harness.list([registry(.waiting, changedIn: 1, of: pane)]))
        #expect(await eventually { pane.displayStatus == .needsYou })
        #expect(await eventually { harness.notifier.posted.withLock { $0.count } == 1 })
        #expect(harness.notifier.posted.withLock { $0.first?.kind } == .needsYou)
        #expect(await harness.list([registry(.idle, changedIn: 2, of: pane)]))
        #expect(await eventually { pane.displayStatus == .idle })
        #expect(pane.statusDetail == nil)
    }

    @Test("The registry leaves finished agents, unknown states and doubled sessions alone")
    func registryLeavesOthers() async throws {
        let harness = Harness()
        let project = await harness.open()
        let done = try #require(await agent(harness, in: project, after: .stop))
        #expect(await harness.list([registry(.busy, changedIn: 1, of: done)]))
        #expect(await harness.hostTurn(of: done)?.status == .done)
        #expect(done.displayStatus == .done)
        let working = try #require(await agent(harness, in: project))
        #expect(await harness.list([registry(.unknown, changedIn: 1, of: working)]))
        #expect(
            await harness.list([
                registry(.idle, changedIn: 1, of: working), registry(.idle, changedIn: 1, of: working, pid: 8),
            ])
        )
        #expect(await harness.list([AgentPresence(pid: 7, sessionID: working.sessionID ?? "", status: .idle)]))
        #expect(await harness.hostTurn(of: working)?.status == .working)
        #expect(working.displayStatus == .working)
    }

    @Test("A hook that arrives after claude exited keeps the pane exited")
    func hookAfterExit() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project))
        let session = try #require(pane.sessionID)
        project.panePrograms.paneExited(pane, code: 0)
        harness.store.handle(
            ClaudeHookEvent(name: .permissionRequest, sessionID: session, agentID: pane.agentID, toolName: "Bash")
        )
        #expect(pane.status == .exited(code: 0))
    }

    @Test("An agent that exits with code 0 shows the idle dot everywhere, as an `/exit` does; Restart stays")
    func cleanExitIsIdle() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project, after: .stop))
        let tab = try #require(project.tab(of: pane))
        project.panePrograms.paneExited(pane, code: 0)
        #expect(pane.status == .exited(code: 0))
        #expect(pane.displayStatus == .idle)
        #expect(pane.statusWord == "exited")
        #expect(tab.status == .idle)
        #expect(project.status == .idle)
        #expect(project.status(of: project.main) == .idle)
        #expect(!pane.displayStatus.isFailure)
        #expect(pane.exit?.code == 0)
    }

    @Test("An Inbox task whose agent exited needs the user even at code 0, though the dot is idle")
    func cleanExitTaskNeedsYou() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project))
        project.panePrograms.paneExited(pane, code: 0)
        #expect(InboxStore.status(of: project.main, in: project, was: .working) == .needsYou)
    }

    @Test("An agent that exits with another code stays red everywhere")
    func failedExitIsRed() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project, after: .stop))
        let tab = try #require(project.tab(of: pane))
        project.panePrograms.paneExited(pane, code: 1)
        #expect(pane.displayStatus == .exited(code: 1))
        #expect(pane.displayStatus.isFailure)
        #expect(pane.statusWord == "exited")
        #expect(tab.status == .exited(code: 1))
        #expect(project.status == .exited(code: 1))
    }

    @Test("Restart of a session that runs in another pane forks it instead of resuming it twice")
    func restartForksRunningSession() async throws {
        let harness = Harness()
        let project = await harness.open()
        let running = try #require(await agent(harness, in: project))
        let session = try #require(running.sessionID)
        // The other agent's `/resume` takes up the session the first one runs.
        let exited = try #require(await agent(harness, in: project, resuming: session))
        project.panePrograms.paneExited(exited, code: 0)
        project.panePrograms.restart(exited)
        #expect(await eventually { exited.command?.command?.contains("--fork-session") == true })
        #expect(exited.command?.command?.contains("--resume \(session)") == true)
        #expect(exited.sessionID != running.sessionID)
    }

    @Test("Restart forks a session a claude outside Drakkar runs")
    func restartForksForeignSession() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project))
        project.panePrograms.paneExited(pane, code: 0)
        let session = try #require(pane.sessionID)
        harness.sessions.live.withLock { $0 = [AgentPresence(pid: 99, sessionID: session)] }
        project.panePrograms.restart(pane)
        #expect(await eventually { pane.command?.command?.contains("--fork-session") == true })
    }

    @Test("⇧⌘T right after Stop resumes the session once the closed claude is gone, not beside it")
    func reopenAfterStopResumes() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project))
        let tab = try #require(project.tab(of: pane))
        let session = try #require(pane.sessionID)
        let dying = AgentPresence(pid: 4242, sessionID: session)
        #expect(await harness.list([dying]))
        #expect(await eventually { pane.processID == 4242 })
        harness.sessions.live.withLock { $0 = [dying] }
        harness.store.agentRuns.stoppedAgentWait = Self.patientWait
        project.tabState.close(tab, answer: .stop)
        project.tabState.reopenClosedTab()
        let reopened = try #require(project.activeTab?.agentPane)
        #expect(reopened !== pane)
        try await expectResumeAfterExit(of: dying, in: reopened, harness)
    }

    @Test("Restart in a tab Undo of a removal opened resumes once the closed claude is gone, not beside it")
    func restartAfterUndoWaitsForTheClosedAgent() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project))
        let tab = try #require(project.tab(of: pane))
        let dying = AgentPresence(pid: 4242, sessionID: try #require(pane.sessionID))
        #expect(await harness.list([dying]))
        #expect(await eventually { pane.processID == 4242 })
        harness.sessions.live.withLock { $0 = [dying] }
        harness.store.agentRuns.stoppedAgentWait = Self.patientWait
        let batch = UUID()
        let folder = PathKey.normalized(tab.workspacePath)
        project.tabState.retireTabs(at: [folder], batch: batch)
        project.tabState.restoreRetiredTabs(batch: batch, at: [folder])
        let restored = try #require(project.tabs.last?.agentPane)
        #expect(restored.id == pane.id)

        project.panePrograms.restart(restored)
        try await expectResumeAfterExit(of: dying, in: restored, harness)
    }

    /// A wait for a closed claude that looks often and never gives up first, so the test decides when it is gone.
    private static let patientWait = StoppedAgentWait(interval: .milliseconds(10), limit: .seconds(3600))

    /// Expects the start in `pane` to wait while the registry lists `dying`, the claude of its session Drakkar
    /// closed, and to resume the session without a fork once it is gone.
    private func expectResumeAfterExit(of dying: AgentPresence, in pane: PaneModel, _ harness: Harness) async throws {
        let reads = harness.sessions.liveReads.withLock { $0 }
        #expect(await eventually { pane.command != nil || harness.sessions.liveReads.withLock { $0 } > reads + 2 })
        #expect(pane.command == nil)
        harness.sessions.live.withLock { $0 = [] }
        #expect(await eventually { pane.command?.command?.contains("--resume \(dying.sessionID)") == true })
        #expect(pane.command?.command?.contains("--fork-session") == false)
        #expect(pane.sessionID == dying.sessionID)
    }

    @Test("A starting pane does not take the pid of a claude elsewhere that runs its session")
    func startingPaneKeepsNoForeignPID() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        let session = try #require(pane.sessionID)
        #expect(pane.isStarting)
        #expect(await harness.list([AgentPresence(pid: 77, sessionID: session)]))
        project.tabState.close(tab, answer: .stop)
        #expect(harness.store.agentRuns.stoppedAgents.isEmpty)
    }

    @Test("Closing a project remembers its agents' processes, so reopening it resumes")
    func projectCloseRemembersProcesses() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project))
        #expect(await harness.list([AgentPresence(pid: 4242, sessionID: try #require(pane.sessionID))]))
        #expect(await eventually { pane.processID == 4242 })
        project.close()
        #expect(harness.store.agentRuns.stoppedAgents == [4242: try #require(pane.sessionID)])
    }

    @Test("Two resumes of one session started together: one resumes, the other forks")
    func concurrentResumes() async throws {
        let harness = Harness()
        let project = await harness.open()
        let one = try #require(await agent(harness, in: project))
        let other = try #require(await agent(harness, in: project, resuming: one.sessionID))
        project.panePrograms.paneExited(one, code: 0)
        project.panePrograms.paneExited(other, code: 0)
        let generations = (one.generation, other.generation)
        project.panePrograms.restart(one)
        project.panePrograms.restart(other)
        #expect(await eventually { one.generation > generations.0 && other.generation > generations.1 })
        let forks = [one, other].filter { $0.command?.command?.contains("--fork-session") == true }
        #expect(forks.count == 1)
    }

    @Test("Restart resumes the session when nothing else runs it")
    func restartResumesFreeSession() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(await agent(harness, in: project))
        let session = try #require(pane.sessionID)
        project.panePrograms.paneExited(pane, code: 0)
        let generation = pane.generation
        project.panePrograms.restart(pane)
        #expect(await eventually { pane.generation > generation })
        #expect(pane.command?.command?.contains("--resume \(session)") == true)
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
        _ = project.tabState.newTab(.shell)
        let middle = project.tabState.newTab(.shell)
        let last = project.tabState.newTab(.shell)
        project.tabState.activate(middle)
        project.tabState.close(middle, answer: .keepRunning)
        #expect(!middle.isOpen)
        #expect(project.activeTabID == last.id)
    }

    @Test("⌘W on a busy agent in a split asks, unless Settings say not to")
    func busySplitFollowsSetting() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.shell)
        let agent = try #require(project.tabState.split(.sideBySide, kind: .claude, in: tab))
        #expect(await eventually { agent.command != nil })
        let session = try #require(agent.sessionID)
        harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: session, agentID: agent.agentID))
        project.tabState.requestCloseFocusedPane(.prompt)
        #expect(project.dialog == .close(CloseRequest(tabIDs: [tab.id], paneID: agent.id)))
        project.tabState.answerClose(.cancel)
        harness.store.appSettings.stopAskingBeforeClosingTab()
        #expect(await eventually { !harness.store.settings.askBeforeClosingWorkingAgent })
        project.tabState.requestCloseFocusedPane(.prompt)
        #expect(project.dialog == nil)
        #expect(tab.panes[agent.id] == nil)
    }

    @Test("The row of a workspace speaks of its agent that matters most, not of the first")
    func rowShowsWorstAgent() async throws {
        let harness = Harness()
        let project = await harness.open()
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        let tab = try #require(project.tabState.tab(for: workspace))
        let first = try #require(tab.agentPane)
        let second = try #require(project.tabState.split(.sideBySide, kind: .claude, in: tab))
        #expect(await eventually { first.command != nil && second.command != nil })
        let (one, other) = (try #require(first.sessionID), try #require(second.sessionID))
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: one, agentID: first.agentID))
        harness.store.handle(
            ClaudeHookEvent(name: .permissionRequest, sessionID: other, agentID: second.agentID, toolName: "Bash")
        )
        #expect(tab.statusPane === second)
        #expect(project.note(for: workspace) == "needs you")
    }
}
