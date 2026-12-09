import DrakkarCore
import DrakkarModel
import Foundation
import Synchronization

/// Why a step of the conversation with a server ended it.
enum MCPClientError: Error, Sendable, Hashable {
    /// A 401 the sign-in, if any, did not get past, with the challenge it came with.
    case needsSignIn(MCPOAuthChallenge?)
    case failed(String)
    /// A stdio server's program is not there.
    case notFound(program: String)
    /// A stdio server's program is there but did not start.
    case couldNotStart(program: String)
    /// A stdio server's program ended, with its code when it exited and the last lines it wrote to stderr.
    case exited(code: Int32?, output: String)
    /// Something answered, but not as an MCP server; the words say how.
    case notMCP(String)
    /// The server said nothing within this many seconds.
    case timedOut(seconds: Int)

    /// A JSON-RPC error answer; its message is the server's, in which ``MCPClient`` hides values.
    static func refused(_ method: String, _ error: RPCResponseError) -> MCPClientError {
        // A program that does not know `initialize` is no MCP server; a later refusal is the server's own.
        let words = "The server refused \(method): \(error.message)"
        return method == "initialize" ? .notMCP(words) : .failed(words)
    }

    /// Returns the error with each of `values` hidden in what the server wrote.
    func hiding(_ values: [String]) -> MCPClientError {
        guard !values.isEmpty else { return self }
        let hidden = AutomationScriptSecrets(hidden: values)
        switch self {
        case .failed(let words): return .failed(hidden.hiding(in: words))
        case .notMCP(let words): return .notMCP(hidden.hiding(in: words))
        case .exited(let code, let output): return .exited(code: code, output: hidden.hiding(in: output))
        case .needsSignIn, .notFound, .couldNotStart, .timedOut: return self
        }
    }

    /// The words for whoever reads why, an agent or the user.
    var text: String {
        switch self {
        case .needsSignIn: "The server asks you to sign in."
        case .failed(let reason), .notMCP(let reason): reason
        case .notFound(let program): "\(program) was not found. Check the command, or install it."
        case .couldNotStart(let program): "\(program) could not start."
        case .exited(_, let output):
            output.isEmpty ? "The server stopped before answering." : "The server stopped: \(output)"
        case .timedOut(let seconds): "The server did not answer within \(seconds) seconds."
        }
    }

    /// Returns the failure a test or a call shows, the values taken out of what the server wrote.
    ///
    /// - Parameters:
    ///   - kind: The connection's kind, which says what to check.
    ///   - secrets: The connection's values.
    /// - Returns: The failure.
    func failure(of kind: ConnectionKind, hiding secrets: ConnectionSecretSet) -> ConnectionFailure {
        let fix = Self.fix(for: kind)
        switch self {
        case .needsSignIn:
            return ConnectionFailure(
                .needsSignIn,
                detail: "The server asks you to sign in.",
                fix: "Sign in to it in Settings › Connections."
            )
        case .notFound(let program):
            return ConnectionFailure(.notFound(program: program), detail: "\(program) was not found.", fix: fix)
        case .couldNotStart(let program):
            return ConnectionFailure(.other("Didn't start"), detail: "\(program) could not start.", fix: fix)
        case .exited(let code, let output):
            let hidden = secrets.hiding(in: output)
            guard let code else {
                return ConnectionFailure(
                    .other("Stopped"),
                    detail: "The server stopped before it answered.",
                    fix: fix,
                    output: hidden
                )
            }
            return ConnectionFailure(
                .exited(code: code),
                detail: "The server exited with code \(code) before it answered.",
                fix: fix,
                output: hidden
            )
        case .timedOut(let seconds):
            return ConnectionFailure(
                .noAnswer(seconds: seconds),
                detail: "The server did not answer within \(seconds) s.",
                fix: fix
            )
        case .notMCP(let words):
            return ConnectionFailure(.notMCP, detail: secrets.hiding(in: words), fix: fix)
        case .failed(let words):
            let hidden = secrets.hiding(in: words)
            return ConnectionFailure(.other(ConnectionFailure.firstWords(of: hidden)), detail: hidden, fix: fix)
        }
    }

    private static func fix(for kind: ConnectionKind) -> String {
        switch kind {
        case .mcpHTTP: ConnectionFailure.httpServerFix
        case .mcpStdio: ConnectionFailure.stdioServerFix
        case .ssh: "Check Host, User and Port, and that this key is on the server."
        case .secret: ""
        }
    }
}

/// One conversation with a server, whatever carries it.
protocol MCPChannel: Sendable {
    /// Sends a request and returns the `result` of its answer.
    func request(id: Int, method: String, params: JSONValue?) async throws(MCPClientError) -> JSONValue
    /// Sends a notification, which gets no answer.
    func notify(method: String) async throws(MCPClientError)
    /// Ends the conversation and whatever carried it.
    func close() async
}

/// A client for testing a connection: stdio and HTTP, `initialize` and `tools/list`.
///
/// It is not the agent's client: it answers "does this work, and with what tools" and then closes.
package struct MCPClient: Sendable {
    /// How many pages of `tools/list` are read: a server that always has more must not keep a check going.
    private static let pageLimit = 50

    private var timeout: Duration
    private let clientVersion: String
    private let environment: @Sendable () -> [String: String]
    private let directory: URL
    /// This Mac's sign-ins, which an HTTP server whose config sends no key gets its token from.
    private var signIns: ConnectionSignIns?

    /// Makes a client.
    ///
    /// - Parameters:
    ///   - timeout: How long the whole conversation may take; a stdio server may be downloaded on its first start.
    ///   - clientVersion: Drakkar's version for `clientInfo`.
    ///   - environment: What a stdio server's environment starts from, before ``ConnectionEnvironment``.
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

    /// The same client with another limit on a conversation.
    package func with(timeout: Duration) -> MCPClient {
        var client = self
        client.timeout = timeout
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
        await converse(with: server).mapError { $0.failure(of: server.connection.kind, hiding: server.secrets) }
    }

    private func converse(with server: ResolvedConnection) async -> Result<[MCPTool], MCPClientError> {
        let timeout = timeout
        let timedOut = Mutex(false)
        let conversation = Task { () -> Result<[MCPTool], MCPClientError> in
            do throws(MCPClientError) {
                let channel = try makeChannel(for: server)
                do throws(MCPClientError) {
                    let tools = try await converse(over: channel)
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
        let timer = Task {
            try await Task.sleep(for: timeout)
            timedOut.withLock { $0 = true }
            conversation.cancel()
        }
        let result = await withTaskCancellationHandler {
            await conversation.value
        } onCancel: {
            conversation.cancel()
        }
        timer.cancel()
        // The timer cancels the conversation, whose own failure then only says the stream ended.
        if timedOut.withLock({ $0 }) { return .failure(.timedOut(seconds: Self.seconds(timeout))) }
        return result
    }

    /// Starts a conversation with the server of `resolved`, a stdio server as its own process; nothing is sent yet.
    func makeChannel(for resolved: ResolvedConnection) throws(MCPClientError) -> any MCPChannel {
        let connection = resolved.connection
        switch connection.kind {
        case .mcpStdio(let server):
            return try MCPStdioChannel(
                server: server,
                environment: ConnectionEnvironment.forServer(base: environment(), server: server),
                directory: directory,
                secrets: resolved.secrets
            )
        case .mcpHTTP(let server):
            let signIn = signIns.map { MCPSignInSource(signIns: $0, connection: connection.name) }
            return try MCPHTTPChannel(server: server, timeout: timeout, signIn: resolved.sendsKey ? nil : signIn)
        case .ssh, .secret:
            throw .failed("This connection is not an MCP server.")
        }
    }

    private func converse(over channel: any MCPChannel) async throws(MCPClientError) -> [MCPTool] {
        try await initialize(over: channel)
        return try await listTools(over: channel, firstID: 2)
    }

    /// Opens the conversation: `initialize` and its notification.
    func initialize(over channel: any MCPChannel) async throws(MCPClientError) {
        _ = try await channel.request(
            id: 1,
            method: "initialize",
            params: [
                "protocolVersion": .string(MCPProtocol.supportedVersions[0]),
                "capabilities": [:],
                "clientInfo": ["name": "Drakkar", "version": .string(clientVersion)],
            ]
        )
        try await channel.notify(method: "notifications/initialized")
    }

    /// Reads every page of `tools/list`, the requests numbered from `firstID`.
    func listTools(over channel: any MCPChannel, firstID: Int) async throws(MCPClientError) -> [MCPTool] {
        var tools: [MCPTool] = []
        var cursor: String?
        for page in 0..<Self.pageLimit {
            let result = try await channel.request(
                id: firstID + page,
                method: "tools/list",
                params: cursor.map { ["cursor": .string($0)] }
            )
            guard let listed = result["tools"]?.arrayValue else {
                throw .notMCP("The server's list of tools can't be read.")
            }
            tools += listed.compactMap(Self.tool)
            cursor = result["nextCursor"]?.stringValue
            if cursor == nil { break }
        }
        return tools
    }

    private static func tool(_ value: JSONValue) -> MCPTool? {
        guard let name = value["name"]?.stringValue else { return nil }
        return MCPTool(
            name: name,
            description: value["description"]?.stringValue ?? "",
            inputSchema: value["inputSchema"] ?? [:]
        )
    }

    static func seconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds)
    }
}
