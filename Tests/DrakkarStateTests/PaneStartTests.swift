import DrakkarCore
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
        let pane = try #require(project.newTab(.shell).orderedPanes.first)
        #expect(pane.startFailure == nil)
        let first = Date(timeIntervalSince1970: 1_000)
        project.paneDidNotStart(pane, at: first)
        #expect(pane.startFailure == first)
        let later = first.addingTimeInterval(5)
        project.paneDidNotStart(pane, at: later)
        #expect(pane.startFailure == later)
        project.paneStarted(pane)
        #expect(pane.startFailure == nil)
    }

    @Test("Starting the pane's program again forgets the refusal: the new terminal tries anew")
    func launchClears() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try #require(project.newTab(.shell).orderedPanes.first)
        project.paneDidNotStart(pane)
        project.openShell(in: pane)
        #expect(pane.startFailure == nil)
    }

    @Test("A refused agent keeps no Mac awake and stops nothing on Quit, yet auto-cleanup keeps its task")
    func refusedAgentRunsNothing() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.newTab(.claude)
        #expect(await eventually { tab.agentPane?.command != nil })
        let pane = try #require(tab.agentPane)
        #expect(harness.store.isAnyAgentWorking)
        #expect(harness.store.busyAgents(in: project).count == 1)
        project.paneDidNotStart(pane)
        #expect(pane.displayStatus == .working)
        #expect(!harness.store.isAnyAgentWorking)
        #expect(harness.store.busyAgents(in: project).isEmpty)
        #expect(!project.onlyIdleAgents(in: project.workspace(of: tab)))
        project.paneStarted(pane)
        #expect(harness.store.isAnyAgentWorking)
    }
}
