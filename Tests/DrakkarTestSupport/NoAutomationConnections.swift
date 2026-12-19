import DrakkarModel
import Foundation

/// Connections for automations that never run: none stands, none is reached.
package struct NoAutomationConnections: AutomationConnectionSource {
    package init() {}

    package func stands(_ automation: Automation) async -> Bool { false }
    package func unboundConnection(of tools: [String], projectPath: String?) async -> String? { nil }
    package func checkReach(of automation: Automation) async throws(AutomationConnectionRefusal) {}
    package func tools(of automation: Automation) async -> [AgentHeadlessTool] { AutomationInboxTools.always }
    package func servers(of automation: Automation, run: UUID) async throws(AutomationConnectionRefusal)
        -> [AgentMCPServer]
    {
        []
    }
    package func turnedOff(for automation: Automation) async -> [String] {
        []
    }

    package func secrets(of automation: Automation) async throws(AutomationConnectionRefusal)
        -> AutomationScriptSecrets
    {
        AutomationScriptSecrets()
    }
    package func gateway(forRun run: UUID) -> any ConnectionGateway { NoConnectionGateway() }
    package func connectionServers(of automation: Automation) async -> [String] { [] }
    package func sshNames(of automation: Automation) async -> [String] { [] }
    package func writeSSHCommand(for names: [String], in folder: URL) throws {}
    package func removeLeftovers(olderThan moment: Date) {}
}

/// A gateway that reaches nothing.
package struct NoConnectionGateway: ConnectionGateway {
    package init() {}

    package func tools(of connection: String, for caller: ConnectionCaller) async throws(ConnectionCallRefusal)
        -> [MCPTool]
    {
        throw ConnectionCallRefusal("No connections here.")
    }

    package func listedTools(of connection: String) async throws(ConnectionCallRefusal) -> [MCPTool] {
        throw ConnectionCallRefusal("No connections here.")
    }

    package func call(
        _ connection: String,
        tool: String,
        arguments: [String: JSONValue],
        for caller: ConnectionCaller
    ) async -> MCPToolResult {
        .error("No connections here.")
    }

    package func stopAll() async {}
}
