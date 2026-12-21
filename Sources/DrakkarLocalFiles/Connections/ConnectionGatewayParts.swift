import DrakkarModel

/// The connections a machine keeps, as its gateway reads them.
package protocol GatewayConnections: Sendable {
    /// Whether the agents of `target` reach `connection`: bound to its project, or any for Scratch; no for one that is
    /// not there.
    func reaches(_ connection: String, as target: ConnectionTarget) async throws(ConnectionCallRefusal) -> Bool

    /// The connection `name` as it may run on this machine, its `${NAME}` not filled in.
    func connection(named name: String) async throws(ConnectionCallRefusal) -> Connection

    /// The connection `name` with the values of the machine's own store filled in.
    func resolved(named name: String) async throws(ConnectionCallRefusal) -> ResolvedConnection
}

/// What starts a machine's conversations with MCP servers.
package protocol GatewayServers: Sendable {
    /// Drakkar's version for `clientInfo`.
    var clientVersion: String { get }

    /// Starts a conversation with the server of `connection`, a stdio server as its own process; nothing is sent yet.
    func makeChannel(
        for connection: ResolvedConnection,
        timeout: Duration
    ) throws(MCPClientError) -> any MCPChannel
}

/// How a machine signs in to the hosts of its SSH connections.
package protocol GatewaySSH: Sendable {
    func exec(
        _ connection: String,
        command: String,
        timeout: Duration
    ) async -> Result<ProcessResult, SSHExecFailure>

    /// Copies a file to or from the host of `connection` as `transfer` asks, its local path allowed.
    func transfer(
        _ connection: String,
        _ transfer: SSHFileTool.Transfer
    ) async -> Result<SSHFileTool.Copied, SSHExecFailure>

    /// Where `connection` signs in from here, as its failures name it; `nil` for one that is no longer there.
    func place(of connection: String) async -> ConnectionFailure.SSHPlace?
}
