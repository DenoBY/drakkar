import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The file passed to `claude --mcp-config` that connects agents to Drakkar's MCP server.
///
/// The server is `type: "http"` at `HookAddress.mcpURL`. The headers name the variables Drakkar
/// sets on every `claude` pane, and Claude Code expands `${VAR}` in them (checked with 2.1.300), so
/// the file holds no secret and each agent sends its own pane id. A Claude Code that stops expanding
/// them sends `${DRAKKAR_TOKEN}` itself: the hook server refuses it, says so through
/// `HookServer.unexpandedMCPHeaders` with the agent from the literal `X-Drakkar-Agent-Kind`, and the
/// window shows "claude can’t use Drakkar’s tools". Without `--strict-mcp-config` the user's own MCP
/// servers stay.
package enum MCPConfig {
    /// Name of the file in the folder of the agents' files.
    package static let fileName = "claude-mcp.json"
    /// The permission rule that lets every tool of the server run without asking.
    static let permission = ClaudeCommandLine.toolsPermission
    /// How long Claude Code waits on a tool call of a stdio server that sends nothing before it drops the call.
    ///
    /// Its default, checked with 2.1.318: `CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT` or a server's `timeout` change it,
    /// `MCP_TOOL_TIMEOUT` does not. An HTTP server's default is 5 minutes (2.1.325), so Drakkar's server names this
    /// one as its `timeout`: a `connection_call` of a command over SSH runs for many minutes with nothing sent.
    package static let toolIdleLimit = HookLimits.standard.connectionCall

    /// The config JSON for `address`.
    package static func json(for address: HookAddress) -> Data {
        let server = Server(
            type: "http",
            url: address.mcpURL,
            headers: [
                HookHeader.token: HookGate.unexpandedToken,
                HookHeader.agent: "${\(DrakkarEnvironment.agentID)}",
                HookHeader.agentKind: AgentKind.claude.rawValue,
            ],
            timeout: Int(toolIdleLimit.components.seconds) * 1000
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Only strings and a number: encoding cannot fail.
        return (try? encoder.encode(File(mcpServers: [MCPProtocol.serverName: server]))) ?? Data()
    }

    /// Writes the config for `address` into `folder`, owner-only, replacing the file of an earlier launch.
    ///
    /// - Returns: The path to pass to `claude --mcp-config`.
    /// - Throws: ``AgentFileFailure`` when the file cannot be written.
    package static func write(for address: HookAddress, in folder: URL) throws(AgentFileFailure) -> URL {
        let file = folder.appending(path: fileName, directoryHint: .notDirectory)
        try AgentFileFailure.write(json(for: address), to: file, mode: 0o600)
        return file
    }

    private struct File: Encodable {
        var mcpServers: [String: Server]
    }

    private struct Server: Encodable {
        var type: String
        var url: String
        var headers: [String: String]
        /// Milliseconds a call may take, and be silent, before Claude Code drops it.
        var timeout: Int
    }
}
