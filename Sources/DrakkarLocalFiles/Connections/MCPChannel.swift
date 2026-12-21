import DrakkarModel

/// One conversation with a server, whatever carries it.
package protocol MCPChannel: Sendable {
    /// Sends a request and returns the `result` of its answer.
    func request(id: Int, method: String, params: JSONValue?) async throws(MCPClientError) -> JSONValue
    /// Sends a notification, which gets no answer.
    func notify(method: String) async throws(MCPClientError)
    /// Ends the conversation and whatever carried it, and returns once a stdio server's process is gone.
    func close() async
}

package enum MCPToolPages {
    /// How many pages of `tools/list` are read: a server that always has more must not keep a caller waiting.
    package static let limit = 50
}

extension MCPChannel {
    /// Opens the conversation: `initialize`, request 1, and its notification.
    package func initialize(clientVersion: String) async throws(MCPClientError) {
        _ = try await request(
            id: 1,
            method: "initialize",
            params: [
                "protocolVersion": .string(MCPProtocol.supportedVersions[0]),
                "capabilities": [:],
                "clientInfo": ["name": "Drakkar", "version": .string(clientVersion)],
            ]
        )
        try await notify(method: "notifications/initialized")
    }

    /// Reads every page of `tools/list`, at most ``MCPToolPages/limit``, the requests numbered from `firstID`.
    package func listTools(firstID: Int) async throws(MCPClientError) -> [MCPTool] {
        var tools: [MCPTool] = []
        var cursor: String?
        for page in 0..<MCPToolPages.limit {
            let result = try await request(
                id: firstID + page,
                method: "tools/list",
                params: cursor.map { ["cursor": .string($0)] }
            )
            guard let listed = result["tools"]?.arrayValue else {
                throw .notMCP("The server's list of tools can't be read.")
            }
            tools += listed.compactMap(MCPTool.init(listed:))
            cursor = result["nextCursor"]?.stringValue
            if cursor == nil { break }
        }
        return tools
    }
}

extension MCPTool {
    /// A tool as `tools/list` gives it; `nil` without a name.
    fileprivate init?(listed value: JSONValue) {
        guard let name = value["name"]?.stringValue else { return nil }
        self.init(
            name: name,
            description: value["description"]?.stringValue ?? "",
            inputSchema: value["inputSchema"] ?? [:]
        )
    }
}
