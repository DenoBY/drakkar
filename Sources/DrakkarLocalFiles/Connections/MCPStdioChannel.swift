import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// MCP over a server's standard input and output: one JSON message per line.
///
/// The server is a program of the machine's runner whose stdin is written as it runs (``ProcessInput``); its output is
/// read by a task of its own until the program is gone.
package actor MCPStdioChannel: MCPChannel {
    /// The longest line read: a server that never ends one must not grow this without limit.
    private static let lineLimit = 16 * 1024 * 1024
    private static let stderrLines = 3
    /// The lines of stderr the log keeps of a server that stopped, as private detail.
    private static let loggedStderrLines = 10
    /// How long a server may ignore SIGTERM after close before SIGKILL.
    private static let stopGrace: Duration = .seconds(5)
    /// The pieces of stdout the server may write ahead of the conversation: one that writes without being read is
    /// stopped there, not kept in memory without limit.
    ///
    /// Its stderr goes to a bounded tail instead: a server idle between calls may log there.
    package static let relayLimit = 256

    /// What the relay passes on to the conversation.
    private enum Relayed: Sendable {
        case stdout(Data)
        case exited(Int32)
        case couldNotStart
        /// The server wrote ``relayLimit`` pieces ahead of the conversation, and was stopped.
        case overflowed
    }

    /// The server's command with its values hidden, for the log and for what the user reads.
    private let command: String
    /// The connection's values, hidden in what the server wrote.
    private let secrets: ConnectionSecretSet
    private let log: DrakkarLog
    /// Lines for the server's stdin, written in order as it reads them.
    private let lines: AsyncStream<[UInt8]>.Continuation
    /// What the server wrote, then why the relay stopped, if it did.
    private var output: AsyncStream<Relayed>.Iterator
    private let stop = ProcessStop()
    /// Ends once the server is gone.
    private let reading: Task<Void, Never>
    private var ended = false
    /// The code the server exited with, once it did.
    private var exitCode: Int32?
    private let errors = StderrTail()
    private var buffer = Data()

    /// Starts the server, its program looked up in the `PATH` of `environment`, which is all it gets.
    package init(
        server: MCPStdioServer,
        environment: [String: String],
        directory: URL,
        secrets: ConnectionSecretSet,
        processes: any ProcessRunner,
        relayLimit: Int = MCPStdioChannel.relayLimit,
        log: DrakkarLog = DrakkarLog(.automations)
    ) throws(MCPClientError) {
        command = secrets.hiding(in: server.command)
        self.secrets = secrets
        self.log = log
        guard let program = ProgramSearch.find(server.command, searchPath: environment["PATH"]) else {
            throw .notFound(program: command)
        }
        let input = ProcessInput()
        var request = ProcessRequest(
            executable: program.path(percentEncoded: false),
            arguments: server.args,
            currentDirectory: directory,
            environment: environment,
            terminationGrace: Self.stopGrace
        )
        request.inheritsEnvironment = false
        request.streamedInput = input
        request.stop = stop
        // `npx` and the like run the server as their child, which a stop of the program alone would leave running.
        request.stopsProcessGroup = true
        let events = processes.stream(request)
        let (received, deliver) = AsyncStream.makeStream(
            of: Relayed.self,
            bufferingPolicy: .bufferingOldest(relayLimit)
        )
        output = received.makeAsyncIterator()
        let (errors, stop) = (errors, stop)
        reading = Task {
            var hasOverflowed = false
            do {
                for try await event in events {
                    let relayed: Relayed
                    switch event {
                    case .stderr(let data):
                        errors.append(data)
                        continue
                    case .stdout(let data): relayed = .stdout(data)
                    case .exited(let code): relayed = .exited(code)
                    }
                    guard !hasOverflowed else { continue }
                    // The last place is the overflow's.
                    if case .enqueued(let free) = deliver.yield(relayed), free > 1 { continue }
                    hasOverflowed = true
                    deliver.yield(.overflowed)
                    stop.stop()
                }
            } catch {
                deliver.yield(.couldNotStart)
            }
            deliver.finish()
        }
        let (queued, lines) = AsyncStream.makeStream(of: [UInt8].self)
        self.lines = lines
        Task {
            for await line in queued { await input.write(line) }
            input.close()
        }
    }

    package func request(id: Int, method: String, params: JSONValue?) async throws(MCPClientError) -> JSONValue {
        let wanted = RPCRequestID.number(id)
        send(.request(id: wanted, method: method, params: params))
        while true {
            switch try await nextMessage() {
            case .response(wanted, let result):
                switch result {
                case .success(let value): return value
                case .failure(let error): throw .refused(method, error)
                }
            case .request(let other, let serverMethod, _):
                answer(other, method: serverMethod)
            case .response, .notification:
                continue
            }
        }
    }

    package func notify(method: String) {
        send(.notification(method: method, params: nil))
    }

    package func close() async {
        lines.finish()
        ended = true
        stop.stop()
        await reading.value
    }

    /// Answers what a server asks during the conversation, so it does not wait for it.
    private func answer(_ id: RPCRequestID, method: String) {
        let result: Result<JSONValue, RPCResponseError> =
            method == "ping"
            ? .success([:])
            : .failure(RPCResponseError(code: RPCResponseError.methodNotFound, message: "Not supported"))
        send(.response(id: id, result: result))
    }

    private func send(_ message: RPCMessage) {
        // Only strings, numbers and objects: encoding cannot fail.
        guard var line = try? JSONEncoder().encode(message.json) else { return }
        line.append(0x0A)
        lines.yield(Array(line))
    }

    /// The next message; a line that is none, such as a banner some servers print, is passed over.
    private func nextMessage() async throws(MCPClientError) -> RPCMessage {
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
                throw .failed("The server wrote more than it should without ending a line.")
            }
            try await read()
        }
    }

    /// Takes the server's next stdout into the buffer.
    ///
    /// - Throws: `MCPClientError.exited` once the server ended or the channel was closed, `.couldNotStart`, or `.failed`
    ///   once it wrote more than the relay holds.
    private func read() async throws(MCPClientError) {
        guard !ended else { throw stopped }
        var reader = output
        let next = await reader.next(isolation: self)
        output = reader
        switch next {
        case .stdout(let data): buffer.append(data)
        case .couldNotStart:
            ended = true
            log.error("An MCP server could not start", detail: command)
            throw .couldNotStart(program: command)
        case .overflowed:
            ended = true
            log.error("An MCP server wrote more than was read, and was stopped", detail: command)
            throw .failed("The server wrote more than Drakkar asked for, and was stopped.")
        case .exited(let code):
            ended = true
            exitCode = code
            log.error("An MCP server stopped", detail: "\(command): \(stderrTail(lines: Self.loggedStderrLines))")
            throw stopped
        case nil:
            ended = true
            log.error("An MCP server stopped", detail: "\(command): \(stderrTail(lines: Self.loggedStderrLines))")
            throw stopped
        }
    }

    /// Why the conversation is over: the server's code, when it exited, and its last words.
    private var stopped: MCPClientError {
        .exited(code: exitCode, output: stderrTail(lines: Self.stderrLines))
    }

    /// The last `lines` lines the server wrote to stderr, its values hidden.
    private func stderrTail(lines: Int) -> String {
        // Hidden before it is cut into lines: a value of several lines cut in two would no longer be found.
        let tail = secrets.hiding(in: errors.kept.lossyUTF8).trimming(.whitespacesAndNewlines)
        return tail.split(separator: "\n").suffix(lines).joined(separator: "\n")
    }
}

/// The server's stderr as the relay reads it, kept for what explains its end.
private final class StderrTail: Sendable {
    private let tail = Mutex(CommandOutputTail())

    var kept: Data { tail.withLock { $0.kept } }

    func append(_ data: Data) {
        tail.withLock { $0.append(data) }
    }
}
