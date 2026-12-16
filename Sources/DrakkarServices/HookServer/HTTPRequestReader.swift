import DrakkarModel
import Foundation

/// The request line and headers of an HTTP/1.1 request.
struct HTTPHead: Sendable, Hashable {
    var method: String
    var path: String
    /// Header values by lowercased name.
    var headers: [String: String]

    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

/// An HTTP/1.1 request as the hook server needs it.
struct HTTPRequest: Sendable, Hashable {
    var head: HTTPHead
    var body: Data

    var method: String { head.method }

    func header(_ name: String) -> String? {
        head.header(name)
    }
}

extension HookStatus {
    /// The whole response: no body, and the connection closes after it.
    ///
    /// An agent reads an empty 2xx reply to its hook as "no decision", so a hook never changes what the
    /// agent does.
    var response: Data {
        let allow = self.allow.map { "Allow: \($0)\r\n" } ?? ""
        return Data("HTTP/1.1 \(code) \(reason)\r\n\(allow)Content-Length: 0\r\nConnection: close\r\n\r\n".utf8)
    }

    /// The response with a plain UTF-8 text body.
    func response(text: String) -> Data {
        let body = Data(text.utf8)
        let head =
            "HTTP/1.1 \(code) \(reason)\r\nContent-Type: text/plain; charset=utf-8\r\n"
            + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    /// The response with a JSON body.
    func response(json body: Data) -> Data {
        let head =
            "HTTP/1.1 \(code) \(reason)\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}

/// Reads one HTTP/1.1 request as its bytes arrive on a connection.
///
/// Bytes are consumed as they are parsed, so every byte is looked at once whatever the size of
/// the reads. The head goes to the `check` given to ``append(_:check:)`` before any of the body is accepted: a
/// request without the token is refused without reading what it sends. Bodies come with `Content-Length` or chunked.
struct HTTPRequestReader: Sendable {
    /// What the bytes so far amount to.
    enum State: Sendable, Hashable {
        case incomplete
        case complete(HTTPRequest)
        case failed(HookStatus)
    }

    /// Room for chunk-size lines and trailers on top of the head and the body.
    static let framingBytes = 64 * 1024
    /// Longest chunk-size or trailer line.
    static let maxLineBytes = 1024

    private enum Phase {
        case head
        case sizedBody(remaining: Int)
        case chunkSize
        case chunkData(remaining: Int)
        case chunkEnd
        case trailers
        case done(HookStatus?)
    }

    private static let crlf = Data("\r\n".utf8)
    private static let headEnd = Data("\r\n\r\n".utf8)

    private let limits: HookLimits
    /// Bytes received and not parsed yet.
    private var buffer = Data()
    /// Offset in `buffer` up to which the head was searched without finding its end.
    private var searched = 0
    private var received = 0
    private var phase = Phase.head
    private var head: HTTPHead?
    private var body = Data()

    /// Creates a reader.
    ///
    /// - Parameter limits: The bytes and header fields of a head and the bytes of a body taken.
    init(limits: HookLimits = .standard) {
        self.limits = limits
    }

    /// Adds received bytes and tells whether the request is complete.
    ///
    /// - Parameters:
    ///   - chunk: The bytes received.
    ///   - check: Looks at the head once it is read; a status refuses the request before its body is read.
    /// - Returns: What the bytes so far amount to.
    mutating func append(_ chunk: Data, check: (HTTPHead) -> HookStatus? = { _ in nil }) -> State {
        if case .done(let failure) = phase {
            return failure.map(State.failed) ?? .incomplete
        }
        received += chunk.count
        guard received <= limits.headBytes + limits.bodyBytes + Self.framingBytes else {
            return finish(.payloadTooLarge)
        }
        buffer.append(chunk)
        while true {
            switch step(check: check) {
            case .progress:
                continue
            case .needMore:
                return .incomplete
            case .failed(let status):
                return finish(status)
            case .complete:
                phase = .done(nil)
                buffer = Data()
                return .complete(HTTPRequest(head: head ?? HTTPHead(method: "", path: "", headers: [:]), body: body))
            }
        }
    }

    private mutating func finish(_ status: HookStatus) -> State {
        phase = .done(status)
        buffer = Data()
        body = Data()
        return .failed(status)
    }

    private enum Step {
        case progress
        case needMore
        case failed(HookStatus)
        case complete
    }

    private mutating func step(check: (HTTPHead) -> HookStatus?) -> Step {
        switch phase {
        case .head:
            readHead(check: check)
        case .sizedBody(let remaining):
            readSizedBody(remaining: remaining)
        case .chunkSize:
            readChunkSize()
        case .chunkData(let remaining):
            readChunkData(remaining: remaining)
        case .chunkEnd:
            readChunkEnd()
        case .trailers:
            readTrailer()
        case .done:
            .needMore
        }
    }

    private mutating func readSizedBody(remaining: Int) -> Step {
        guard remaining > 0 else { return .complete }
        guard !buffer.isEmpty else { return .needMore }
        let taken = min(remaining, buffer.count)
        body.append(consume(taken))
        phase = .sizedBody(remaining: remaining - taken)
        return .progress
    }

    private mutating func readChunkSize() -> Step {
        guard let line = consumeLine() else {
            return buffer.count > Self.maxLineBytes ? .failed(.badRequest) : .needMore
        }
        let field = line.split(separator: ";").first.map(String.init) ?? ""
        guard let size = Int(field.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0 else {
            return .failed(.badRequest)
        }
        guard size <= limits.bodyBytes - body.count else { return .failed(.payloadTooLarge) }
        phase = size == 0 ? .trailers : .chunkData(remaining: size)
        return .progress
    }

    private mutating func readChunkData(remaining: Int) -> Step {
        guard !buffer.isEmpty else { return .needMore }
        let taken = min(remaining, buffer.count)
        body.append(consume(taken))
        phase = remaining == taken ? .chunkEnd : .chunkData(remaining: remaining - taken)
        return .progress
    }

    private mutating func readChunkEnd() -> Step {
        guard buffer.count >= Self.crlf.count else { return .needMore }
        guard consume(Self.crlf.count) == Self.crlf else { return .failed(.badRequest) }
        phase = .chunkSize
        return .progress
    }

    /// Skips a trailer line; trailers carry nothing Drakkar reads, and the empty line ends the request.
    private mutating func readTrailer() -> Step {
        guard let line = consumeLine() else {
            return buffer.count > Self.maxLineBytes ? .failed(.badRequest) : .needMore
        }
        return line.isEmpty ? .complete : .progress
    }

    private mutating func readHead(check: (HTTPHead) -> HookStatus?) -> Step {
        let from = buffer.index(buffer.startIndex, offsetBy: searched)
        guard let end = buffer[from...].firstRange(of: Self.headEnd) else {
            guard buffer.count <= limits.headBytes else { return .failed(.headersTooLarge) }
            searched = max(0, buffer.count - (Self.headEnd.count - 1))
            return .needMore
        }
        let length = buffer.distance(from: buffer.startIndex, to: end.lowerBound)
        guard length <= limits.headBytes else { return .failed(.headersTooLarge) }
        let text = String(bytes: consume(length), encoding: .utf8)
        _ = consume(Self.headEnd.count)
        guard let text else { return .failed(.badRequest) }
        let lines = text.components(separatedBy: "\r\n")
        guard lines.count - 1 <= limits.headerFields else { return .failed(.headersTooLarge) }
        guard let head = Self.parseHead(lines) else { return .failed(.badRequest) }
        if let refusal = check(head) {
            return .failed(refusal)
        }
        self.head = head
        return startBody(of: head)
    }

    private mutating func startBody(of head: HTTPHead) -> Step {
        if head.header("transfer-encoding")?.lowercased() == "chunked" {
            phase = .chunkSize
        } else if let length = head.header("content-length") {
            guard let length = Int(length), length >= 0 else { return .failed(.badRequest) }
            guard length <= limits.bodyBytes else { return .failed(.payloadTooLarge) }
            phase = .sizedBody(remaining: length)
        } else {
            phase = .sizedBody(remaining: 0)
        }
        return .progress
    }

    /// The head of a request line and header lines, `nil` for one that is no HTTP/1's.
    private static func parseHead(_ lines: [String]) -> HTTPHead? {
        var lines = lines
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return HTTPHead(method: String(requestLine[0]), path: String(requestLine[1]), headers: headers)
    }

    /// Removes and returns the first `count` bytes of the buffer.
    ///
    /// Both are slices of the bytes received: a body of many small chunks is not copied once per chunk.
    private mutating func consume(_ count: Int) -> Data {
        let end = buffer.index(buffer.startIndex, offsetBy: count)
        let taken = buffer[buffer.startIndex..<end]
        buffer = buffer[end...]
        return taken
    }

    /// Removes a line ending with CRLF and returns it without the CRLF, `nil` when none is complete.
    private mutating func consumeLine() -> String? {
        guard let end = buffer.firstRange(of: Self.crlf) else { return nil }
        let length = buffer.distance(from: buffer.startIndex, to: end.lowerBound)
        let line = String(bytes: consume(length), encoding: .utf8) ?? "\u{FFFD}"
        _ = consume(Self.crlf.count)
        return line
    }
}
