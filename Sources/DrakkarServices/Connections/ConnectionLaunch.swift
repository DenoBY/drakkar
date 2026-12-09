import DrakkarCore
import DrakkarModel
import Foundation

/// A connection ready to start, with `${NAME}` replaced by its values: only ever the last allowed config.
///
/// It prints and reflects nothing but the name.
package struct ResolvedConnection: Sendable, Hashable {
    /// The connection with values filled in.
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

    /// The private key a pasted SSH key resolves to, `nil` for a key in a file or another kind.
    package var sshPrivateKey: String? {
        secrets.values[ConnectionSecrets.sshKeyName]
    }
}

extension ResolvedConnection: CustomStringConvertible, CustomReflectable {
    package var description: String { connection.description }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The subcommands of Drakkar's own binary that serve a connection to an agent.
package enum ConnectionCommand {
    /// `Drakkar mcp:launch <connection>` runs a stdio server with its own secrets.
    package static let launch = "mcp:launch"
    /// `Drakkar mcp:ssh <connection>` serves `<connection>.exec`.
    package static let ssh = "mcp:ssh"
}

/// Prints and reflects nothing but the name: an HTTP server's headers hold values, so whoever writes it down writes a
/// file with mode 0600, outside the agent's working folder, removed when the run ends.
extension AgentMCPServer: CustomStringConvertible, CustomReflectable {
    package var description: String { "MCP server \(name)" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

extension ConnectionsConfig {
    /// Selects what starts one connection: its last allowed config and that connection's values, nothing else.
    ///
    /// - Parameter name: The connection.
    /// - Returns: The config with values in.
    /// - Throws: `ConnectionRefusal`, for a config that was never allowed too.
    package func resolved(named name: String) async throws(ConnectionRefusal) -> ResolvedConnection {
        let connection = try allowedConnection(named: name)
        let values = try await secrets.select(for: connection)
        do throws(ConnectionConfigError) {
            return ResolvedConnection(
                connection: try connection.resolving(secrets: values.values),
                secrets: values,
                sendsKey: connection.sendsKey
            )
        } catch {
            // `select` read every name `resolving` wants; the settings cannot have changed in between.
            throw .secretMissing(connection: name, secret: connection.secretNames.first ?? name)
        }
    }

    /// Returns the servers to hand to an agent's adapter, from their last allowed configs.
    ///
    /// Only HTTP servers read Keychain: a stdio or SSH server reads its own when Drakkar's subcommand starts.
    ///
    /// - Parameters:
    ///   - names: The connections the automation has turned on.
    ///   - program: The path of Drakkar's own binary.
    /// - Returns: The servers, in the order of `names`.
    /// - Throws: `ConnectionRefusal` for the first that can't be used.
    package func agentServers(
        named names: [String],
        program: String
    ) async throws(ConnectionRefusal) -> [AgentMCPServer] {
        var spelled: [String: String] = [:]
        for name in names {
            if let other = spelled[ConnectionName.flat(name)], other != name { throw .sameForAgents(other, name) }
            spelled[ConnectionName.flat(name)] = name
        }
        var servers: [AgentMCPServer] = []
        for name in names {
            let transport: AgentMCPServer.Transport
            switch try allowedConnection(named: name).kind {
            case .mcpStdio:
                transport = .stdio(MCPStdioServer(command: program, args: [ConnectionCommand.launch, name]))
            case .ssh:
                transport = .stdio(MCPStdioServer(command: program, args: [ConnectionCommand.ssh, name]))
            case .mcpHTTP:
                guard case .mcpHTTP(let server) = try await resolved(named: name).connection.kind else {
                    throw .waitsForAllow(name)
                }
                transport = .http(server)
            case .secret:
                throw .notAServer(name)
            }
            servers.append(AgentMCPServer(name: name, transport: transport))
        }
        return servers
    }

    /// Tests one connection's last allowed config, reporting as it goes: `.connecting`, then the result.
    ///
    /// A config that waits for Allow is not started: its command would run before the user saw it.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - client: The client that talks to it.
    /// - Returns: The statuses; ending the iteration stops the check.
    package nonisolated func statuses(
        ofConnectionNamed name: String,
        client: MCPClient
    ) -> AsyncStream<MCPServerStatus> {
        AsyncStream { continuation in
            let check = Task {
                continuation.yield(.connecting)
                do throws(ConnectionRefusal) {
                    let connection = try await resolved(named: name)
                    continuation.yield(await client.signingIn(with: signIns).check(connection))
                } catch {
                    continuation.yield(.failed(reason: error.description))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in check.cancel() }
        }
    }
}

/// The environment of a stdio server.
package enum ConnectionEnvironment {
    /// Returns what a server gets: the caller's own without session and Drakkar variables and without what reads as
    /// a secret, whoever it was kept for, plus its `env`.
    ///
    /// A server is someone else's program: the only secrets it gets are those its config names.
    ///
    /// - Parameters:
    ///   - base: The environment to start from.
    ///   - server: The server, with values filled in.
    /// - Returns: The whole environment of its process.
    package static func forServer(base: [String: String], server: MCPStdioServer) -> [String: String] {
        let drakkar = [
            DrakkarEnvironment.token, DrakkarEnvironment.agentID, DrakkarEnvironment.hookURL,
            DrakkarEnvironment.statusLineNested,
        ]
        return SessionEnvironment.cleaned(base)
            .filter { !drakkar.contains($0.key) && !SecretVariableName.matches($0.key) }
            .merging(server.env) { _, own in own }
    }
}
