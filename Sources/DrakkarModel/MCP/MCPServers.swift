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

    /// Whether the config, as written before its values are filled in, sends a key of its own: a `${NAME}` in a
    /// header, or an `Authorization` header.
    ///
    /// The one test of every side: a server with a key is neither offered nor sent a sign-in, and its 401 says the key
    /// was refused; one without asks for a sign-in, whatever `${NAME}` its address holds.
    package var sendsKey: Bool {
        headers.contains { name, value in
            name.equalsIgnoringCase("Authorization") || !SecretReference.names(in: value).isEmpty
        }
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

extension MCPStdioServer {
    /// Returns the server with each `${NAME}` of its command, arguments and `env` replaced by its value in `values`.
    package func filled(with values: [String: String]) -> MCPStdioServer {
        func filled(_ text: String) -> String { SecretReference.substituting(in: text, values: values) }
        return MCPStdioServer(command: filled(command), args: args.map(filled), env: env.mapValues(filled))
    }

    /// Returns the whole environment of the server's process: `base` without the variables of a workspace and of
    /// `sessions`, without Drakkar's own and without what reads as a secret, whoever it was kept for, then its `env`.
    ///
    /// A server is someone else's program: the only secrets it gets are those its config names.
    ///
    /// - Parameters:
    ///   - base: The environment to start from, such as that of the agent that calls the server.
    ///   - sessions: The variables the agents' sessions set (``AgentDefinitions/sessionVariables``).
    /// - Returns: The environment; `env` as it is, so fill it in first.
    package func environment(over base: [String: String], sessions: [SessionVariables]) -> [String: String] {
        SessionVariables.cleaned(base, sessions: sessions)
            .filter { !$0.key.hasPrefix("DRAKKAR_") && !SecretVariableName.matches($0.key) }
            .merging(env) { _, own in own }
    }
}

extension MCPHTTPServer {
    /// Returns the server with each `${NAME}` of its URL and headers replaced by its value in `values`.
    package func filled(with values: [String: String]) -> MCPHTTPServer {
        func filled(_ text: String) -> String { SecretReference.substituting(in: text, values: values) }
        return MCPHTTPServer(url: filled(url), headers: headers.mapValues(filled))
    }
}
