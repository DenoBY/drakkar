import DrakkarModel
import DrakkarProtocol
import Foundation

private nonisolated let toolListLog = DrakkarLog(.agents)

// What Drakkar's MCP server on this Mac lists its agents and tells them where they run, as a server's `/mcp` does its
// own: this Mac's host words both (`agent.toolList`); the window tells who asks and what only it knows.
extension AppStore {
    /// The tools and instructions of the agent of the pane `agentID`, from this Mac's host once it learned where every
    /// pane is and has the preferences, the records of the workspaces of several repositories and the last runs.
    ///
    /// - Returns: The host's list; none for a pane the window does not know, or when the host did not answer.
    func toolList(forAgent agentID: String) async -> AgentToolList {
        do {
            return try await listedTools(forAgent: agentID)
        } catch {
            toolListLog.error("This Mac's host did not list an agent's tools", error: error)
            return .none
        }
    }

    /// The tools and instructions of the agent of the pane `agentID` as this Mac's host lists them.
    ///
    /// - Returns: The host's list; none for a pane the window does not know.
    /// - Throws: Why the host did not answer.
    func listedTools(forAgent agentID: String) async throws -> AgentToolList {
        let params: AgentToolListParams
        switch toolCaller(ofAgent: agentID) {
        case .project(let place):
            await services.preferences?.flush()
            await workspaceGroups.records.flush()
            for store in [place.project] + place.project.members { await store.services.workspaceRuns.saved() }
            let listed = AgentWorkspaceBroker.lists(place.tab, in: place.project)
            let caller = AgentToolListCaller.pane(branchTypes: settings.branchTypes, listed: listed)
            params = AgentToolListParams(agentID: agentID, agent: place.pane.kind, caller: caller)
        case .scratch(let pane):
            params = AgentToolListParams(agentID: agentID, agent: pane.kind, caller: .scratch(projects: toolProjects))
        case nil:
            return .none
        }
        agentRuns.placeAgents()
        return try await agentRuns.agentPlacements.toolList(params)
    }
}
