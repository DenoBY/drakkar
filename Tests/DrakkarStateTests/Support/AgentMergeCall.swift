import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

extension ProjectStore {
    /// Has an agent call `merge_workspace` of `workspace` through Drakkar's MCP tools, as this Mac's host answers it.
    ///
    /// - Parameters:
    ///   - workspace: The workspace the call names.
    ///   - arguments: The call's other arguments, such as `delete`.
    ///   - caller: The pane of the agent that calls; `nil` for a new shell tab in the main checkout.
    /// - Returns: What the agent reads.
    /// - Throws: When the project has no app or the tab does not open.
    func mergeByAgent(
        _ workspace: WorkspaceModel,
        _ arguments: [String: JSONValue] = [:],
        caller: String? = nil
    ) async throws -> MCPToolResult {
        let app = try #require(app as? AppStore)
        let agent =
            try caller ?? #require(tabState.addTab(in: main.path, kind: .shell, start: nil).orderedPanes.first).agentID
        var arguments = arguments
        arguments["workspace"] = .string(toolName(of: workspace))
        return await AgentWorkspaceBroker(app: app).call(
            tool: DrakkarMCPTools.mergeWorkspace,
            arguments: arguments,
            agentID: agent
        )
    }
}
