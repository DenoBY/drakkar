import DrakkarModel

package enum MCPClientError: Error, Sendable, Hashable {
    /// A 401 the sign-in, if any, did not get past, with the challenge it came with.
    case needsSignIn(MCPOAuthChallenge?)
    case failed(String)
    case forbidden
    case notReachedThroughProxy(endpoint: String, reason: String)
    /// The server answered a request with an error of its own: the conversation goes on. `isWrongCall` when it did not
    /// take what the agent asked of a tool, such as a missing argument: the server works.
    case refused(String, isWrongCall: Bool)
    /// A stdio server's program is not there.
    case notFound(program: String)
    /// A stdio server's program is there but did not start.
    case couldNotStart(program: String)
    /// The program that carries the conversation, such as `curl`, did not run.
    case couldNotRun(program: String, reason: String)
    /// A stdio server's program ended, with its code when it exited and the last lines it wrote to stderr.
    case exited(code: Int32?, output: String)
    /// Something answered, but not as an MCP server; the words say how.
    case notMCP(String)
    case timedOut(seconds: Int)
    /// The call ended before it told anything of the server, for the reason given.
    case notTried(String)

    package static let notAServer = MCPClientError.failed("This connection is not an MCP server.")
    package static let badAddress = MCPClientError.failed(
        "This address can't be used. Check the \"url\" in the config."
    )
    /// The caller went away before the server answered.
    package static let cancelled = MCPClientError.notTried(ConnectionCallTool.stoppedWords)

    /// A JSON-RPC error answer; its message is the server's, in which the caller hides values.
    package static func refused(_ method: String, _ error: RPCResponseError) -> MCPClientError {
        let failure = ConnectionFailure.refused(method: method, message: error.message)
        if failure.cause == .notMCP { return .notMCP(failure.detail) }
        let isWrongCall = method == ConnectionCallTool.mcpMethod && error.code == RPCResponseError.invalidParams
        return .refused(failure.detail, isWrongCall: isWrongCall)
    }

    package func hiding(_ values: [String]) -> MCPClientError {
        let hidden = AutomationScriptSecrets(hidden: values)
        switch self {
        case .failed(let words): return .failed(hidden.hiding(in: words))
        case .refused(let words, let isWrongCall):
            return .refused(hidden.hiding(in: words), isWrongCall: isWrongCall)
        case .notMCP(let words): return .notMCP(hidden.hiding(in: words))
        case .exited(let code, let output): return .exited(code: code, output: hidden.hiding(in: output))
        case .notFound(let program): return .notFound(program: hidden.hiding(in: program))
        case .couldNotStart(let program): return .couldNotStart(program: hidden.hiding(in: program))
        case .couldNotRun(let program, let reason):
            return .couldNotRun(program: program, reason: hidden.hiding(in: reason))
        case .notTried(let words): return .notTried(hidden.hiding(in: words))
        case .notReachedThroughProxy(let endpoint, let reason):
            return .notReachedThroughProxy(endpoint: endpoint, reason: hidden.hiding(in: reason))
        case .needsSignIn, .timedOut, .forbidden: return self
        }
    }

    /// The words for whoever reads why, an agent or the user.
    package var text: String {
        switch self {
        case .needsSignIn: ConnectionFailure.needsSignIn.detail
        case .forbidden: ConnectionFailure.forbidden.detail
        case .notReachedThroughProxy(let endpoint, let reason):
            ConnectionFailure.notReached(through: endpoint, reason: reason).detail
        case .failed(let reason), .refused(let reason, _), .notMCP(let reason), .notTried(let reason): reason
        case .notFound(let program): ConnectionFailure.programNotFound(program).detail
        case .couldNotStart(let program): ConnectionFailure.programDidNotStart(program).detail
        case .couldNotRun(let program, let reason): "\(program) could not run: \(reason)"
        case .exited(_, let output): ConnectionFailure.serverStoppedWords(output: output)
        case .timedOut(let seconds): ConnectionFailure.noAnswer(seconds: seconds).detail
        }
    }

    /// Returns the failure a test or a call shows, the values taken out of what the server wrote.
    package func failure(of kind: ConnectionKind, hiding secrets: ConnectionSecretSet) -> ConnectionFailure {
        let fix = Self.fix(for: kind)
        switch self {
        case .needsSignIn:
            return .needsSignIn
        case .forbidden:
            return .forbidden
        case .notReachedThroughProxy(let endpoint, let reason):
            return .notReached(through: endpoint, reason: secrets.hiding(in: reason))
        case .notFound(let program):
            return .programNotFound(secrets.hiding(in: program))
        case .couldNotStart(let program):
            return .programDidNotStart(secrets.hiding(in: program))
        case .couldNotRun(let program, _):
            return ConnectionFailure(.other("Couldn't run \(program)"), detail: secrets.hiding(in: text), fix: fix)
        case .exited(let code, let output):
            return .serverStopped(code: code, output: secrets.hiding(in: output))
        case .timedOut(let seconds):
            return .noAnswer(seconds: seconds, fix: fix)
        case .notMCP(let words):
            return ConnectionFailure(.notMCP, detail: secrets.hiding(in: words), fix: fix)
        case .failed(let words), .refused(let words, _), .notTried(let words):
            let hidden = secrets.hiding(in: words)
            return ConnectionFailure(.other(ConnectionFailure.firstWords(of: hidden)), detail: hidden, fix: fix)
        }
    }

    /// Returns the failure a test or a call of `server` shows, its values taken out of what the server wrote; a 401
    /// of a server that sends a key of its own says the key was refused.
    package func failure(of server: ResolvedConnection) -> ConnectionFailure {
        failure(of: server.connection.kind, hiding: server.secrets).keyRefused(sendsKey: server.sendsKey)
    }

    /// Returns what an agent that called `server` reads, the server's values hidden, with the failure the journal of
    /// calls keeps; none for a call that tells nothing of the server.
    package func refusal(of server: ResolvedConnection) -> ConnectionCallRefusal {
        switch self {
        case .notTried, .refused(_, isWrongCall: true):
            return ConnectionCallRefusal(server.secrets.hiding(in: text))
        case .needsSignIn:
            let words = server.sendsKey ? ConnectionFailure.keyNotAcceptedWords : ConnectionFailure.needsSignInWords
            return ConnectionCallRefusal(words, failure: failure(of: server))
        default:
            return ConnectionCallRefusal(server.secrets.hiding(in: text), failure: failure(of: server))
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
