/// A connection ready to start, with `${NAME}` replaced by its values: only ever the last allowed config.
///
/// It prints and reflects nothing but the name.
package struct ResolvedConnection: Sendable, Hashable {
    package let connection: Connection
    /// Its values, for hiding them in text that comes back from the server.
    package let secrets: ConnectionSecretSet
    /// Whether its config sends a key of its own (``MCPHTTPServer/sendsKey``), which only the config as written tells.
    package let sendsKey: Bool

    package init(connection: Connection, secrets: ConnectionSecretSet, sendsKey: Bool) {
        self.connection = connection
        self.secrets = secrets
        self.sendsKey = sendsKey
    }

    package func reached(through proxy: AgentProxy?) -> ResolvedConnection {
        guard let proxy else { return self }
        return ResolvedConnection(
            connection: connection,
            secrets: secrets.hiding(also: proxy.passwordSpellings),
            sendsKey: sendsKey
        )
    }

    /// The private key a pasted SSH key resolves to, `nil` for a key in a file or another kind.
    package var sshPrivateKey: String? {
        secrets.values[SSHServer.keySecretName]
    }
}

extension ResolvedConnection: CustomStringConvertible, CustomReflectable {
    package var description: String { connection.description }
    package var customMirror: Mirror { Mirror(self, children: []) }
}
