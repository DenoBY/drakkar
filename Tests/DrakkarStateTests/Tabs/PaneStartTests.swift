import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("A pane whose terminal did not start")
struct PaneStartTests {
    @Test("A refused terminal is noted with its time, a later refusal moves the time, a start clears it")
    func failureAndRetry() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(project.tabState.newTab(.shell).orderedPanes.first)
        #expect(pane.launch.failure == nil)
        let first = Date(timeIntervalSince1970: 1_000)
        project.panePrograms.paneDidNotStart(pane, at: first)
        #expect(pane.launch.failure == first)
        let later = first.addingTimeInterval(5)
        project.panePrograms.paneDidNotStart(pane, at: later)
        #expect(pane.launch.failure == later)
        project.panePrograms.paneStarted(pane)
        #expect(pane.launch.failure == nil)
    }

    @Test("Starting the pane's program again forgets the refusal: the new terminal tries anew")
    func launchClears() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(project.tabState.newTab(.shell).orderedPanes.first)
        project.panePrograms.paneDidNotStart(pane)
        project.panePrograms.openShell(in: pane)
        #expect(pane.launch.failure == nil)
    }

    @Test("A refused agent keeps no Mac awake and stops nothing on Quit, yet auto-cleanup keeps its task")
    func refusedAgentRunsNothing() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        #expect(await eventually { tab.agentPane?.command != nil })
        let pane = try #require(tab.agentPane)
        #expect(harness.store.busyPlaces(in: project).count == 1)
        project.panePrograms.paneDidNotStart(pane)
        #expect(await harness.hostAwake()?.agents == 0)
        #expect(!harness.sleepHold.isHeld)
        #expect(harness.store.busyPlaces(in: project).isEmpty)
        #expect(!project.removals.onlyIdleAgents(in: project.workspace(of: tab)))
        project.panePrograms.paneStarted(pane)
        #expect(harness.store.busyPlaces(in: project).count == 1)
    }

    @Test("A refused agent reads as an error, not starting, and is not busy; Retry brings back starting")
    func refusedAgentIsAnError() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        #expect(await eventually { tab.agentPane?.command != nil })
        let pane = try #require(tab.agentPane)
        #expect(tab.isBusy)
        project.panePrograms.paneDidNotStart(pane)
        #expect(pane.displayStatus == .error)
        #expect(pane.statusWord == "not started")
        #expect(tab.status == .error)
        #expect(!tab.isBusy)
        #expect(project.status == .error)
        #expect(project.status(of: project.workspace(of: tab)) == .error)
        #expect(project.note(for: project.workspace(of: tab)).hasSuffix("not started"))
        project.panePrograms.paneStarted(pane)
        #expect(pane.displayStatus == .working)
        #expect(pane.statusWord == "starting")
        #expect(tab.status == .working)
        #expect(tab.isBusy)
    }

    @Test("A refused shell keeps its idle dot: only an agent's refusal is an error")
    func refusedShellStaysIdle() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.shell)
        let pane = try #require(tab.orderedPanes.first)
        project.panePrograms.paneDidNotStart(pane)
        #expect(pane.displayStatus == .idle)
        #expect(tab.status == .idle)
    }

    @Test("The refused agent's error wins over a neighbour that needs you, and the tab shows the refused pane")
    func errorWinsTheRollup() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        #expect(await eventually { tab.agentPane?.command != nil })
        let refused = try #require(tab.agentPane)
        let waiting = try #require(project.tabState.split(.sideBySide, kind: .claude, in: tab))
        #expect(await eventually { waiting.command != nil })
        waiting.isStarting = false
        waiting.status = .needsYou
        project.panePrograms.paneDidNotStart(refused)
        #expect(tab.status == .error)
        #expect(tab.statusPane === refused)
        #expect(project.status == .error)
        #expect(tab.isBusy)
    }

    @Test("⌘W on a refused agent closes it without the busy-agent question, alone or beside another pane")
    func closingARefusedAgentDoesNotAsk() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        #expect(await eventually { tab.agentPane?.command != nil })
        let refused = try #require(project.tabState.split(.sideBySide, kind: .claude, in: tab))
        #expect(await eventually { refused.command != nil })
        project.panePrograms.paneDidNotStart(refused)
        project.tabState.requestCloseFocusedPane(.prompt)
        #expect(project.dialog == nil)
        #expect(tab.panes[refused.id] == nil)
        let lone = project.tabState.newTab(.claude)
        #expect(await eventually { lone.agentPane?.command != nil })
        project.panePrograms.paneDidNotStart(try #require(lone.agentPane))
        project.tabState.requestCloseFocusedPane(.prompt)
        #expect(project.dialog == nil)
        #expect(project.tab(id: lone.id) == nil)
    }

    @Test("Close other tabs closes a refused agent's tab at once and asks only about the busy one")
    func closeOthersSkipsTheRefused() async throws {
        let harness = Harness()
        let project = await harness.open()
        let keep = project.tabState.newTab(.shell)
        let refused = project.tabState.newTab(.claude)
        let busy = project.tabState.newTab(.claude)
        #expect(await eventually { refused.agentPane?.command != nil && busy.agentPane?.command != nil })
        project.panePrograms.paneDidNotStart(try #require(refused.agentPane))
        project.tabState.closeOtherTabs(than: keep)
        #expect(project.tab(id: refused.id) == nil)
        #expect(project.dialog == .close(CloseRequest(tabIDs: [busy.id])))
    }
}
