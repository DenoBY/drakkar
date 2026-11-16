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
    /// Ends the conversation and whatever carried it.
    func close() async
}

/// MCP over a stdio server's input and output, one JSON message a line: the server is a process of this host.
actor HostStdioChannel: HostMCPChannel {
    /// The longest line read: a server that never ends one must not grow this without limit.
    private static let lineLimit = 16 * 1024 * 1024
    private static let stderrLines = 3

    private let command: String
    private let input = ProcessInput()
    private var output: AsyncStream<ProcessEvent?>.Iterator
    private let reading: Task<Void, Never>
    private var ended = false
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
                    throw ConnectionCallRefusal("The server refused \(method): \(error.message)")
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

    func close() {
        ended = true
        input.close()
        // Leaving the output stops the server: SIGTERM, then SIGKILL after the grace.
        reading.cancel()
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
                throw ConnectionCallRefusal("The server wrote more than it should without ending a line.")
            }
            try await read()
        }
    }

    private func read() async throws(ConnectionCallRefusal) {
        guard !ended else { throw ConnectionCallRefusal(stoppedReason) }
        var reader = output
        let next = await reader.next(isolation: self)
        output = reader
        switch next {
        case .some(.some(.stdout(let data))): buffer.append(data)
        case .some(.some(.stderr(let data))): errors.append(data)
        case .some(nil):
            ended = true
            throw ConnectionCallRefusal("\(command) could not start.")
        case .some(.some(.exited)), nil:
            ended = true
            throw ConnectionCallRefusal(stoppedReason)
        }
    }

    private var stoppedReason: String {
        let tail = errors.kept.lossyUTF8.trimming(.whitespacesAndNewlines)
        let lastLines = tail.split(separator: "\n").suffix(Self.stderrLines).joined(separator: "\n")
        return lastLines.isEmpty ? "The server stopped before answering." : "The server stopped: \(lastLines)"
    }
}

/// MCP over Streamable HTTP through `curl`, a POST a message: the host has no HTTP client of its own.
///
/// The headers, which hold the secrets, go in a file of the call's own, mode 0600, never on the command line.
actor HostHTTPChannel: HostMCPChannel {
    /// The most bytes one answer may bring.
    private static let answerLimit = 16 * 1024 * 1024

    private let server: MCPHTTPServer
    private let processes: any ProcessRunner
    private let timeout: Duration
    private let folder: URL
    private var sessionID: String?
    private var protocolVersion: String?

    init(server: MCPHTTPServer, processes: any ProcessRunner, timeout: Duration, folder: URL) {
        self.server = server
        self.processes = processes
        self.timeout = timeout
        self.folder = folder
    }

    func request(id: Int, method: String, params: JSONValue?) async throws(ConnectionCallRefusal) -> JSONValue {
        let wanted = RPCRequestID.number(id)
        let (head, body) = try await post(.request(id: wanted, method: method, params: params))
        if method == "initialize" { sessionID = Self.header("mcp-session-id", in: head) }
        let isStream = Self.header("content-type", in: head)?.lowercased().contains("event-stream") == true
        let answer = isStream ? Self.answer(inStream: body, wanted: wanted) : Self.answer(in: body, wanted: wanted)
        switch answer {
        case .success(let value)?:
            if method == "initialize" { protocolVersion = value["protocolVersion"]?.stringValue }
            return value
        case .failure(let error)?:
            throw ConnectionCallRefusal("The server refused \(method): \(error.message)")
        case nil:
            throw ConnectionCallRefusal("The server's answer can't be read.")
        }
    }

    func notify(method: String) async throws(ConnectionCallRefusal) {
        _ = try await post(.notification(method: method, params: nil))
    }

    func close() {}

    /// Posts one message; returns the answer's head and body.
    private func post(_ message: RPCMessage) async throws(ConnectionCallRefusal) -> (head: String, body: Data) {
        guard let body = try? JSONEncoder().encode(message.json) else {
            throw ConnectionCallRefusal("The call could not be written.")
        }
        let call = folder.appending(path: "drakkar-mcp-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        let config = call.appending(path: "headers", directoryHint: .notDirectory)
        let head = call.appending(path: "head", directoryHint: .notDirectory)
        var headers = server.headers
        headers["Content-Type"] = "application/json"
        headers["Accept"] = "application/json, text/event-stream"
        if let sessionID { headers["Mcp-Session-Id"] = sessionID }
        if let protocolVersion { headers["MCP-Protocol-Version"] = protocolVersion }
        let lines = headers.keys.sorted().compactMap { name -> String? in
            guard let value = headers[name], !name.contains(where: \.isNewline), !value.contains(where: \.isNewline)
            else { return nil }
            return "header = \(Self.quoted("\(name): \(value)"))"
        }
        do {
            try FileManager.default.createDirectory(
                at: call,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try StoredFile.write(
                Data((lines + ["url = \(Self.quoted(server.url))"]).joined(separator: "\n").utf8),
                to: config,
                mode: 0o600
            )
        } catch {
            throw ConnectionCallRefusal("The call could not be written.")
        }
        defer { try? FileManager.default.removeItem(at: call) }
        var request = ProcessRequest(
            executable: "/usr/bin/env",
            arguments: [
                "curl", "--silent", "--show-error", "--fail-with-body", "--proto", "=http,https", "--max-redirs", "0",
                "--max-time", "\(timeout.components.seconds)", "--max-filesize", "\(Self.answerLimit)",
                "--config", config.path(percentEncoded: false), "--dump-header", head.path(percentEncoded: false),
                "--request", "POST", "--data-binary", "@-",
            ],
            environment: ["PATH": "/usr/local/bin:/usr/bin:/bin"],
            timeout: timeout + .seconds(5)
        )
        request.inheritsEnvironment = false
        request.input = body
        let result: ProcessResult
        do {
            result = try await processes.run(request)
        } catch {
            throw ConnectionCallRefusal("curl could not run: \(error)")
        }
        let headText = ((try? Data(contentsOf: head)) ?? Data()).lossyUTF8
        if headText.split(separator: "\n").first?.contains(" 401") == true {
            throw ConnectionCallRefusal(
                "The server asks for a sign-in: ask the user to set its key in Settings › Connections."
            )
        }
        guard result.succeeded else {
            let reason = result.stderrText.trimming(.whitespacesAndNewlines)
            throw ConnectionCallRefusal("Couldn't reach the server: \(reason.isEmpty ? "curl failed" : reason)")
        }
        return (headText, result.stdout)
    }

    /// curl's config quotes a value in double quotes, backslash and quote escaped.
    private static func quoted(_ text: String) -> String {
        "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
    }

    private static func header(_ name: String, in head: String) -> String? {
        for line in head.split(whereSeparator: \.isNewline).reversed() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            if line[..<colon].trimming(.whitespaces).equalsIgnoringCase(name) {
                return String(line[line.index(after: colon)...]).trimming(.whitespaces)
            }
        }
        return nil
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
