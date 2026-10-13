import Foundation

/// An HTTP/1.1 request as the hook server needs it.
struct HTTPRequest: Sendable, Hashable {
    var method: String
    var path: String
    /// Header values by lowercased name.
    var headers: [String: String]
    var body: Data

    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

/// Status codes the hook server answers with.
enum HTTPStatus: Int, Sendable {
    case ok = 200
    case badRequest = 400
    case forbidden = 403
    case methodNotAllowed = 405
    case payloadTooLarge = 413

    var reason: String {
        switch self {
        case .ok: "OK"
        case .badRequest: "Bad Request"
        case .forbidden: "Forbidden"
        case .methodNotAllowed: "Method Not Allowed"
        case .payloadTooLarge: "Payload Too Large"
        }
    }

    /// The whole response: no body, and the connection closes after it.
    ///
    /// Claude Code reads an empty 2xx reply as "no decision", so a hook never changes what the
    /// agent does.
    var response: Data {
        Data("HTTP/1.1 \(rawValue) \(reason)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
    }
}

/// Collects the bytes of one HTTP/1.1 request as they arrive on a connection.
///
/// Bodies come with `Content-Length` or chunked; anything else is a bad request.
struct HTTPRequestReader: Sendable {
    /// What the bytes so far amount to.
    enum State: Sendable, Hashable {
        case incomplete
        case complete(HTTPRequest)
        case failed(HTTPStatus)
    }

    /// Largest header block accepted.
    static let maxHeaderBytes = 64 * 1024
    /// Largest body accepted; `PreToolUse` of a `Write` carries the whole file.
    static let maxBodyBytes = 32 * 1024 * 1024

    private var buffer = Data()

    /// Adds received bytes and tells whether the request is complete.
    mutating func append(_ chunk: Data) -> State {
        buffer.append(chunk)
        return parse()
    }

    private func parse() -> State {
        guard let headerEnd = buffer.firstRange(of: Data("\r\n\r\n".utf8)) else {
            return buffer.count > Self.maxHeaderBytes ? .failed(.payloadTooLarge) : .incomplete
        }
        guard let head = String(data: buffer[buffer.startIndex..<headerEnd.lowerBound], encoding: .utf8) else {
            return .failed(.badRequest)
        }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { return .failed(.badRequest) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .failed(.badRequest) }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let rest = buffer[headerEnd.upperBound...]
        let body: Body
        if headers["transfer-encoding"]?.lowercased() == "chunked" {
            body = Self.chunkedBody(rest)
        } else if let length = headers["content-length"] {
            body = Self.sizedBody(rest, length: length)
        } else {
            body = .complete(Data())
        }
        switch body {
        case .incomplete:
            return .incomplete
        case .failed(let status):
            return .failed(status)
        case .complete(let data):
            let request = HTTPRequest(
                method: String(requestLine[0]),
                path: String(requestLine[1]),
                headers: headers,
                body: data
            )
            return .complete(request)
        }
    }

    private enum Body {
        case incomplete
        case complete(Data)
        case failed(HTTPStatus)
    }

    private static func sizedBody(_ data: Data, length: String) -> Body {
        guard let length = Int(length), length >= 0 else { return .failed(.badRequest) }
        guard length <= maxBodyBytes else { return .failed(.payloadTooLarge) }
        guard data.count >= length else { return .incomplete }
        return .complete(Data(data.prefix(length)))
    }

    /// Decodes `size CRLF bytes CRLF … 0 CRLF CRLF`; trailers are not used by Claude Code.
    private static func chunkedBody(_ data: Data) -> Body {
        let crlf = Data("\r\n".utf8)
        var body = Data()
        var index = data.startIndex
        while true {
            guard let lineEnd = data[index...].firstRange(of: crlf) else { return .incomplete }
            guard let sizeText = String(bytes: data[index..<lineEnd.lowerBound], encoding: .utf8) else {
                return .failed(.badRequest)
            }
            let sizeField = sizeText.split(separator: ";").first.map(String.init) ?? ""
            guard let size = Int(sizeField.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0 else {
                return .failed(.badRequest)
            }
            let chunkStart = lineEnd.upperBound
            if size == 0 {
                return data[chunkStart...].starts(with: crlf) ? .complete(body) : .incomplete
            }
            guard body.count + size <= maxBodyBytes else { return .failed(.payloadTooLarge) }
            guard data.distance(from: chunkStart, to: data.endIndex) >= size + crlf.count else { return .incomplete }
            let chunkEnd = data.index(chunkStart, offsetBy: size)
            body.append(data[chunkStart..<chunkEnd])
            index = data.index(chunkEnd, offsetBy: crlf.count)
        }
    }
}
