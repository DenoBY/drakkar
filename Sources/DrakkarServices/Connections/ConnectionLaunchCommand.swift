import DrakkarModel
import Foundation

/// Why `mcp:launch` did not start a server, in words for the agent's log and the person.
package enum ConnectionLaunchError: Error, Sendable, Hashable, UserFacingError, CustomStringConvertible {
    case refused(ConnectionRefusal)
    case notAStdioServer(String)
    case programNotFound(connection: String)
    case execFailed(connection: String, reason: String)

    package var description: String {
        switch self {
        case .refused(let refusal):
            refusal.description
        case .notAStdioServer(let name):
            "\(name) isn't a server started by a command."
        case .programNotFound(let connection):
            "\(connection): its program was not found. Check the command, or install it."
        case .execFailed(let connection, let reason):
            "\(connection) could not start: \(reason)"
        }
    }
}

/// `Drakkar mcp:launch <connection>`: turns this process into one stdio server, with its own secrets only.
package struct ConnectionLaunchCommand: Sendable {
    /// What the process becomes.
    ///
    /// It prints nothing of its values.
    package struct Prepared: Sendable, CustomStringConvertible, CustomReflectable {
        package let executable: String
        package let arguments: [String]
        package let environment: [String: String]

        package var description: String { "a server's command" }
        package var customMirror: Mirror { Mirror(self, children: []) }
    }

    private let connections: ConnectionsConfig

    /// Creates the command.
    ///
    /// - Parameter connections: The connections, whose Keychain refuses dialogs: nobody may be at the Mac.
    package init(connections: ConnectionsConfig) {
        self.connections = connections
    }

    /// Works out what to start: only the last allowed config, and from Keychain only this connection's values.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - environment: This process's environment, which the agent gave it.
    /// - Returns: The process to become.
    /// - Throws: `ConnectionLaunchError`, for a config that was never allowed too: a command an agent wrote gets
    ///   no secret past Allow.
    package func prepare(
        _ name: String,
        environment: [String: String]
    ) async throws(ConnectionLaunchError) -> Prepared {
        let resolved: ResolvedConnection
        do throws(ConnectionRefusal) {
            resolved = try await connections.resolved(named: name)
        } catch {
            throw .refused(error)
        }
        guard case .mcpStdio(let server) = resolved.connection.kind else { throw .notAStdioServer(name) }
        var variables = ConnectionEnvironment.forServer(base: environment, server: server)
        for key in variables.keys where key.hasPrefix("DRAKKAR_") && server.env[key] == nil {
            variables[key] = nil
        }
        guard let program = SystemProcessRunner.resolve(server.command, searchPath: variables["PATH"]) else {
            throw .programNotFound(connection: name)
        }
        return Prepared(
            executable: program.path(percentEncoded: false),
            arguments: server.args,
            environment: variables
        )
    }

    /// Replaces this process with `prepared`: its standard streams stay the agent's own, untouched by Drakkar.
    ///
    /// - Parameters:
    ///   - prepared: What to become.
    ///   - name: The connection, for the error.
    /// - Returns: Only when it failed, with the reason.
    package static func become(_ prepared: Prepared, connection name: String) -> ConnectionLaunchError {
        let arguments = ([prepared.executable] + prepared.arguments).map { strdup($0) } + [nil]
        let variables = prepared.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        execve(prepared.executable, arguments, variables)
        return .execFailed(connection: name, reason: String(cString: strerror(errno)))
    }
}
