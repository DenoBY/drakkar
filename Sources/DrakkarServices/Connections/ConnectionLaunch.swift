import DrakkarCore
import DrakkarModel
import Foundation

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
                    continuation.yield(.failed(reason: ErrorText.of(error)))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in check.cancel() }
        }
    }
}
