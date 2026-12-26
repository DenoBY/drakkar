/// An MCP server of the user's `config.toml`, as Codex itself reads it.
package struct CodexUserServer: Sendable, Hashable {
    package var name: String
    package var hasURL: Bool

    package init(name: String, hasURL: Bool) {
        self.name = name
        self.hasURL = hasURL
    }

    /// The servers in the answer to `config/read`; `nil` for an answer of another form.
    package static func all(inConfig answer: JSONValue) -> [CodexUserServer]? {
        guard let config = answer["config"]?.objectValue else { return nil }
        let servers = config["mcp_servers"]?.objectValue ?? [:]
        return servers.sorted { $0.key < $1.key }.map { CodexUserServer(name: $0.key, hasURL: $0.value["url"] != nil) }
    }

    /// Codex takes a server without its way to start for a broken one, and one with two for broken too.
    var turnedOff: String {
        let start = hasURL ? #"url="http://127.0.0.1:1""# : #"command="false""#
        return "\(CodexConfig.text(name))={\(start),enabled=false}"
    }
}
