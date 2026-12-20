#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A tool an MCP server offers, as `tools/list` describes it.
package struct MCPTool: Codable, Sendable, Hashable {
    package var name: String
    package var description: String
    /// JSON Schema of the `arguments` object.
    package var inputSchema: JSONValue

    package init(name: String, description: String, inputSchema: JSONValue) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }

    /// The entry of `tools/list`.
    package var json: JSONValue {
        ["name": .string(name), "description": .string(description), "inputSchema": inputSchema]
    }
}

/// What a tool call returns to the agent: one text block, marked as an error when the call failed.
///
/// A failed call is a result, not a JSON-RPC error, so the agent reads the message and can recover.
package struct MCPToolResult: Sendable, Hashable {
    package var text: String
    package var isError: Bool

    package init(text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }

    /// A failed call with `message` for the agent.
    package static func error(_ message: String) -> MCPToolResult {
        MCPToolResult(text: message, isError: true)
    }

    /// The `result` of `tools/call`.
    package var json: JSONValue {
        var object: [String: JSONValue] = ["content": [["type": "text", "text": .string(text)]]]
        if isError { object["isError"] = true }
        return .object(object)
    }
}

/// The MCP server side of Streamable HTTP with plain JSON replies: no SSE stream, no session id.
///
/// Checked against Claude Code 2.1.300: it first sends `server/discover`, which gets "method not
/// found", then `initialize`. Requests the server answers by itself come back as ``Step/reply(_:)``;
/// those that need Drakkar's state come back as a step to finish with one of the response builders.
package enum MCPProtocol {
    /// Protocol versions the server speaks, newest first.
    package static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26"]
    /// Name in `serverInfo`, and the `mcp__<name>` prefix of the tools in Claude Code.
    package static let serverName = "drakkar"

    /// What to do with one POSTed message.
    package enum Step: Sendable, Hashable {
        /// A notification or a response: HTTP 202 without a body.
        case accepted
        /// The JSON-RPC response, ready to send with HTTP 200.
        case reply(Data)
        /// A body that is not a request: HTTP 400 with this JSON-RPC error.
        case rejected(Data)
        /// `initialize`; answer with ``initializeResponse(id:protocolVersion:serverVersion:instructions:)``.
        case initialize(id: RPCRequestID, protocolVersion: String)
        /// `tools/list`; answer with ``toolsResponse(id:tools:)``.
        case listTools(id: RPCRequestID)
        /// `tools/call` of a known tool; answer with ``callResponse(id:result:)``.
        case callTool(id: RPCRequestID, name: String, arguments: [String: JSONValue])
    }

    /// Whether `body` is a `tools/call` of the tool `name`, as a transport tells a long call before it is answered.
    package static func isCall(of name: String, in body: Data) -> Bool {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: body) else { return false }
        return json["method"]?.stringValue == "tools/call" && json["params"]?["name"]?.stringValue == name
    }

    /// Reads a POSTed body.
    ///
    /// - Parameters:
    ///   - body: The HTTP request body.
    ///   - knownTools: Names `tools/call` accepts; another name is an invalid-params error.
    /// - Returns: The step; batches are rejected, as no client Drakkar serves sends them.
    package static func step(
        for body: Data,
        knownTools: Set<String> = DrakkarMCPTools.names.union(FlowMCPTools.names)
            .union(WorkspaceSettingsMCPTools.names).union(BacklogMCPTools.names).union(AutomationMCPTools.names)
    ) -> Step {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: body) else {
            return .rejected(
                errorResponse(id: nil, RPCResponseError(code: RPCResponseError.parseError, message: "Parse error"))
            )
        }
        if json.arrayValue != nil {
            return .rejected(errorResponse(id: nil, invalidRequest("Batches are not supported")))
        }
        let message: RPCMessage
        do {
            message = try RPCMessage(json: json)
        } catch {
            return .rejected(errorResponse(id: nil, invalidRequest("Not a JSON-RPC request")))
        }
        switch message {
        case .notification, .response:
            return .accepted
        case .request(let id, let method, let params):
            return requestStep(id: id, method: method, params: params, knownTools: knownTools)
        }
    }

    private static func requestStep(id: RPCRequestID, method: String, params: JSONValue?, knownTools: Set<String>)
        -> Step
    {
        switch method {
        case "initialize":
            return .initialize(id: id, protocolVersion: negotiatedVersion(params?["protocolVersion"]?.stringValue))
        case "ping":
            return .reply(response(id: id, result: [:]))
        case "tools/list":
            return .listTools(id: id)
        case "tools/call":
            guard let name = params?["name"]?.stringValue else {
                return .reply(errorResponse(id: id, invalidParams("tools/call needs a tool name")))
            }
            guard knownTools.contains(name) else {
                return .reply(errorResponse(id: id, invalidParams("Unknown tool: \(name)")))
            }
            let arguments = params?["arguments"] ?? .null
            if arguments.isNull {
                return .callTool(id: id, name: name, arguments: [:])
            }
            guard let object = arguments.objectValue else {
                return .reply(errorResponse(id: id, invalidParams("Tool arguments must be an object")))
            }
            return .callTool(id: id, name: name, arguments: object)
        default:
            let error = RPCResponseError(code: RPCResponseError.methodNotFound, message: "Method not found: \(method)")
            return .reply(errorResponse(id: id, error))
        }
    }

    /// The error of a call no pane is named for, from the agent `kind`.
    package static func noAgent(_ kind: AgentKind) -> String {
        "Drakkar does not know which agent is calling: this \(kind.name) was not started in a Drakkar pane."
    }

    /// The version to answer `initialize` with: the client's when the server speaks it, the newest otherwise.
    package static func negotiatedVersion(_ requested: String?) -> String {
        if let requested, supportedVersions.contains(requested) {
            return requested
        }
        return supportedVersions[0]
    }

    /// Builds the response to `initialize`.
    ///
    /// - Parameters:
    ///   - id: The request id.
    ///   - protocolVersion: From ``Step/initialize(id:protocolVersion:)``.
    ///   - serverVersion: Drakkar's version for `serverInfo`.
    ///   - instructions: What the agent should know about its place in Drakkar; `nil` or empty adds none.
    /// - Returns: The JSON-RPC response body.
    package static func initializeResponse(
        id: RPCRequestID,
        protocolVersion: String,
        serverVersion: String,
        instructions: String?
    ) -> Data {
        var result: [String: JSONValue] = [
            "protocolVersion": .string(protocolVersion),
            "capabilities": ["tools": [:]],
            "serverInfo": ["name": .string(serverName), "version": .string(serverVersion)],
        ]
        if let instructions, !instructions.isEmpty {
            result["instructions"] = .string(instructions)
        }
        return response(id: id, result: .object(result))
    }

    /// The response to `tools/list`.
    package static func toolsResponse(id: RPCRequestID, tools: [MCPTool]) -> Data {
        response(id: id, result: ["tools": .array(tools.map(\.json))])
    }

    /// The response to `tools/call`.
    package static func callResponse(id: RPCRequestID, result: MCPToolResult) -> Data {
        response(id: id, result: result.json)
    }

    /// A JSON-RPC error response; `id` is `nil` when the request's id could not be read.
    package static func errorResponse(id: RPCRequestID?, _ error: RPCResponseError) -> Data {
        let errorJSON: JSONValue = ["code": .number(Double(error.code)), "message": .string(error.message)]
        return encode(["jsonrpc": "2.0", "id": id?.json ?? .null, "error": errorJSON])
    }

    private static func response(id: RPCRequestID, result: JSONValue) -> Data {
        encode(RPCMessage.response(id: id, result: .success(result)).json)
    }

    private static func invalidRequest(_ message: String) -> RPCResponseError {
        RPCResponseError(code: RPCResponseError.invalidRequest, message: message)
    }

    private static func invalidParams(_ message: String) -> RPCResponseError {
        RPCResponseError(code: RPCResponseError.invalidParams, message: message)
    }

    /// Encodes a message; values built from strings, integers and booleans always encode.
    private static func encode(_ json: JSONValue) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(json))
            ?? Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Internal error"}}"#.utf8)
    }
}
