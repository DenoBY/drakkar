import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension MachineConnectionGateway {
    /// A server's gateway: the copy of the Mac's connections it keeps with the values the Mac sent, HTTP servers
    /// through `curl`, and SSH hosts with the key at this server's path for each.
    package static func server(
        connections: ServerAutomationConnections,
        processes: any ProcessRunner,
        environment: [String: String],
        folder: URL,
        home: String,
        journal: ConnectionCallJournal? = nil,
        log: DrakkarLog = .silent,
        callLimit: Duration = paneCallLimit,
        idleLimit: Duration = idleLimit
    ) -> MachineConnectionGateway {
        MachineConnectionGateway(
            program: "drakkar-host",
            connections: connections,
            servers: ServerGatewayServers(
                signIns: connections.signIns,
                processes: processes,
                environment: environment,
                folder: folder,
                log: log
            ),
            ssh: ServerGatewaySSH(connections: connections, processes: processes, home: home),
            journal: journal,
            log: log,
            callLimit: callLimit,
            idleLimit: idleLimit
        )
    }
}

extension ConnectionCallJournal {
    package init(inMachineFolder folder: URL, log: DrakkarLog) {
        // The daemon watches this folder for the calls of runs: nothing else may be in it.
        let own = folder.appending(path: "connection-calls", directoryHint: .isDirectory)
        self.init(
            file: own.appending(path: "calls.json", directoryHint: .notDirectory),
            lock: own.appending(path: ".lock", directoryHint: .notDirectory),
            dates: .standard,
            log: log
        )
    }
}

/// Starts a server's conversations: a stdio server as a process of this host, an HTTP server through `curl`.
private struct ServerGatewayServers: GatewayServers {
    let signIns: ConnectionSignIns
    let processes: any ProcessRunner
    let environment: [String: String]
    let folder: URL
    let log: DrakkarLog

    var clientVersion: String { "0" }

    func makeChannel(
        for resolved: ResolvedConnection,
        timeout: Duration
    ) throws(MCPClientError) -> any MCPChannel {
        switch resolved.connection.kind {
        case .mcpStdio(let server):
            return try MCPStdioChannel(
                server: server,
                environment: server.environment(over: environment, sessions: AgentDefinitions.known.sessionVariables),
                directory: folder,
                secrets: resolved.secrets,
                processes: processes,
                log: log
            )
        case .mcpHTTP(let server):
            return try MCPHTTPChannel(
                server: server,
                sendsKey: resolved.sendsKey,
                signIn: ServerSignIn(
                    connection: resolved.connection.name,
                    serverURL: server.url,
                    signIns: signIns,
                    poster: CurlSignInPoster(processes: processes, folder: folder)
                ),
                transport: MCPCurlTransport(processes: processes, folder: folder),
                timeout: timeout
            )
        case .ssh, .secret:
            throw .notAServer
        }
    }
}

/// The host's own sign-in to the MCP server of one connection.
private struct ServerSignIn: MCPSignInSource {
    let connection: String
    /// The server's address now: a sign-in to another resource is none.
    let serverURL: String
    let signIns: ConnectionSignIns
    let poster: any SignInPoster

    func authorization(rejected: String?) async -> String? {
        await signIns.authorization(of: connection, serverURL: serverURL, rejected: rejected, poster: poster)
    }
}

/// This server's `ssh`.
private struct ServerGatewaySSH: GatewaySSH {
    let connections: ServerAutomationConnections
    let processes: any ProcessRunner
    let home: String

    func exec(
        _ connection: String,
        command: String,
        timeout: Duration
    ) async -> Result<ProcessResult, SSHExecFailure> {
        await connections.exec(connection, command: command, timeout: timeout, processes: processes, home: home)
    }

    func transfer(
        _ connection: String,
        _ transfer: SSHFileTool.Transfer
    ) async -> Result<SSHFileTool.Copied, SSHExecFailure> {
        await connections.transfer(connection, transfer, processes: processes, home: home)
    }

    func place(of connection: String) async -> ConnectionFailure.SSHPlace? {
        await connections.sshPlace(of: connection)
    }
}
