import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// This Mac's client of MCP servers, stdio and HTTP: it starts the conversations of the gateway of connections, and
/// tests a connection by `initialize` and `tools/list` alone, closing after.
package struct MCPClient: Sendable {
    private let timeout: Duration
    package let clientVersion: String
    private let environment: @Sendable () -> [String: String]
    private let directory: URL
    /// This Mac's sign-ins, which an HTTP server whose config sends no key gets its token from.
    private var signIns: ConnectionSignIns?

    /// Makes a client.
    ///
    /// - Parameters:
    ///   - timeout: How long the whole conversation of a test may take; a stdio server may be downloaded on its first start.
    ///   - clientVersion: Drakkar's version for `clientInfo`.
    ///   - environment: What a stdio server's environment starts from, before
    ///     ``MCPStdioServer/environment(over:sessions:)``.
    ///   - directory: Where a stdio server runs.
    package init(
        timeout: Duration = .seconds(30),
        clientVersion: String = "0",
        environment: @escaping @Sendable () -> [String: String] = { SessionEnvironment.current },
        directory: URL = FileManager.default.temporaryDirectory
    ) {
        self.timeout = timeout
        self.clientVersion = clientVersion
        self.environment = environment
        self.directory = directory
    }

    /// The same client, sending this Mac's sign-ins to HTTP servers whose config sends no key.
    package func signingIn(with signIns: ConnectionSignIns) -> MCPClient {
        var client = self
        client.signIns = signIns
        return client
    }

    /// Talks to one server, stopping it again before returning.
    ///
    /// - Parameter server: The allowed config with values in, from ``ConnectionsConfig/resolved(named:)``.
    /// - Returns: `.connected`, `.failed` or `.needsSignIn`, never `.connecting`.
    package func check(_ server: ResolvedConnection) async -> MCPServerStatus {
        switch await converse(with: server) {
        case .success(let tools): return .connected(tools: tools)
        case .failure(.needsSignIn): return .needsSignIn
        case .failure(let error): return .failed(reason: server.secrets.hiding(in: error.text))
        }
    }

    /// Starts one server, lists its tools and stops it again, for the user's test.
    ///
    /// - Parameter server: The config with values in: the last allowed one, or what a form holds.
    /// - Returns: The tools, or why the server did not give them.
    package func test(_ server: ResolvedConnection) async -> Result<[MCPTool], ConnectionFailure> {
        await converse(with: server).mapError { $0.failure(of: server) }
    }

    private func converse(with server: ResolvedConnection) async -> Result<[MCPTool], MCPClientError> {
        let conversation = Task { () -> Result<[MCPTool], MCPClientError> in
            do throws(MCPClientError) {
                let channel = try makeChannel(for: server, timeout: timeout)
                do throws(MCPClientError) {
                    try await channel.initialize(clientVersion: clientVersion)
                    let tools = try await channel.listTools(firstID: 2)
                    await channel.close()
                    return .success(tools)
                } catch {
                    await channel.close()
                    throw error
                }
            } catch {
                return .failure(error)
            }
        }
        if let result = await TimeLimit.run(within: timeout, { await conversation.value }) { return result }
        let isCancelled = Task.isCancelled
        conversation.cancel()
        // Awaited: the server is stopped before this returns.
        let stopped = await conversation.value
        return isCancelled ? stopped : .failure(.timedOut(seconds: Int(timeout.components.seconds)))
    }
}

extension MCPClient: GatewayServers {
    package func makeChannel(
        for resolved: ResolvedConnection,
        timeout: Duration
    ) throws(MCPClientError) -> any MCPChannel {
        let connection = resolved.connection
        switch connection.kind {
        case .mcpStdio(let server):
            let sessions = AgentDefinitions.known.sessionVariables
            return try MCPStdioChannel(
                server: server,
                environment: server.environment(over: environment(), sessions: sessions),
                directory: directory,
                secrets: resolved.secrets,
                processes: SystemProcessRunner()
            )
        case .mcpHTTP(let server):
            return try MCPHTTPChannel(
                server: server,
                sendsKey: resolved.sendsKey,
                signIn: signIns.map { MacSignIn(signIns: $0, connection: connection.name, serverURL: server.url) },
                transport: MCPURLSessionTransport(),
                timeout: timeout
            )
        case .ssh, .secret:
            throw .notAServer
        }
    }
}

/// This Mac's sign-in to the server of a connection, kept in Keychain.
private struct MacSignIn: MCPSignInSource {
    let signIns: ConnectionSignIns
    let connection: String
    /// The server's address now: a sign-in to another resource is none.
    let serverURL: String

    func authorization(rejected: String?) async throws(MCPClientError) -> String? {
        do throws(KeychainError) {
            guard let rejected else { return try await signIns.authorization(for: connection, serverURL: serverURL) }
            return try await signIns.authorization(for: connection, serverURL: serverURL, rejected: rejected)
        } catch {
            throw .failed("Keychain did not give the sign-in: \(ErrorText.of(error))")
        }
    }
}
