/// A tool of an MCP server as agents name it in their hooks and transcripts: `mcp__drakkar__backlog_list`.
package struct MCPToolName: Sendable, Hashable {
    private static let prefix = "mcp__"

    var server: String
    var tool: String

    init(server: String, tool: String) {
        self.server = server
        self.tool = tool
    }

    init?(_ name: String) {
        guard name.hasPrefix(Self.prefix) else { return nil }
        let rest = name.dropFirst(Self.prefix.count)
        if let separator = rest.firstRange(of: "__") {
            server = String(rest[..<separator.lowerBound])
            tool = String(rest[separator.upperBound...])
        } else {
            server = String(rest)
            tool = ""
        }
    }

    /// `drakkar › backlog_list`; `nil` for a name without a server or a tool.
    var title: String? { server.isEmpty || tool.isEmpty ? nil : "\(server) › \(tool)" }

    package static func titleOrName(of name: String) -> String { MCPToolName(name)?.title ?? name }
}
