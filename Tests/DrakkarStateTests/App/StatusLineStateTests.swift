import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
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

    @Test(
        "The row meter shows from 50%: yellow to 74%, coral from 75%, the fullest agent counts",
        arguments: AgentUnderTest.all
    )
    func meterThresholds(agent: AgentUnderTest) async throws {
        let harness = Harness(agent: agent)
        let project = await harness.open()
        let store = harness.store
        let tab = project.tabState.newTab(agent.kind)
        let first = try #require(tab.orderedPanes.first)
        let second = try #require(project.tabState.split(.sideBySide, kind: agent.kind, in: tab))
        #expect(project.mainContextMeter == nil)

        store.agentRuns.noteUsage(status(percent: 49), by: agent.kind, ofAgent: first.agentID)
        #expect(first.contextPercent == 49)
        #expect(project.mainContextMeter == nil)

        store.agentRuns.noteUsage(status(percent: 50), by: agent.kind, ofAgent: first.agentID)
        #expect(project.mainContextMeter == ContextMeter(percent: 50))
        #expect(project.mainContextMeter?.level == .warning)

        store.agentRuns.noteUsage(status(percent: 74), by: agent.kind, ofAgent: first.agentID)
        #expect(project.mainContextMeter?.level == .warning)

        store.agentRuns.noteUsage(status(percent: 81), by: agent.kind, ofAgent: second.agentID)
        #expect(project.mainContextMeter?.percent == 81)
        #expect(project.mainContextMeter?.level == .critical)

        project.panePrograms.paneExited(second, code: 0)
        #expect(project.mainContextMeter?.percent == 74)
    }

    @Test(
        "One tab: the meter is on the main row; several: on the row of each tab, the fullest pane of that tab",
        arguments: AgentUnderTest.all
    )
    func meterPlacement(agent: AgentUnderTest) async throws {
        let harness = Harness(agent: agent)
        let project = await harness.open()
        let store = harness.store
        let first = project.tabState.newTab(agent.kind)
        let pane = try #require(first.orderedPanes.first)
        store.agentRuns.noteUsage(status(percent: 53), by: agent.kind, ofAgent: pane.agentID)
        #expect(project.mainContextMeter == ContextMeter(percent: 53))
        #expect(project.contextMeter(of: first) == ContextMeter(percent: 53))

        let second = project.tabState.newTab(agent.kind)
        let other = try #require(second.orderedPanes.first)
        store.agentRuns.noteUsage(status(percent: 31), by: agent.kind, ofAgent: other.agentID)
        #expect(project.listsTabRows(at: project.main.path))
        #expect(project.mainContextMeter == nil)
        #expect(project.contextMeter(of: first) == ContextMeter(percent: 53))
        #expect(project.contextMeter(of: second) == nil)

        let split = try #require(project.tabState.split(.stacked, kind: agent.kind, in: second))
        store.agentRuns.noteUsage(status(percent: 80), by: agent.kind, ofAgent: split.agentID)
        #expect(project.contextMeter(of: second) == ContextMeter(percent: 80))
        #expect(project.contextMeter(of: first) == ContextMeter(percent: 53))

        project.tabState.close(second, answer: .stop)
        #expect(!project.listsTabRows(at: project.main.path))
        #expect(project.mainContextMeter == ContextMeter(percent: 53))
    }

    @Test(
        "A workspace with several tabs leaves the meter to its tab rows",
        arguments: AgentUnderTest.all
    )
    func workspaceMeterPlacement(agent: AgentUnderTest) async throws {
        let harness = Harness(agent: agent)
        let project = await harness.open()
        let store = harness.store
        await project.creations.newWorkspace(agent: agent.kind)
        let workspace = try #require(project.workspaces.first)
        let first = try #require(project.tabs(for: workspace).first)
        let pane = try #require(first.orderedPanes.first)
        store.agentRuns.noteUsage(status(percent: 60), by: agent.kind, ofAgent: pane.agentID)
        #expect(project.contextMeter(for: workspace) == ContextMeter(percent: 60))

        _ = project.tabState.addTab(in: workspace.path, kind: .shell, start: nil)
        #expect(project.contextMeter(for: workspace) == nil)
        #expect(project.contextMeter(of: first) == ContextMeter(percent: 60))
    }

    @Test(
        "What the host tells of the usage is kept on the agent's pane, for the status bar",
        arguments: AgentUnderTest.all
    )
    func keptOnPane(agent: AgentUnderTest) async throws {
        let harness = Harness(agent: agent)
        let project = await harness.open()
        let store = harness.store
        let pane = try #require(project.tabState.newTab(agent.kind).orderedPanes.first)
        #expect(pane.usage == nil)
        store.agentRuns.noteUsage(status(percent: 60), by: agent.kind, ofAgent: pane.agentID)
        #expect(pane.usage == status(percent: 60))
        store.agentRuns.noteUsage(status(percent: 70), by: agent.kind, ofAgent: "nobody")
        #expect(pane.usage == status(percent: 60))
    }
}
