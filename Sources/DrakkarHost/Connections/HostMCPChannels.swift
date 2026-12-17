import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One conversation of a server's gateway with a connection's MCP server.
protocol HostMCPChannel: Sendable {
    /// Sends a request and returns the `result` of its answer.
    func request(id: Int, method: String, params: JSONValue?) async throws(ConnectionCallRefusal) -> JSONValue
    /// Sends a notification, which gets no answer.
    func notify(method: String) async throws(ConnectionCallRefusal)
    /// Ends the conversation and whatever carried it, and returns once a server's process is gone.
    func close() async
}

/// MCP over a stdio server's input and output, one JSON message a line: the server is a process of this host.
actor HostStdioChannel: HostMCPChannel {
    /// The longest line read: a server that never ends one must not grow this without limit.
    private static let lineLimit = 16 * 1024 * 1024
    private static let stderrLines = 3

    private let command: String
    private let input = ProcessInput()
    private let stop = ProcessStop()
    private var output: AsyncStream<ProcessEvent?>.Iterator
    private let reading: Task<Void, Never>
    private var ended = false
    /// The code the server exited with, once it did.
    private var exitCode: Int32?
    private var errors = CommandOutputTail()
    private var buffer = Data()

    /// Starts the server through `env`, which finds its program in the `PATH` of `environment`.
    init(server: MCPStdioServer, environment: [String: String], directory: URL, processes: any ProcessRunner) {
        command = server.command
        var request = ProcessRequest(
            executable: "/usr/bin/env",
            arguments: [server.command] + server.args,
            currentDirectory: directory,
            environment: environment,
            terminationGrace: .seconds(5)
        )
        request.inheritsEnvironment = false
        request.streamedInput = input
        request.stop = stop
        // `npx` and the like run the server as their child, which a stop of `env` alone would leave running.
        request.stopsProcessGroup = true
        let events = processes.stream(request)
        let (received, deliver) = AsyncStream.makeStream(of: ProcessEvent?.self)
        output = received.makeAsyncIterator()
        reading = Task {
            do {
                for try await event in events { deliver.yield(event) }
            } catch {
                deliver.yield(nil)
            }
            deliver.finish()
        }
    }

    func request(id: Int, method: String, params: JSONValue?) async throws(ConnectionCallRefusal) -> JSONValue {
        let wanted = RPCRequestID.number(id)
        await send(.request(id: wanted, method: method, params: params))
        while true {
            switch try await nextMessage() {
            case .response(wanted, let result):
                switch result {
                case .success(let value): return value
                case .failure(let error):
                    throw HostMCPFailures.refused(method, error, fix: ConnectionFailure.stdioServerFix)
                }
            case .request(let other, let serverMethod, _):
                let answer: Result<JSONValue, RPCResponseError> =
                    serverMethod == "ping"
                    ? .success([:])
                    : .failure(RPCResponseError(code: RPCResponseError.methodNotFound, message: "Not supported"))
                await send(.response(id: other, result: answer))
            case .response, .notification:
                continue
            }
        }
    }

    func notify(method: String) async {
        await send(.notification(method: method, params: nil))
    }

    func close() async {
        ended = true
        input.close()
        // SIGTERM, then SIGKILL after the grace; the output ends with the exit.
        stop.stop()
        await reading.value
    }

    private func send(_ message: RPCMessage) async {
        guard var line = try? JSONEncoder().encode(message.json) else { return }
        line.append(0x0A)
        await input.write(Array(line))
    }

    /// The next message; a line that is none, such as a banner some servers print, is passed over.
    private func nextMessage() async throws(ConnectionCallRefusal) -> RPCMessage {
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                defer { buffer = Data(buffer[buffer.index(after: newline)...]) }
                if let json = try? JSONDecoder().decode(JSONValue.self, from: line),
                    let message = try? RPCMessage(json: json)
                {
                    return message
                }
                continue
            }
            guard buffer.count <= Self.lineLimit else {
                let words = "The server wrote more than it should without ending a line."
                throw ConnectionCallRefusal(
                    words,
                    failure: ConnectionFailure(.notMCP, detail: words, fix: ConnectionFailure.stdioServerFix)
                )
            }
            try await read()
        }
    }

    private func read() async throws(ConnectionCallRefusal) {
        guard !ended else { throw stopped }
        var reader = output
        let next = await reader.next(isolation: self)
        output = reader
        switch next {
        case .some(.some(.stdout(let data))): buffer.append(data)
        case .some(.some(.stderr(let data))): errors.append(data)
        case .some(nil):
            ended = true
            let words = "\(command) could not start."
            throw ConnectionCallRefusal(
                words,
                failure: ConnectionFailure(.other("Didn't start"), detail: words, fix: ConnectionFailure.stdioServerFix)
            )
        case .some(.some(.exited(let code))):
            ended = true
            exitCode = code
            throw stopped
        case nil:
            ended = true
            throw stopped
        }
    }

    /// The code `env` exits with for a program it did not find.
    private static let notFoundCode: Int32 = 127

    /// The server's end as the agent and the journal of calls read it.
    private var stopped: ConnectionCallRefusal {
        let tail = errors.kept.lossyUTF8.trimming(.whitespacesAndNewlines)
        let lastLines = tail.split(separator: "\n").suffix(Self.stderrLines).joined(separator: "\n")
        let words = lastLines.isEmpty ? "The server stopped before answering." : "The server stopped: \(lastLines)"
        let fix = ConnectionFailure.stdioServerFix
        let failure: ConnectionFailure
        switch exitCode {
        case Self.notFoundCode?:
            failure = ConnectionFailure(.notFound(program: command), detail: "\(command) was not found.", fix: fix)
        case let code?:
            failure = ConnectionFailure(
                .exited(code: code),
                detail: "The server exited with code \(code) before it answered.",
                fix: fix,
                output: lastLines
            )
        case nil:
            failure = ConnectionFailure(
                .other("Stopped"),
                detail: "The server stopped before it answered.",
                fix: fix,
                output: lastLines
            )
        }
        return ConnectionCallRefusal(words, failure: failure)
    }
}

/// The failures of a server's conversation, as the Mac's client tells them.
enum HostMCPFailures {
    /// A JSON-RPC error answer to `method`: a program that does not know `initialize` is no MCP server, a later refusal
    /// is the server's own.
    static func refused(_ method: String, _ error: RPCResponseError, fix: String) -> ConnectionCallRefusal {
        let words = "The server refused \(method): \(error.message)"
        let failure =
            method == "initialize"
            ? ConnectionFailure(.notMCP, detail: words, fix: fix)
            : ConnectionFailure(.other(ConnectionFailure.firstWords(of: words)), detail: words, fix: fix)
        return ConnectionCallRefusal(words, failure: failure)
    }
}

/// MCP over Streamable HTTP through `curl` (``HostCurl``), a POST a message: the host has no HTTP client of its own.
///
/// A server the config gives no `Authorization` gets the host's own sign-in on every request, renewed as it goes, and
/// a 401 renews it once more before the call fails: the token is not part of how the server is reached, so a renewal
/// does not start the conversation again.
actor HostHTTPChannel: HostMCPChannel {
    /// The most bytes one answer may bring.
    private static let answerLimit = 16 * 1024 * 1024

    private let server: MCPHTTPServer
    private let signIn: ServerSignInAccess?
    private let processes: any ProcessRunner
    private let timeout: Duration
    private let folder: URL
    private var sessionID: String?
    private var protocolVersion: String?
    /// The tokens sent, which the words of a failure must not show.
    private var sentTokens: [String] = []

    init(
        server: MCPHTTPServer,
        signIn: ServerSignInAccess? = nil,
        processes: any ProcessRunner,
        timeout: Duration,
        folder: URL
    ) {
        self.server = server
        self.signIn = signIn
        self.processes = processes
        self.timeout = timeout
        self.folder = folder
    }

    func request(id: Int, method: String, params: JSONValue?) async throws(ConnectionCallRefusal) -> JSONValue {
        do throws(ConnectionCallRefusal) {
            return try await exchange(id: id, method: method, params: params)
        } catch {
            throw hidingTokens(error)
        }
    }

    func notify(method: String) async throws(ConnectionCallRefusal) {
        do throws(ConnectionCallRefusal) {
            _ = try await post(.notification(method: method, params: nil))
        } catch {
            throw hidingTokens(error)
        }
    }

    func close() {}

    private func exchange(id: Int, method: String, params: JSONValue?) async throws(ConnectionCallRefusal)
        -> JSONValue
    {
        let wanted = RPCRequestID.number(id)
        let answer = try await post(.request(id: wanted, method: method, params: params))
        if method == "initialize" { sessionID = answer.header("mcp-session-id") }
        let isStream = answer.header("content-type")?.lowercased().contains("event-stream") == true
        let result =
            isStream ? Self.answer(inStream: answer.body, wanted: wanted) : Self.answer(in: answer.body, wanted: wanted)
        switch result {
        case .success(let value)?:
            if method == "initialize" { protocolVersion = value["protocolVersion"]?.stringValue }
            return value
        case .failure(let error)?:
            throw HostMCPFailures.refused(method, error, fix: ConnectionFailure.httpServerFix)
        case nil:
            let words = "The server's answer can't be read."
            throw ConnectionCallRefusal(
                words,
                failure: ConnectionFailure(.notMCP, detail: words, fix: ConnectionFailure.httpServerFix)
            )
        }
    }

    /// Posts one message with the sign-in, renewed once after a 401.
    private func post(_ message: RPCMessage) async throws(ConnectionCallRefusal) -> HostCurl.Answer {
        guard let body = try? JSONEncoder().encode(message.json) else {
            throw ConnectionCallRefusal("The call could not be written.")
        }
        var authorization = await signIn?.authorization()
        var answer = try await post(body, authorization: authorization)
        if answer.status == 401, let refused = authorization {
            authorization = await signIn?.authorization(rejected: refused)
            if authorization != nil { answer = try await post(body, authorization: authorization) }
        }
        if answer.status == 401 { throw Self.needsSignIn }
        guard answer.result.succeeded else {
            let reason = answer.result.stderrText.trimming(.whitespacesAndNewlines)
            let words = "Couldn't reach the server: \(reason.isEmpty ? "curl failed" : reason)"
            throw ConnectionCallRefusal(
                words,
                failure: ConnectionFailure(
                    .other("Couldn't reach the server"),
                    detail: words,
                    fix: ConnectionFailure.httpServerFix
                )
            )
        }
        return answer
    }

    private func post(_ body: Data, authorization: String?) async throws(ConnectionCallRefusal) -> HostCurl.Answer {
        var headers = server.headers
        headers["Content-Type"] = "application/json"
        headers["Accept"] = "application/json, text/event-stream"
        if let sessionID { headers["Mcp-Session-Id"] = sessionID }
        if let protocolVersion { headers["MCP-Protocol-Version"] = protocolVersion }
        if let authorization {
            headers["Authorization"] = authorization
            let token = String(authorization.dropFirst("Bearer ".count))
            if !sentTokens.contains(token) { sentTokens.append(token) }
        }
        do throws(HostCurl.Failure) {
            let post = HostCurl.Post(
                url: server.url,
                headers: headers,
                body: body,
                failsWithBody: true,
                answerLimit: Self.answerLimit,
                timeout: timeout
            )
            return try await HostCurl.post(post, folder: folder, processes: processes)
        } catch {
            switch error {
            case .lineBreakInURL:
                let words = "The server's address has a line break."
                throw ConnectionCallRefusal(
                    words,
                    failure: ConnectionFailure(
                        .other("Bad address"),
                        detail: words,
                        fix: ConnectionFailure.httpServerFix
                    )
                )
            case .notWritten:
                throw ConnectionCallRefusal("The call could not be written.")
            case .notRun(let reason):
                let words = "curl could not run: \(reason)"
                throw ConnectionCallRefusal(
                    words,
                    failure: ConnectionFailure(
                        .other("Couldn't run curl"),
                        detail: words,
                        fix: ConnectionFailure.httpServerFix
                    )
                )
            }
        }
    }

    /// A 401 with no sign-in, or one the server no longer takes.
    private static let needsSignIn = ConnectionCallRefusal(
        "The server needs sign-in: ask the user to sign in in Settings › Connections.",
        failure: ConnectionFailure(
            .needsSignIn,
            detail: "The server asks you to sign in.",
            fix: "Sign in to it in Settings › Connections."
        )
    )

    private func hidingTokens(_ refusal: ConnectionCallRefusal) -> ConnectionCallRefusal {
        guard !sentTokens.isEmpty else { return refusal }
        return ConnectionCallRefusal(
            AutomationScriptSecrets(hidden: sentTokens).hiding(in: refusal.description),
            failure: refusal.failure?.hiding(sentTokens)
        )
    }

    private static func answer(in body: Data, wanted: RPCRequestID) -> Result<JSONValue, RPCResponseError>? {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: body),
            case .response(wanted, let result)? = try? RPCMessage(json: json)
        else { return nil }
        return result
    }

    private static func answer(inStream body: Data, wanted: RPCRequestID) -> Result<JSONValue, RPCResponseError>? {
        for line in body.lossyUTF8.split(whereSeparator: \.isNewline) where line.hasPrefix("data:") {
            let data = Data(line.dropFirst("data:".count).trimming(.whitespaces).utf8)
            if let found = answer(in: data, wanted: wanted) { return found }
        }
        return nil
    }
}

/// The host's own sign-in to the MCP server of one connection, as its channel sends it.
struct ServerSignInAccess: Sendable {
    let connection: String
    /// The server's address now: a sign-in to another resource is none.
    let serverURL: String
    let signIns: ConnectionSignIns
    let poster: any SignInPoster

    /// Returns the `Authorization` value of the next request.
    ///
    /// - Parameter rejected: The value the server just answered 401 to, which is renewed unless another renewal
    ///   already replaced it.
    /// - Returns: The value, `nil` when the host is not signed in.
    func authorization(rejected: String? = nil) async -> String? {
        await signIns.authorization(of: connection, serverURL: serverURL, rejected: rejected, poster: poster)
    }
}
