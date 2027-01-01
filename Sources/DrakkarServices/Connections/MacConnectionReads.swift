import DrakkarCore
import DrakkarModel
import Foundation

/// What the window reads of this Mac's connections past this Mac's host: the values an agent or a session starts with,
/// a connection with its values for a test or a sign-in, and what an automation's agent is given.
///
/// It changes nothing: the user and the agents change connections only through this Mac's host (`connectionBook.*`,
/// `agent.tool`), which keeps the Undo and the record of who changed what.
package struct MacConnectionReads: Sendable {
    let config: ConnectionsConfig

    package init(_ config: ConnectionsConfig) {
        self.config = config
    }

    /// The plain secrets the agents of `target` start with, by variable, as ``MacConnectionsBook`` gives them.
    package func agentEnvironment(for target: ConnectionTarget) async -> [String: String] {
        await MacConnectionsBook.environment(for: target, in: config.snapshot(), secrets: config.secrets)
    }

    package func snapshot() async -> ConnectionsSnapshot { await config.snapshot() }

    /// The values of the secrets of `connection`, by their names.
    ///
    /// - Throws: `ConnectionRefusal` for a value Keychain does not give.
    package func values(of connection: Connection) async throws(ConnectionRefusal) -> [String: String] {
        try await config.secrets.select(for: connection).values
    }

    /// The last allowed config of the connection `name`, with its values in.
    ///
    /// - Throws: `ConnectionRefusal`, for a config that was never allowed too.
    package func resolved(named name: String) async throws(ConnectionRefusal) -> ResolvedConnection {
        try await config.resolved(named: name)
    }

    /// Tests the last allowed config of the connection `name` with `client`, reporting as it goes.
    package func statuses(ofConnectionNamed name: String, client: MCPClient) -> AsyncStream<MCPServerStatus> {
        config.statuses(ofConnectionNamed: name, client: client)
    }
}

extension AutomationAgentServers {
    /// Returns the servers the agent of a session that goes on from a run of `automation` gets, as its run's did.
    ///
    /// - Throws: `ConnectionRefusal` for the first connection its project may not reach.
    package static func servers(
        of automation: Automation,
        run: UUID,
        folder: AppSupportFolder,
        connections: MacConnectionReads,
        program: String
    ) async throws(ConnectionRefusal) -> [AgentMCPServer] {
        try await servers(of: automation, run: run, folder: folder, connections: connections.config, program: program)
    }
}
