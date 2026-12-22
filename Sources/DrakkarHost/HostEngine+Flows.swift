import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension HostEngine {
    /// Keeps a change of the flows the agent in the pane `agentID` asks for until a client of the Mac takes it
    /// (``EngineFlows/propose(_:by:agentID:on:)``).
    ///
    /// - Parameters:
    ///   - change: The change.
    ///   - agent: The agent that asks for it.
    ///   - agentID: Its pane, `nil` for an agent outside one.
    /// - Returns: The proposal.
    @discardableResult
    package func propose(_ change: FlowProposalChange, by agent: AgentKind, agentID: String?) -> FlowProposal {
        flows.propose(change, by: agent, agentID: agentID, on: self)
    }

    /// Gives the engine the URL its agents' hooks post to, which the plugins' checks name, and rebuilds them.
    ///
    /// Returns once rebuilt: an agent started after it gets the plugins of this address.
    ///
    /// - Parameter hookURL: `http://127.0.0.1:<port>/hook` of the machine's hook server.
    package func useFlowHookURL(_ hookURL: String) async {
        await flows.useHookURL(hookURL, on: self)
    }

    /// Links the plugin folder of the project laid out at `project`, and keeps it linked.
    package func linkFlowPlugins(ofProject project: URL) {
        flows.linkPlugins(of: [project], on: self)
    }

    /// Keeps where the workspaces of `project` live, as a client's `workspace.layout` does, for an engine made with a
    /// `listInventory` of its own, whose repositories its git cannot read.
    package func layOut(_ project: URL, as layout: WorktreeLayout) async {
        await lists.laidOut(project, as: layout)
        linkFlowPlugins(ofProject: project)
    }

    /// Answers the check of the flow line `request` names, within its line's budget (``HookWaits/flow(within:check:)``).
    ///
    /// - Returns: The agent's JSON output, empty when the line may not run, has nothing to say or outlasted its
    ///   budget; 400 for a request that names no line.
    nonisolated func flowCheckAnswer(_ request: HookRequest) async -> HookAnswer {
        guard let call = request.flow else { return .badRequest }
        return HookAnswer(output: await HookWaits.flow(within: call.deadline) { await self.flowCheckReply(request) })
    }

    package nonisolated func flowCheckReply(_ request: HookRequest) async -> Data? {
        guard let call = request.flow, let dialect = adapters[request.agent]?.agent.flowDialect else { return nil }
        return await flowChecks.reply(to: Data(request.body), dialect: dialect) {
            await self.flowCheckTarget(ofAgent: request.agentID, call)
        }
    }

    private func flowCheckTarget(ofAgent agentID: String?, _ call: FlowCheckCall) async -> FlowCheckTarget? {
        await flows.checkTarget(ofAgent: agentID, call, on: self)
    }
}
