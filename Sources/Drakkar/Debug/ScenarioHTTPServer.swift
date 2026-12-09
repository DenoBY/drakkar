#if DEBUG
import Foundation
import Network
import Synchronization

/// An HTTP server on 127.0.0.1 for a scenario's stand-ins: one request per connection, answered by `handler`.
nonisolated final class ScenarioHTTPServer: Sendable {
    struct Request: Sendable {
        /// The HTTP method, such as GET.
        var verb: String
        /// The target: the path and the query.
        var target: String
        /// By lowercased name.
        var headers: [String: String]
        var body: Data

        var path: String { URLComponents(string: target)?.path ?? target }
        var query: [String: String] { ScenarioHTTPServer.fields(URLComponents(string: target)?.percentEncodedQuery) }
        /// The body read as a form.
        var form: [String: String] { ScenarioHTTPServer.fields(String(bytes: body, encoding: .utf8)) }
    }

    struct Response: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = ""

        static func json(_ body: String, status: Int = 200) -> Response {
            Response(status: status, headers: ["Content-Type": "application/json"], body: body)
        }
    }

    private static let headLimit = 64 * 1024

    let port: UInt16
    private let listener: NWListener

    private init(listener: NWListener, port: UInt16) {
        self.listener = listener
        self.port = port
    }

    deinit {
        listener.cancel()
    }

    /// Starts listening on a free port of 127.0.0.1.
    ///
    /// - Throws: When it can't listen.
    static func start(handler: @escaping @Sendable (Request) -> Response) async throws -> ScenarioHTTPServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "dev.drakkar.scenarios.http")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            read(connection, into: Data()) { request in
                connection.send(
                    content: bytes(of: handler(request)),
                    completion: .contentProcessed { _ in connection.cancel() }
                )
            }
        }
        let started = Mutex(false)
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                let result: Result<UInt16, any Error>
                switch state {
                case .ready: result = .success(listener.port?.rawValue ?? 0)
                case .failed(let error), .waiting(let error): result = .failure(error)
                default: return
                }
                let isFirst = started.withLock { started in
                    defer { started = true }
                    return !started
                }
                guard isFirst else { return }
                continuation.resume(with: result)
            }
            listener.start(queue: queue)
        }
        return ScenarioHTTPServer(listener: listener, port: port)
    }

    func stop() {
        listener.cancel()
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
            } else if !isComplete, error == nil, data.count < headLimit {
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
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
        }
        let length = headers["content-length"].flatMap(Int.init) ?? 0
        let body = data[end.upperBound...]
        guard body.count >= length else { return nil }
        let words = lines.first?.split(separator: " ") ?? []
        return Request(
            verb: words.first.map(String.init) ?? "",
            target: words.dropFirst().first.map(String.init) ?? "",
            headers: headers,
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

    fileprivate static func fields(_ form: String?) -> [String: String] {
        var fields: [String: String] = [:]
        for item in URLComponents(string: "?" + (form ?? ""))?.queryItems ?? [] {
            fields[item.name] = item.value ?? ""
        }
        return fields
    }
}
#endif
