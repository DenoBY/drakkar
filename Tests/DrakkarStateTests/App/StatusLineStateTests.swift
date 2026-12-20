import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Status line in the app")
struct StatusLineStateTests {
    private func status(percent: Int) -> AgentUsage {
        AgentUsage(
            model: "Opus 5.5",
            context: .init(usedTokens: percent * 10_000, windowSize: 1_000_000, percent: percent)
        )
    }

    @Test("The row meter shows from 50%: yellow to 74%, coral from 75%, the fullest claude counts")
    func meterThresholds() async throws {
        let harness = Harness()
        let project = await harness.open()
        let store = harness.store
        let tab = project.tabState.newTab(.claude)
        let first = try #require(tab.orderedPanes.first)
        let second = try #require(project.tabState.split(.sideBySide, kind: .claude, in: tab))
        #expect(project.mainContextMeter == nil)

        store.agentRuns.noteUsage(status(percent: 49), ofAgent: first.agentID)
        #expect(first.contextPercent == 49)
        #expect(project.mainContextMeter == nil)

        store.agentRuns.noteUsage(status(percent: 50), ofAgent: first.agentID)
        #expect(project.mainContextMeter == ContextMeter(percent: 50))
        #expect(project.mainContextMeter?.level == .warning)

        store.agentRuns.noteUsage(status(percent: 74), ofAgent: first.agentID)
        #expect(project.mainContextMeter?.level == .warning)

        store.agentRuns.noteUsage(status(percent: 81), ofAgent: second.agentID)
        #expect(project.mainContextMeter?.percent == 81)
        #expect(project.mainContextMeter?.level == .critical)

        project.panePrograms.paneExited(second, code: 0)
        #expect(project.mainContextMeter?.percent == 74)
    }

    @Test("One tab: the meter is on the main row; several: on the row of each tab, the fullest pane of that tab")
    func meterPlacement() async throws {
        let harness = Harness()
        let project = await harness.open()
        let store = harness.store
        let first = project.tabState.newTab(.claude)
        let pane = try #require(first.orderedPanes.first)
        store.agentRuns.noteUsage(status(percent: 53), ofAgent: pane.agentID)
        #expect(project.mainContextMeter == ContextMeter(percent: 53))
        #expect(project.contextMeter(of: first) == ContextMeter(percent: 53))

        let second = project.tabState.newTab(.claude)
        let other = try #require(second.orderedPanes.first)
        store.agentRuns.noteUsage(status(percent: 31), ofAgent: other.agentID)
        #expect(project.listsTabRows(at: project.main.path))
        #expect(project.mainContextMeter == nil)
        #expect(project.contextMeter(of: first) == ContextMeter(percent: 53))
        #expect(project.contextMeter(of: second) == nil)

        let split = try #require(project.tabState.split(.stacked, kind: .claude, in: second))
        store.agentRuns.noteUsage(status(percent: 80), ofAgent: split.agentID)
        #expect(project.contextMeter(of: second) == ContextMeter(percent: 80))
        #expect(project.contextMeter(of: first) == ContextMeter(percent: 53))

        project.tabState.close(second, answer: .stop)
        #expect(!project.listsTabRows(at: project.main.path))
        #expect(project.mainContextMeter == ContextMeter(percent: 53))
    }

    @Test("A workspace with several tabs leaves the meter to its tab rows")
    func workspaceMeterPlacement() async throws {
        let harness = Harness()
        let project = await harness.open()
        let store = harness.store
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        let first = try #require(project.tabs(for: workspace).first)
        let pane = try #require(first.orderedPanes.first)
        store.agentRuns.noteUsage(status(percent: 60), ofAgent: pane.agentID)
        #expect(project.contextMeter(for: workspace) == ContextMeter(percent: 60))

        _ = project.tabState.addTab(in: workspace.path, kind: .shell, start: nil)
        #expect(project.contextMeter(for: workspace) == nil)
        #expect(project.contextMeter(of: first) == ContextMeter(percent: 60))
    }

    @Test("What the host tells of the usage is kept on the agent's pane, for the status bar")
    func keptOnPane() async throws {
        let harness = Harness()
        let project = await harness.open()
        let store = harness.store
        let pane = try #require(project.tabState.newTab(.claude).orderedPanes.first)
        #expect(pane.usage == nil)
        store.agentRuns.noteUsage(status(percent: 60), ofAgent: pane.agentID)
        #expect(pane.usage == status(percent: 60))
        store.agentRuns.noteUsage(status(percent: 70), ofAgent: "nobody")
        #expect(pane.usage == status(percent: 60))
    }
}
