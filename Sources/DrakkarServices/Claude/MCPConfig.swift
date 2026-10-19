import DrakkarCore
import Foundation

/// The file passed to `claude --mcp-config` that connects agents to Drakkar's MCP server.
///
/// The server is `type: "http"` at `HookEndpoint.mcpURL`. The headers name the variables Drakkar
/// sets on every `claude` pane, and Claude Code expands `${VAR}` in them (checked with 2.1.300), so
/// the file holds no secret and each agent sends its own pane id. A Claude Code that stops expanding
/// them sends `${DRAKKAR_TOKEN}` itself: the hook server refuses it, says so through
/// `HookServer.unexpandedMCPHeaders`, and the window shows "claude can’t use Drakkar’s tools". Without
/// `--strict-mcp-config` the user's own MCP servers stay.
package enum MCPConfig {
    /// Name of the file in the Application Support folder.
    package static let fileName = "claude-mcp.json"
    /// The permission rule that lets every tool of the server run without asking.
    static let permission = "mcp__\(MCPProtocol.serverName)"

    /// The config JSON for `endpoint`.
    package static func json(for endpoint: HookEndpoint) -> Data {
        let server = Server(
            type: "http",
            url: endpoint.mcpURL.absoluteString,
            headers: [
                HookSettings.tokenHeader: "${\(ClaudeEnvironment.token)}",
                HookSettings.agentHeader: "${\(ClaudeEnvironment.agentID)}",
            ]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Only strings: encoding cannot fail.
        return (try? encoder.encode(File(mcpServers: [MCPProtocol.serverName: server]))) ?? Data()
    }

    /// Writes the config for `endpoint` into `folder`, owner-only, replacing the file of an earlier launch.
    ///
    /// - Returns: The path to pass to `claude --mcp-config`.
    /// - Throws: `PersistenceError.writeFailed`.
    package static func write(for endpoint: HookEndpoint, in folder: AppSupportFolder) throws(PersistenceError) -> URL {
        let file = folder.file(fileName)
        try JSONFile.write(json(for: endpoint), to: file)
        do {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: file.path(percentEncoded: false)
            )
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: error.localizedDescription)
        }
        return file
    }

    private struct File: Encodable {
        var mcpServers: [String: Server]
    }

    private struct Server: Encodable {
        var type: String
        var url: String
        var headers: [String: String]
    }
}
