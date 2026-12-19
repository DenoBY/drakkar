import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

/// A window's word that the caller of `agent.tool` is its Scratch's agent: the engine takes it for no pane it placed in
/// a project, and on a server for no backlog or flow tool, which only this Mac's host answers Scratch.
@Suite("Scratch a window claims for a call")
struct ScratchClaimTests {
    private static let listed = ListedProject(name: "shop", root: "/projects/shop")

    private func call(_ server: ToolServer, _ params: AgentToolParams) async throws -> AgentToolAnswer {
        try await server.client.agentTool(params)
    }

    @Test("A pane placed in a project gets no tool of Scratch")
    func placedPane() async throws {
        let server = try await ToolServer()
        try await server.tell()
        let refusal = HostEngine.notScratch("main")
        let backlog = try await call(
            server,
            AgentToolParams(
                agentID: "main",
                tool: BacklogMCPTools.backlogList,
                arguments: [BacklogMCPTools.backlogOfKey: "shop"],
                context: .scratch(.backlog(BacklogToolFacts(projects: [Self.listed], open: nil)))
            )
        )
        #expect(backlog.isError && backlog.text == refusal, "\(backlog.text)")
        let flow = try await call(
            server,
            AgentToolParams(
                agentID: "main",
                tool: FlowMCPTools.flowsList,
                arguments: [:],
                context: .scratch(.flow(chosenBy: [:]))
            )
        )
        #expect(flow.isError && flow.text == refusal, "\(flow.text)")
        let automation = try await call(
            server,
            AgentToolParams(
                agentID: "main",
                tool: AutomationMCPTools.automationList,
                arguments: [:],
                context: .scratch(.automation(AutomationToolFacts(projects: [Self.listed], takenNames: [])))
            )
        )
        #expect(automation.isError && automation.text == refusal, "\(automation.text)")
        // Its own call, without the claim, still reaches its project's backlog.
        let own = try await call(
            server,
            AgentToolParams(agentID: "main", tool: BacklogMCPTools.backlogList, arguments: [:])
        )
        #expect(!own.isError, "\(own.text)")
        await server.finish()
    }

    @Test("A server answers no backlog or flow tool of a window's Scratch")
    func scratchOnServer() async throws {
        let server = try await ToolServer()
        let backlog = try await call(
            server,
            AgentToolParams(
                agentID: "scratch",
                tool: BacklogMCPTools.backlogList,
                arguments: [BacklogMCPTools.backlogOfKey: "shop"],
                context: .scratch(.backlog(BacklogToolFacts(projects: [Self.listed], open: nil)))
            )
        )
        #expect(
            backlog.isError && backlog.text == DrakkarMCPTools.noTool(BacklogMCPTools.backlogList),
            "\(backlog.text)"
        )
        let flow = try await call(
            server,
            AgentToolParams(
                agentID: "scratch",
                tool: FlowMCPTools.flowGet,
                arguments: ["flow": "default"],
                context: .scratch(.flow(chosenBy: [:]))
            )
        )
        #expect(flow.isError && flow.text == DrakkarMCPTools.noTool(FlowMCPTools.flowGet), "\(flow.text)")
        await server.finish()
    }
}
