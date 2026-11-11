/// A server started by a command, talking over its standard input and output.
package struct MCPStdioServer: Sendable, Hashable {
    package var command: String
    package var args: [String]
    package var env: [String: String]

    package init(command: String, args: [String] = [], env: [String: String] = [:]) {
        self.command = command
        self.args = args
        self.env = env
    }
}

/// A server reached by URL.
package struct MCPHTTPServer: Sendable, Hashable {
    package var url: String
    package var headers: [String: String]

    package init(url: String, headers: [String: String] = [:]) {
        self.url = url
        self.headers = headers
    }
}

// Their settings may hold secrets: neither prints them.
extension MCPStdioServer: CustomStringConvertible, CustomReflectable {
    package var description: String { "MCP stdio server" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

extension MCPHTTPServer: CustomStringConvertible, CustomReflectable {
    package var description: String { "MCP HTTP server" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}
