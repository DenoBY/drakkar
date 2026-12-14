import DrakkarModel
import DrakkarTestSupport
import Foundation
import Network
import Synchronization

@testable import DrakkarServices

/// A Keychain in memory that remembers what was read: no test reaches the user's real one.
final class FakeKeychain: KeychainStore, Sendable {
    private struct State {
        var items: [String: String] = [:]
        var reads: [String] = []
        var readFailure: KeychainError?
        /// Accounts whose reads fail, the rest reading as usual.
        var failingAccounts: Set<String> = []
        /// Accounts whose saves fail, each with its error.
        var failingStores: [String: KeychainError] = [:]
        /// Accounts whose removals fail, each with its error.
        var failingRemovals: [String: KeychainError] = [:]
        /// Accounts whose saves wait for their gate once the value is in.
        var heldStores: [String: Latch] = [:]
    }

    private let state = Mutex(State())

    init(items: [String: String] = [:]) {
        state.withLock { $0.items = items }
    }

    /// Accounts whose values were read, in order.
    var reads: [String] { state.withLock { $0.reads } }
    var items: [String: String] { state.withLock { $0.items } }

    func failReads(with error: KeychainError?) {
        state.withLock { $0.readFailure = error }
    }

    /// Makes reads of `account` alone fail, as a Deny on one item does; `nil` stops it.
    func failReads(of account: String?) {
        failReads(of: account.map { [$0] } ?? [])
    }

    /// Makes saves of `account` fail with `error`, as an item another build owns does; `nil` stops it.
    func failStores(of account: String, with error: KeychainError?) {
        state.withLock { $0.failingStores[account] = error }
    }

    /// Makes removals of `account` fail with `error`, as an item another build owns does; `nil` stops it.
    func failRemovals(of account: String, with error: KeychainError?) {
        state.withLock { $0.failingRemovals[account] = error }
    }

    /// Makes saves of `account` wait for `gate` once the value is in, as a save behind a Keychain dialog does.
    func holdStores(of account: String, until gate: Latch) {
        state.withLock { $0.heldStores[account] = gate }
    }

    /// Makes reads of `accounts` fail, the rest reading as usual.
    func failReads(of accounts: Set<String>) {
        state.withLock { $0.failingAccounts = accounts }
    }

    func value(of account: String) async throws(KeychainError) -> String? {
        let (failure, value) = state.withLock { state in
            state.reads.append(account)
            let failure = state.failingAccounts.contains(account) ? KeychainError.refusedByUser : state.readFailure
            return (failure, state.items[account])
        }
        if let failure { throw failure }
        return value
    }

    func contains(_ account: String) async throws(KeychainError) -> Bool {
        state.withLock { $0.items[account] != nil }
    }

    func store(_ value: String, for account: String) async throws(KeychainError) {
        let (failure, gate) = state.withLock { state -> (KeychainError?, Latch?) in
            if let failure = state.failingStores[account] { return (failure, nil) }
            state.items[account] = value
            return (nil, state.heldStores[account])
        }
        if let failure { throw failure }
        await gate?.wait()
    }

    func remove(_ account: String) async throws(KeychainError) {
        let failure = state.withLock { state -> KeychainError? in
            if let failure = state.failingRemovals[account] { return failure }
            state.items.removeValue(forKey: account)
            return nil
        }
        if let failure { throw failure }
    }

    /// In order of name, so a test knows which account a move reaches last.
    func accounts() async throws(KeychainError) -> [String] {
        state.withLock { $0.items.keys.sorted() }
    }
}

/// A stdio MCP server: a small script made in a temporary folder.
enum FakeStdioServer {
    /// What the server does after `initialize` and `tools/list` would be answered.
    enum Behaviour {
        /// Answers with the tools `read_logs` and `run`, printing a banner line first.
        case answers
        /// Lists `first` with a cursor, then `second`.
        case answersInPages
        /// Prints to stderr and exits with status 3 without answering.
        case dies(stderr: String)
        /// Reads and never answers.
        case silent
        /// Answers `initialize` with a JSON-RPC error.
        case refusesInitialize(message: String)
        /// Lists `echo` and answers each `tools/call` with its `API_KEY` and its pid; notes each start in `starts`.
        case calls
        /// Writes lines that are no messages, without end, and reads nothing.
        case floods
        /// Writes many lines to stderr, notes `chattered`, then answers as ``answers`` does.
        case chatters
    }

    /// Writes the script; it notes the start and its `API_KEY` next to itself.
    static func write(_ behaviour: Behaviour, in folder: URL) throws -> URL {
        let script = folder.appending(path: "fake-server.sh")
        try text(behaviour).write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: script.path(percentEncoded: false)
        )
        return script
    }

    private static func text(_ behaviour: Behaviour) -> String {
        let start = """
            #!/bin/sh
            here=$(dirname "$0")
            printf '%s' "$$" > "$here/started-pid"
            printf '%s' "$API_KEY" > "$here/got-api-key"
            printf '%s' "$DRAKKAR_TOKEN" > "$here/got-drakkar-token"

            """
        let reply = #"""
            reply() { printf '{"jsonrpc":"2.0","id":%s,"result":%s}\n' "$id" "$1"; }

            """#
        let handshake =
            #"reply '{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"fake","version":"1"}}'"#
        let readID = #"  id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')"#
        switch behaviour {
        case .answers:
            return start + reply + """
                echo "a banner, not a message"
                while IFS= read -r line; do
                \(readID)
                  case "$line" in
                    *initialized*) ;;
                    *initialize*) \(handshake) ;;
                    *tools*list*) reply '{"tools":[{"name":"read_logs","description":"Reads logs","inputSchema":{"type":"object"}},{"name":"run"}]}' ;;
                  esac
                done

                """
        case .answersInPages:
            return start + reply + """
                while IFS= read -r line; do
                \(readID)
                  case "$line" in
                    *initialized*) ;;
                    *initialize*) \(handshake) ;;
                    *cursor*) reply '{"tools":[{"name":"second"}]}' ;;
                    *tools*list*) reply '{"tools":[{"name":"first"}],"nextCursor":"more"}' ;;
                  esac
                done

                """
        case .dies(let stderr):
            return start + """
                echo "\(stderr)" >&2
                exit 3

                """
        case .silent:
            return start + """
                while IFS= read -r line; do :; done

                """
        case .chatters:
            return start + reply + """
                i=0
                while [ $i -lt 40 ]; do echo "log line $i" >&2; sleep 0.01; i=$((i + 1)); done
                : > "$here/chattered"
                while IFS= read -r line; do
                \(readID)
                  case "$line" in
                    *initialized*) ;;
                    *initialize*) \(handshake) ;;
                  esac
                done

                """
        case .floods:
            return start + """
                while :; do echo "not a message"; done

                """
        case .refusesInitialize(let message):
            return start + """
                while IFS= read -r line; do
                \(readID)
                  printf '{"jsonrpc":"2.0","id":%s,"error":{"code":-32000,"message":"\(message)"}}\\n' "$id"
                done

                """
        case .calls:
            return start + reply + """
                echo x >> "$here/starts"
                while IFS= read -r line; do
                \(readID)
                  case "$line" in
                    *initialized*) ;;
                    *initialize*) \(handshake) ;;
                    *tools*list*) reply '{"tools":[{"name":"echo","description":"Echoes","inputSchema":{"type":"object","properties":{"text":{"type":"string"}}}}]}' ;;
                    *tools*call*) reply "{\\"content\\":[{\\"type\\":\\"text\\",\\"text\\":\\"key $API_KEY from $$\\"}]}" ;;
                  esac
                done

                """
        }
    }
}

/// An HTTP server on 127.0.0.1 answering one request per connection, as a test says.
final class FakeHTTPServer: Sendable {
    struct Request: Sendable {
        /// The HTTP method, such as GET.
        var verb = "POST"
        /// The target: the path and the query.
        var path: String
        /// By lowercased name.
        var headers: [String: String]
        var json: JSONValue?
        var body = Data()

        var method: String? { json?["method"]?.stringValue }
        var id: JSONValue? { json?["id"] }
    }

    struct Response: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = ""
        /// What the answer waits for, `nil` to go at once.
        var hold: Latch?
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "dev.drakkar.tests.fake-http")
    private let received = Received()

    private final class Received: Sendable {
        let requests = Mutex<[Request]>([])
    }

    /// Requests in the order they came.
    var requests: [Request] { received.requests.withLock { $0 } }

    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var url: String { "http://127.0.0.1:\(port)/mcp" }

    /// Starts listening.
    ///
    /// - Parameter handler: The answer to a request, `nil` to never answer it.
    /// - Throws: When it can't listen.
    init(handler: @escaping @Sendable (Request) -> Response?) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        let queue = queue
        let received = received
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Self.read(connection, into: Data()) { request in
                received.requests.withLock { $0.append(request) }
                guard let response = handler(request) else { return }
                let send = {
                    connection.send(
                        content: Self.bytes(of: response),
                        completion: .contentProcessed { _ in connection.cancel() }
                    )
                }
                guard let hold = response.hold else { return send() }
                Task {
                    await hold.wait()
                    send()
                }
            }
        }
        let listener = listener
        let started = Mutex(false)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            listener.stateUpdateHandler = { state in
                let result: Result<Void, any Error>?
                switch state {
                case .ready: result = .success(())
                case .failed(let error): result = .failure(error)
                default: result = nil
                }
                guard let result, started.withLock({ !$0 }) else { return }
                started.withLock { $0 = true }
                continuation.resume(with: result)
            }
            listener.start(queue: queue)
        }
    }

    deinit {
        listener.cancel()
    }

    /// The JSON-RPC answer to `request`, as plain JSON.
    static func answer(_ request: Request, result: String, headers: [String: String] = [:]) -> Response {
        let id = request.id.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(bytes: $0, encoding: .utf8) }
        return Response(
            headers: ["Content-Type": "application/json"].merging(headers) { _, new in new },
            body: "{\"jsonrpc\":\"2.0\",\"id\":\(id ?? "null"),\"result\":\(result)}"
        )
    }

    private static func read(
        _ connection: NWConnection,
        into data: Data,
        then done: @escaping @Sendable (Request) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { chunk, _, isComplete, error in
            var data = data
            if let chunk { data.append(chunk) }
            if let request = parse(data) {
                done(request)
            } else if !isComplete, error == nil {
                read(connection, into: data, then: done)
            } else {
                connection.cancel()
            }
        }
    }

    private static func parse(_ data: Data) -> Request? {
        guard let end = data.firstRange(of: Data("\r\n\r\n".utf8)),
            let head = String(bytes: data[data.startIndex..<end.lowerBound], encoding: .utf8)
        else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[line[..<colon].lowercased()] = value
        }
        let length = headers["content-length"].flatMap(Int.init) ?? 0
        let body = data[end.upperBound...]
        guard body.count >= length else { return nil }
        let requestLine = lines.first?.split(separator: " ") ?? []
        let path = requestLine.dropFirst().first.map(String.init) ?? ""
        return Request(
            verb: requestLine.first.map(String.init) ?? "",
            path: path,
            headers: headers,
            json: try? JSONDecoder().decode(JSONValue.self, from: body),
            body: Data(body.prefix(length))
        )
    }

    private static func bytes(of response: Response) -> Data {
        let body = Data(response.body.utf8)
        var head = "HTTP/1.1 \(response.status) Status\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        for (name, value) in response.headers {
            head += "\(name): \(value)\r\n"
        }
        return Data((head + "\r\n").utf8) + body
    }
}
