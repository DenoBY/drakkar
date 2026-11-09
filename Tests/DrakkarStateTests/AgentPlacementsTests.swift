import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarState

@Suite("This Mac's host knows the workspace of each pane's agent")
@MainActor
struct AgentPlacementsTests {
    @Test("A shell pane is placed in its tab's workspace when it starts and forgotten when its tab closes")
    func shellPane() async throws {
        let harness = Harness()
        let project = await harness.open()
        let engine = try #require(harness.hooks.engine.withLock { $0 })
        let tab = project.addTab(in: project.main.path, kind: .shell, start: nil)
        let pane = try #require(tab.orderedPanes.first)
        let main = AgentWorkspace(
            project: project.project.root.path(percentEncoded: false),
            folder: project.main.path.path(percentEncoded: false)
        )
        #expect(await eventually { engine.workspace(ofAgent: pane.agentID) == main })
        project.removeTab(tab)
        #expect(await eventually { engine.workspace(ofAgent: pane.agentID) == nil })
    }

    @Test("Scratch's agent is placed in no workspace")
    func scratch() async throws {
        let harness = Harness()
        _ = await harness.open()
        let engine = try #require(harness.hooks.engine.withLock { $0 })
        let agentID = try #require(await harness.scratchAgent())
        let pane = try #require(harness.store.scratch.pane)
        #expect(harness.store.agentPlacement(of: pane) == AgentPlacement(agentID: agentID, workspace: nil))
        #expect(engine.workspace(ofAgent: agentID) == nil)
    }
}
