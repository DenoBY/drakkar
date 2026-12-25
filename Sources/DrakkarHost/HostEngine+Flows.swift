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
}
