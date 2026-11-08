import DrakkarCore
import DrakkarModel
import Foundation

/// MCP over a server's standard input and output: one JSON message per line.
///
/// It runs on ``LanguageServerProcess``, the shared long-lived process with streaming stdin.
actor MCPStdioChannel: MCPChannel {
    /// The longest line read: a server that never ends one must not grow this without limit.
    private static let lineLimit = 16 * 1024 * 1024
    private static let stderrLines = 3

    private let process: LanguageServerProcess
    private var chunks: AsyncStream<Data>.Iterator
    private var buffer = Data()

    /// Starts the server.
    ///
    /// - Throws: `MCPClientError.failed` when its program can't be found or started.
    init(server: MCPStdioServer, environment: [String: String], directory: URL) throws(MCPClientError) {
        guard let program = SystemProcessRunner.resolve(server.command, searchPath: environment["PATH"]) else {
            throw .failed("\(server.command) was not found. Check the command, or install it.")
        }
        do {
            process = try LanguageServerProcess(
                executable: program.path(percentEncoded: false),
                arguments: server.args,
                directory: directory.path(percentEncoded: false),
                environment: environment
            )
        } catch {
            throw .failed("\(server.command) could not start.")
        }
        chunks = process.incoming.makeAsyncIterator()
    }

    func request(id: Int, method: String, params: JSONValue?) async throws(MCPClientError) -> JSONValue {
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

    func notify(method: String) {
        send(.notification(method: method, params: nil))
    }

    func close() async {
        await process.terminate()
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
        process.enqueue(line)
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
            var reader = chunks
            let chunk = await reader.next(isolation: self)
            chunks = reader
            guard let chunk else { throw .failed(await stoppedReason()) }
            buffer.append(chunk)
        }
    }

    private func stoppedReason() async -> String {
        // Not while cancelled: the wait for stderr would then outlive a check that already ended.
        let tail = Task.isCancelled ? "" : await process.stderrTail(waitingUpTo: .milliseconds(500))
        let lastLines = tail.split(separator: "\n").suffix(Self.stderrLines).joined(separator: "\n")
        return lastLines.isEmpty ? "The server stopped before answering." : "The server stopped: \(lastLines)"
    }
}
