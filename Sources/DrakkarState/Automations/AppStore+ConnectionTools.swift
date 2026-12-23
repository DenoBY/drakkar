import DrakkarModel
import DrakkarProtocol
import Foundation

// The connection tools of this Mac's agents, which this Mac's host answers over its connections as a server's host
// answers its own (`agent.tool`): the window tells only what it alone knows, the claim of its Scratch and the
// automations of every machine it shows, and learns what the agent changed from the host's events.
extension AppStore {
    /// Has this Mac's host run the connection tool `tool` for the agent of the pane `agentID`.
    func answerConnectionTool(_ tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        let users = tool == AutomationMCPTools.connectionDelete ? await connectionUsers(of: arguments["name"]) : []
        let caller = toolCaller(ofAgent: agentID)
        let facts = ConnectionToolFacts(users: users, place: caller.map(requestPlace(of:)))
        let context: ToolContext
        switch caller {
        case .project:
            context = .pane(.connection(facts))
        case .scratch(let pane):
            context = .scratch(.connection(facts, folder: pane.directory.path(percentEncoded: false)))
        case nil:
            return .error(DrakkarMCPTools.noPane(agentID))
        }
        switch await runInHost(tool, arguments: arguments, agentID: agentID, context: context) {
        case .success(let answer):
            return answer.result
        case .failure(let error):
            return .error(Self.hostToolFailure(tool, error, check: AutomationMCPTools.connectionList))
        }
    }

    /// The automations of every machine the window shows that use the connection `name`, read again; `nil` while the
    /// window has not read them yet.
    private func connectionUsers(of name: JSONValue?) async -> [ConnectionUser]? {
        guard automations.isLoaded else { return nil }
        await automations.refresh()
        guard let name = name?.stringValue else { return [] }
        return connections.users(of: name).map { ConnectionUser(name: $0.name, projectPath: $0.projectPath) }
    }
}
