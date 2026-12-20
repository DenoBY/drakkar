import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The window's MCP server lists this Mac's agents the tools and instructions this Mac's host gives them, as a server's
/// `/mcp` gives its own: the window builds neither.
@Suite("The tools the window lists its agents", .hangGuard)
@MainActor
struct WindowToolListTests {
    @Test("A workspace's pane and Scratch get the host's list and instructions; a pane the window lacks, nothing")
    func fromTheHost() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-3"]))
        let project = await harness.open()
        let workspace = try #require(project.workspaces.first)
        let pane = try #require(
            project.tabState.addTab(in: workspace.path, kind: .claude, start: nil).orderedPanes.first
        )
        let scratch = try #require(await harness.scratchAgent())
        let tools = DrakkarTools(app: harness.store)
        let client = harness.thisMac.client

        let paneList = try await client.agentToolList(
            AgentToolListParams(
                agentID: pane.agentID,
                agent: .claude,
                caller: .pane(branchTypes: harness.store.settings.branchTypes)
            )
        )
        #expect(!paneList.tools.isEmpty && paneList.instructions?.contains("in workspace ws-3 of project") == true)
        #expect(await tools.tools(forAgent: pane.agentID) == paneList.tools)
        #expect(await tools.instructions(forAgent: pane.agentID) == paneList.instructions)

        let scratchList = try await client.agentToolList(
            AgentToolListParams(
                agentID: scratch,
                agent: .claude,
                caller: .scratch(projects: harness.store.toolProjects)
            )
        )
        #expect(scratchList.tools.map(\.name).contains(FlowMCPTools.flowsList))
        #expect(!scratchList.tools.map(\.name).contains(DrakkarMCPTools.createWorkspaces))
        #expect(await tools.tools(forAgent: scratch) == scratchList.tools)
        #expect(await tools.instructions(forAgent: scratch) == scratchList.instructions)

        #expect(await tools.tools(forAgent: "stranger").isEmpty)
        #expect(await tools.instructions(forAgent: "stranger") == nil)
        let refused = await tools.call(tool: DrakkarMCPTools.listWorkspaces, arguments: [:], agentID: scratch)
        #expect(refused.isError && refused.text == DrakkarMCPTools.notInScratch(DrakkarMCPTools.listWorkspaces))
    }
}
