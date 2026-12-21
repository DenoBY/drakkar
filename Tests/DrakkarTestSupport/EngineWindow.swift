import DrakkarHost
import DrakkarModel

package struct EngineWindow: MCPToolHandler {
    private weak let engine: HostEngine?

    package static func open(on engine: HostEngine) {
        engine.provideMCPTools(EngineWindow(engine: engine))
    }

    package func tools(forAgent agentID: String) async -> [MCPTool] {
        await engine?.ownTools(for: .defaultAgent).tools(forAgent: agentID) ?? []
    }

    package func instructions(forAgent agentID: String) async -> String? {
        await engine?.ownTools(for: .defaultAgent).instructions(forAgent: agentID)
    }

    package func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        guard let engine else { return .error(DrakkarMCPTools.noPane(agentID)) }
        return await engine.ownTools(for: .defaultAgent).call(tool: tool, arguments: arguments, agentID: agentID)
    }
}
