#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Answers one stdio MCP server's messages on `MCPProtocol`, one message per line.
///
/// The lines come and go where the server's process serves them (`MCPStdio` in the host).
package struct MCPStdioResponder: Sendable {
    /// The longest line read as a message; a longer one is dropped whole.
    package static let lineLimit = 16 * 1024 * 1024

    /// The names `tools/call` accepts.
    package let knownTools: Set<String>
    package let serverVersion: String
    package let tools: @Sendable () async -> [MCPTool]
    package let instructions: @Sendable () async -> String?
    package let call: @Sendable (String, [String: JSONValue]) async -> MCPToolResult

    /// Creates the responder.
    ///
    /// - Parameters:
    ///   - knownTools: The names `tools/call` accepts; any other is an error of the protocol.
    ///   - serverVersion: Drakkar's version, which `initialize` tells.
    ///   - tools: The tools `tools/list` gives, read afresh for each list.
    ///   - instructions: What `initialize` tells the agent, `nil` for nothing.
    ///   - call: Runs one tool.
    package init(
        knownTools: Set<String>,
        serverVersion: String,
        tools: @escaping @Sendable () async -> [MCPTool],
        instructions: @escaping @Sendable () async -> String?,
        call: @escaping @Sendable (String, [String: JSONValue]) async -> MCPToolResult
    ) {
        self.knownTools = knownTools
        self.serverVersion = serverVersion
        self.tools = tools
        self.instructions = instructions
        self.call = call
    }

    /// Returns the answer to one message, `nil` when it wants none.
    package func reply(to message: Data) async -> Data? {
        switch MCPProtocol.step(for: message, knownTools: knownTools) {
        case .accepted:
            return nil
        case .reply(let body), .rejected(let body):
            return body
        case .initialize(let id, let version):
            return MCPProtocol.initializeResponse(
                id: id,
                protocolVersion: version,
                serverVersion: serverVersion,
                instructions: await instructions()
            )
        case .listTools(let id):
            return MCPProtocol.toolsResponse(id: id, tools: await tools())
        case .callTool(let id, let name, let arguments):
            return MCPProtocol.callResponse(id: id, result: await call(name, arguments))
        }
    }
}
