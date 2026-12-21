#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Who calls a connection through Drakkar.
///
/// Its folder is where an SSH connection's file tools copy to and from, beside the temporary folders; `nil` copies
/// nothing.
package enum ConnectionCaller: Sendable, Hashable {
    /// An agent of a project, by its root on the machine, which reaches what is bound to it, or of Scratch, which
    /// reaches every connection; the folder of its task; and its kind, `nil` when the caller did not tell it.
    case agent(ConnectionTarget, folder: String? = nil, kind: AgentKind? = nil)
    /// The agent of an automation's run: the tools the automation turned on, each `<connection>.<tool>`; and the
    /// automation's `data/`.
    case automation(tools: Set<String>, folder: String? = nil)

    /// The folder the file tools of an SSH connection copy in for it, beside the temporary ones; `nil` for none.
    package var localFolder: String? {
        switch self {
        case .agent(_, let folder, _), .automation(_, let folder): folder
        }
    }
}

/// Why a call to a connection did not go, in words for the agent.
package struct ConnectionCallRefusal: Error, Sendable, Hashable, UserFacingError, CustomStringConvertible {
    package var description: String
    /// Why the connection was not reached, as the journal of calls keeps it; `nil` when it was never tried.
    package var failure: ConnectionFailure?

    package init(_ description: String, failure: ConnectionFailure? = nil) {
        self.description = description
        self.failure = failure
    }
}

/// A machine's gateway of connections: the one way agents and automations reach MCP servers and SSH hosts.
///
/// It fills in the secrets from the machine's own store, keeps a stdio server running as long as calls come, and
/// checks each call against who makes it. Nothing of a key goes to the caller.
package protocol ConnectionGateway: Sendable {
    /// The tools of an MCP server or an SSH host, starting the server when it isn't running.
    ///
    /// - Parameters:
    ///   - connection: The connection's full name.
    ///   - caller: Who asks; an automation gets only the tools it turned on.
    /// - Returns: The tools, with their schemas.
    /// - Throws: ``ConnectionCallRefusal`` when the caller may not reach it or the server does not answer.
    func tools(of connection: String, for caller: ConnectionCaller) async throws(ConnectionCallRefusal) -> [MCPTool]

    /// The tools of an MCP server or an SSH host whoever may call it, starting the server when it isn't running: what
    /// `connection_list` shows and an automation's Tools can turn on.
    ///
    /// - Throws: ``ConnectionCallRefusal`` when it is not there to run or its server does not answer.
    func listedTools(of connection: String) async throws(ConnectionCallRefusal) -> [MCPTool]

    /// Calls one tool of a connection.
    ///
    /// - Parameters:
    ///   - connection: The connection's full name.
    ///   - tool: The tool's name, `exec` of an SSH host.
    ///   - arguments: The tool's arguments.
    ///   - caller: Who calls.
    /// - Returns: What the tool gave, or why it did not run.
    func call(
        _ connection: String,
        tool: String,
        arguments: [String: JSONValue],
        for caller: ConnectionCaller
    ) async -> MCPToolResult

    /// Stops every server it keeps, as its process ends: a server need not end with its input.
    func stopAll() async
}

/// `connection_call` and what `connection_list` says of each connection, as every machine's agents get them.
package enum ConnectionCallTool {
    /// The tool's name.
    package static let name = AutomationMCPTools.connectionCall
    /// What is told of a call whose caller went away before it ended.
    package static let stoppedWords = "The call was stopped."
    package static let mcpMethod = "tools/call"

    /// Returns the definition of `connection_call`.
    ///
    /// - Parameter isAutomation: Whether the caller is an automation's agent, which calls only the tools turned on for
    ///   it.
    /// - Returns: The tool.
    package static func definition(isAutomation: Bool = false) -> MCPTool {
        let whose =
            isAutomation
            ? "a tool this automation turned on"
            : "a tool of a connection \(AutomationMCPTools.connectionList) shows you"
        return MCPTool(
            name: name,
            description: "Call \(whose): an MCP server's tool, or exec, download or upload of an SSH host. Drakkar "
                + "makes the call with the connection's keys, which never reach you, the agent. "
                + "\(AutomationMCPTools.connectionList) shows the connections you can call, their tools and the "
                + "arguments each takes.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "connection": [
                        "type": "string",
                        "description": "The connection's name, <folder>.<name> for one in a folder.",
                    ],
                    "tool": ["type": "string", "description": "The tool's name, such as exec of an SSH host."],
                    "arguments": [
                        "type": "object",
                        "description": "The tool's arguments, as its input_schema in connection_list says.",
                    ],
                ],
                "required": ["connection", "tool"],
                "additionalProperties": false,
            ]
        )
    }

    /// What `connection_call` asks for.
    package struct Request: Sendable, Hashable {
        package var connection: String
        package var tool: String
        package var arguments: [String: JSONValue]
    }

    /// Reads the arguments of `connection_call`.
    ///
    /// - Returns: The request, or the error to give the agent.
    package static func request(from arguments: [String: JSONValue]) -> Result<Request, ConnectionCallRefusal> {
        if let unknown = arguments.keys.sorted().first(where: { !["connection", "tool", "arguments"].contains($0) }) {
            return .failure(ConnectionCallRefusal("`\(unknown)` is not an argument of \(name)."))
        }
        guard let connection = arguments["connection"]?.stringValue, !connection.isEmpty else {
            return .failure(
                ConnectionCallRefusal("`connection` is required: \(AutomationMCPTools.connectionList) shows them.")
            )
        }
        guard let tool = arguments["tool"]?.stringValue, !tool.isEmpty else {
            return .failure(
                ConnectionCallRefusal("`tool` is required: \(AutomationMCPTools.connectionList) shows them.")
            )
        }
        var toolArguments: [String: JSONValue] = [:]
        switch arguments["arguments"] {
        case .object(let object)?: toolArguments = object
        case nil, .null?: break
        default: return .failure(ConnectionCallRefusal("`arguments` must be an object."))
        }
        return .success(Request(connection: connection, tool: tool, arguments: toolArguments))
    }

    /// The refusal of a connection `caller` may not reach, which names nothing of whose it is; for Scratch, which
    /// reaches every one, of a connection there is not.
    package static func notYours(_ connection: String, of caller: ConnectionCaller) -> ConnectionCallRefusal {
        let whose: String
        switch caller {
        case .agent(.scratch, _, _): return ConnectionCallRefusal("There is no connection \(connection) here.")
        case .agent(.project, _, _): whose = "one of this project's connections"
        case .automation: whose = "turned on for this automation"
        }
        return ConnectionCallRefusal(
            "\(connection) is not \(whose): \(AutomationMCPTools.connectionList) shows them."
        )
    }

    /// The refusal of a tool an automation did not turn on.
    package static func toolOff(_ connection: String, _ tool: String) -> ConnectionCallRefusal {
        ConnectionCallRefusal(
            "\(connection).\(tool) is not turned on for this automation: the user turns it on in its Tools."
        )
    }

    /// Whether an automation that turned on `tools` may call `tool` of `connection`.
    package static func isOn(_ connection: String, _ tool: String, in tools: Set<String>) -> Bool {
        tools.contains("\(connection).\(tool)")
    }

    /// The tools as `connection_list` gives them: name, description and the schema of the arguments.
    package static func json(of tools: [MCPTool]) -> JSONValue {
        .array(
            tools.map { tool in
                [
                    "name": .string(tool.name),
                    "description": .string(tool.description),
                    "input_schema": tool.inputSchema,
                ]
            }
        )
    }

    /// The result of an MCP server's `tools/call` as a text for the agent: its text blocks, anything else as JSON.
    ///
    /// - Parameter result: The `result` of the answer.
    /// - Returns: What the agent gets.
    package static func result(of result: JSONValue) -> MCPToolResult {
        let isError = result["isError"]?.boolValue ?? false
        var parts: [String] = []
        for block in result["content"]?.arrayValue ?? [] {
            if block["type"]?.stringValue == "text", let text = block["text"]?.stringValue {
                parts.append(text)
            } else if let data = try? JSONEncoder().encode(block), let text = String(bytes: data, encoding: .utf8) {
                parts.append(text)
            }
        }
        if parts.isEmpty, let structured = result["structuredContent"],
            let data = try? JSONEncoder().encode(structured), let text = String(bytes: data, encoding: .utf8)
        {
            parts.append(text)
        }
        return MCPToolResult(text: parts.joined(separator: "\n"), isError: isError)
    }
}
