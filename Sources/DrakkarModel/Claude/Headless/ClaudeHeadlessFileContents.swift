#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The names and contents of the files of a run without a terminal, in its `filesFolder`.
///
///     <filesFolder>/mcp.json                                 the MCP config, owner-only
///     <filesFolder>/automation/.claude-plugin/plugin.json    the plugin of the skills
///     <filesFolder>/automation/skills/<name>/...             a copy of the automation's `skills/`
///
/// The plugin holds a copy of `skills/` and nothing else, so that `hooks/`, `.mcp.json` or `agents/` beside it
/// never load as parts of a plugin.
package enum ClaudeHeadlessFileContents {
    /// The name of the plugin and its folder: `claude` names the skills `automation:<name>`.
    package static let pluginName = "automation"
    /// The name of the file for `--mcp-config`.
    package static let mcpConfigName = "mcp.json"
    /// The plugin's manifest, relative to the plugin's folder.
    package static let manifestPath = ".claude-plugin/plugin.json"

    /// Returns `servers` in the format `--mcp-config` reads, each named as its tools' names spell it.
    ///
    /// - Throws: ``MCPServerNameClash`` for two servers spelled alike, which one entry can't hold; `EncodingError`
    ///   from `JSONEncoder`.
    package static func mcpConfigJSON(for servers: [AgentMCPServer]) throws -> Data {
        var block: [String: JSONValue] = [:]
        var names: [String: String] = [:]
        for server in servers {
            let key = ClaudeHeadlessCommand.mcpNamePart(server.name)
            if let other = names[key] { throw MCPServerNameClash(names: [other, server.name], spelled: key) }
            names[key] = server.name
            block[key] = entry(of: server.transport)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(JSONValue.object(["mcpServers": .object(block)]))
    }

    private static func entry(of transport: AgentMCPServer.Transport) -> JSONValue {
        func strings(_ map: [String: String]) -> JSONValue { .object(map.mapValues(JSONValue.string)) }
        switch transport {
        case .stdio(let server):
            return .object([
                "type": .string("stdio"),
                "command": .string(server.command),
                "args": .array(server.args.map(JSONValue.string)),
                "env": strings(server.env),
            ])
        case .http(let server):
            return .object([
                "type": .string("http"),
                "url": .string(server.url),
                "headers": strings(server.headers),
            ])
        }
    }

    /// Returns the plugin's manifest.
    ///
    /// - Throws: `EncodingError` from `JSONEncoder`.
    package static func manifestJSON() throws -> Data {
        try JSONEncoder().encode(
            JSONValue.object([
                "name": .string(pluginName),
                "version": .string("1.0.0"),
                "description": .string("The skills of one automation."),
                "author": .object(["name": .string("Drakkar")]),
            ])
        )
    }
}

/// Two servers `claude` would know by one name: one entry of `--mcp-config` can't hold both.
package struct MCPServerNameClash: Error, UserFacingError, CustomStringConvertible {
    package var names: [String]
    package var spelled: String

    package var description: String {
        "\(names.joined(separator: " and ")) are both \(spelled) for claude: rename one of them."
    }
}
