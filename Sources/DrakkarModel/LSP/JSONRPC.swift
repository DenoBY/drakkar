#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A JSON-RPC request id: servers may use numbers or strings for their own requests.
package enum RPCRequestID: Sendable, Hashable, Codable, CustomStringConvertible {
    case number(Int)
    case string(String)

    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Int.self) {
            self = .number(number)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        }
    }

    package var json: JSONValue {
        switch self {
        case .number(let value): .number(Double(value))
        case .string(let value): .string(value)
        }
    }

    package var description: String {
        switch self {
        case .number(let value): String(value)
        case .string(let value): value
        }
    }
}

/// An error object in a JSON-RPC response.
package struct RPCResponseError: Sendable, Hashable, Codable, Error {
    package var code: Int
    package var message: String
    package var data: JSONValue?

    package init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    /// The body is not JSON.
    package static let parseError = -32700
    /// The JSON is not a request object the receiver accepts.
    package static let invalidRequest = -32600
    /// The method is unknown to the receiver.
    package static let methodNotFound = -32601
    /// The parameters do not have the shape the method needs.
    package static let invalidParams = -32602
    /// The server got a request before `initialize` finished.
    package static let serverNotInitialized = -32002
}

/// One JSON-RPC 2.0 message in either direction.
package enum RPCMessage: Sendable, Hashable {
    case request(id: RPCRequestID, method: String, params: JSONValue?)
    case notification(method: String, params: JSONValue?)
    case response(id: RPCRequestID, result: Result<JSONValue, RPCResponseError>)

    /// Classifies a decoded message body.
    ///
    /// - Throws: `RPCFrameError.malformedBody` when the body is not a JSON-RPC message.
    package init(json: JSONValue) throws(RPCFrameError) {
        guard json.objectValue != nil else { throw .malformedBody("message is not an object") }
        let id = json["id"].flatMap { try? $0.decode(RPCRequestID.self) }
        let method = json["method"]?.stringValue
        switch (id, method) {
        case (let id?, let method?):
            self = .request(id: id, method: method, params: json["params"])
        case (nil, let method?):
            self = .notification(method: method, params: json["params"])
        case (let id?, nil):
            if let error = json["error"], !error.isNull {
                let decoded =
                    (try? error.decode(RPCResponseError.self))
                    ?? RPCResponseError(code: 0, message: "malformed error")
                self = .response(id: id, result: .failure(decoded))
            } else {
                self = .response(id: id, result: .success(json["result"] ?? .null))
            }
        case (nil, nil):
            // A response to a request whose id the server could not parse; nobody waits for it.
            throw .malformedBody("message has neither id nor method")
        }
    }

    /// The message as a JSON object with `"jsonrpc": "2.0"`.
    package var json: JSONValue {
        var object: [String: JSONValue] = ["jsonrpc": "2.0"]
        switch self {
        case .request(let id, let method, let params):
            object["id"] = id.json
            object["method"] = .string(method)
            if let params { object["params"] = params }
        case .notification(let method, let params):
            object["method"] = .string(method)
            if let params { object["params"] = params }
        case .response(let id, let result):
            object["id"] = id.json
            switch result {
            case .success(let value): object["result"] = value
            case .failure(let error): object["error"] = (try? JSONValue(encoding: error)) ?? .null
            }
        }
        return .object(object)
    }

    /// Encodes the message as a complete frame ready to write to the server's stdin.
    ///
    /// - Throws: `EncodingError` when a parameter cannot be encoded.
    package func frame() throws -> Data {
        RPCFrame.encode(try JSONEncoder().encode(json))
    }
}

/// A broken frame or message body from the server.
package enum RPCFrameError: Error, Sendable, Hashable {
    case missingContentLength
    case badContentLength(String)
    case malformedBody(String, cause: LoggedError? = nil)
}

extension RPCFrameError: UserFacingError {
    package var sentence: String {
        switch self {
        case .missingContentLength: "a message without a Content-Length header"
        case .badContentLength(let value): "a message with the Content-Length \(value)"
        case .malformedBody(let reason, _): "a message that does not read: \(reason)"
        }
    }
}

/// LSP base protocol framing: `Content-Length` header, blank line, UTF-8 JSON body.
package enum RPCFrame {
    /// Wraps a body in a frame.
    package static func encode(_ body: Data) -> Data {
        var frame = Data("Content-Length: \(body.count)\r\n\r\n".utf8)
        frame.append(body)
        return frame
    }
}

/// Splits a byte stream from the server into frame bodies.
///
/// Pipes deliver arbitrary chunks: a frame can arrive in pieces or several frames in one read,
/// so bytes are buffered until a whole body is there.
package struct RPCFrameDecoder: Sendable {
    private var buffer = Data()
    /// Headers longer than this mean the stream is not LSP (a server printing logs to stdout).
    private static let maximumHeaderLength = 8 * 1024
    /// A longer body is no message a server sends: buffering it would hold the memory a broken length names.
    private static let maximumBodyLength = 64 * 1024 * 1024
    private static let separator = Data("\r\n\r\n".utf8)

    package init() {}

    /// Adds bytes read from the server.
    package mutating func append(_ data: Data) {
        buffer.append(data)
    }

    /// Takes the next complete body, `nil` when more bytes are needed.
    ///
    /// - Throws: `RPCFrameError` when the header is broken; the stream cannot be resynchronised after that.
    package mutating func nextBody() throws(RPCFrameError) -> Data? {
        guard let end = buffer.range(of: Self.separator) else {
            if buffer.count > Self.maximumHeaderLength { throw .missingContentLength }
            return nil
        }
        // Headers are ASCII by the spec; anything else is not an LSP stream.
        guard let header = String(bytes: buffer[buffer.startIndex..<end.lowerBound], encoding: .ascii) else {
            throw .missingContentLength
        }
        var length: Int?
        for line in header.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, parts[0].trimming(.whitespaces).lowercased() == "content-length"
            else { continue }
            let value = parts[1].trimming(.whitespaces)
            guard let parsed = Int(value), (0...Self.maximumBodyLength).contains(parsed) else {
                throw .badContentLength(value)
            }
            length = parsed
        }
        guard let length else { throw .missingContentLength }
        let bodyStart = end.upperBound
        guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= length else { return nil }
        let bodyEnd = buffer.index(bodyStart, offsetBy: length)
        let body = Data(buffer[bodyStart..<bodyEnd])
        buffer = Data(buffer[bodyEnd...])
        return body
    }

    /// Takes the next complete message, `nil` when more bytes are needed.
    ///
    /// - Throws: `RPCFrameError` for a broken header or a body that is not a JSON-RPC message.
    package mutating func nextMessage() throws(RPCFrameError) -> RPCMessage? {
        guard let body = try nextBody() else { return nil }
        let json: JSONValue
        do {
            json = try JSONDecoder().decode(JSONValue.self, from: body)
        } catch {
            throw .malformedBody("message is not JSON", cause: LoggedError(error))
        }
        return try RPCMessage(json: json)
    }
}
