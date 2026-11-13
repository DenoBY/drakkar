#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The id of a JSON-RPC request: unique within a connection.
///
/// A request sent again after a reconnect keeps its id: the client's counter never repeats.
package struct RequestID: RawRepresentable, Codable, Hashable, Comparable, Sendable {
    package let rawValue: Int64

    package init(rawValue: Int64) {
        self.rawValue = rawValue
    }

    package static func < (lhs: RequestID, rhs: RequestID) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A JSON-RPC 2.0 request with typed params.
package struct RPCRequest<Params: Codable & Sendable>: Codable, Sendable {
    package var jsonrpc = RPCVersion()
    package var id: RequestID
    package var method: String
    package var params: Params
    /// The key of a request that changes something: the host answers a repeat with the same key
    /// with the result it kept instead of running it again.
    package var requestKey: UUID?
    /// The stream of the client's that carries the whole request, when its params do not fit an RPC frame: the
    /// host reads it and answers that request instead.
    package var paramsUpload: UInt32?

    package init(id: RequestID, method: String, params: Params, requestKey: UUID? = nil) {
        self.id = id
        self.method = method
        self.params = params
        self.requestKey = requestKey
    }
}

/// A JSON-RPC 2.0 notification: no id, no response.
package struct RPCNotification<Params: Codable & Sendable>: Codable, Sendable {
    package var jsonrpc = RPCVersion()
    package var method: String
    package var params: Params

    package init(method: String, params: Params) {
        self.method = method
        self.params = params
    }
}

/// A successful JSON-RPC 2.0 response.
package struct RPCSuccess<Result: Codable & Sendable>: Codable, Sendable {
    package var jsonrpc = RPCVersion()
    package var id: RequestID
    package var result: Result

    package init(id: RequestID, result: Result) {
        self.id = id
        self.result = result
    }
}

/// A failed JSON-RPC 2.0 response; `id` is `null` when the request could not be read.
package struct RPCFailure: Codable, Sendable {
    package var jsonrpc = RPCVersion()
    package var id: RequestID?
    package var error: RPCErrorObject

    package init(id: RequestID?, error: RPCErrorObject) {
        self.id = id
        self.error = error
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(jsonrpc, forKey: .jsonrpc)
        // JSON-RPC requires the member even when the id is unknown.
        try container.encode(id, forKey: .id)
        try container.encode(error, forKey: .error)
    }
}

/// The `"2.0"` every JSON-RPC object carries; anything else fails to decode.
package struct RPCVersion: Codable, Hashable, Sendable {
    package init() {}

    package init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        guard value == "2.0" else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "jsonrpc \(value)")
            )
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode("2.0")
    }
}

/// The params or result of a method that has none: `{}` on the wire.
package struct Empty: Codable, Hashable, Sendable {
    package init() {}
}

/// The `error` member of a failed response.
package struct RPCErrorObject: Error, Codable, Hashable, Sendable {
    package var code: Int
    /// Text for logs only: the client builds what the user reads from `data`.
    package var message: String
    package var data: HostError?

    package init(code: Int, message: String, data: HostError? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    /// Wraps a host error the way the client reads it back.
    package init(_ error: HostError) {
        self.init(code: error.code, message: error.kind, data: error)
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(Int.self, forKey: .code)
        message = try container.decode(String.self, forKey: .message)
        // An error kind from a newer host must not make the whole response unreadable.
        data = try? container.decodeIfPresent(HostError.self, forKey: .data)
    }

    /// The error a call reports to its caller.
    ///
    /// A method the host does not know means the two builds differ; every other JSON-RPC error
    /// and an error kind this build does not know is `internal`.
    package var hostError: HostError {
        if let data { return data }
        return code == Self.methodNotFound ? .versionMismatch : .internal
    }

    /// The JSON could not be parsed.
    package static let parseError = -32700
    /// The JSON is not a JSON-RPC object.
    package static let invalidRequest = -32600
    /// The host does not know the method.
    package static let methodNotFound = -32601
    /// The params do not fit the method.
    package static let invalidParams = -32602
    /// A JSON-RPC level failure inside the host.
    package static let internalError = -32603
}

/// What a JSON-RPC object is, read without its params or result.
///
/// The reader dispatches on this, then decodes the object again with the type its method or
/// pending call expects: no untyped JSON tree in between.
package enum RPCEnvelope: Sendable, Hashable {
    case request(id: RequestID, method: String)
    case notification(method: String)
    case success(id: RequestID)
    case failure(id: RequestID?, error: RPCErrorObject)

    /// Reads the members that tell the objects apart.
    ///
    /// - Parameter json: One JSON object.
    /// - Throws: `RPCErrorObject` with `parseError` for broken JSON and `invalidRequest` for JSON
    ///   that is not a JSON-RPC 2.0 object; a host answers both with `id: null`.
    package init(json: [UInt8]) throws(RPCErrorObject) {
        let fields: EnvelopeFields
        do {
            fields = try RPCCoding.decoder.decode(EnvelopeFields.self, from: Data(json))
        } catch DecodingError.dataCorrupted(let context) where context.codingPath.isEmpty {
            throw RPCErrorObject(code: RPCErrorObject.parseError, message: "parse error")
        } catch {
            throw RPCErrorObject(code: RPCErrorObject.invalidRequest, message: "invalid request")
        }
        switch (fields.id, fields.method, fields.hasResult, fields.error) {
        case (let id?, let method?, false, nil): self = .request(id: id, method: method)
        case (nil, let method?, false, nil) where !fields.hasID: self = .notification(method: method)
        case (let id?, nil, true, nil): self = .success(id: id)
        case (let id, nil, false, let error?): self = .failure(id: id, error: error)
        default: throw RPCErrorObject(code: RPCErrorObject.invalidRequest, message: "invalid request")
        }
    }
}

private struct EnvelopeFields: Decodable {
    var hasID: Bool
    var id: RequestID?
    var method: String?
    var hasResult: Bool
    var error: RPCErrorObject?

    enum CodingKeys: String, CodingKey {
        case jsonrpc, id, method, result, error
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        _ = try container.decode(RPCVersion.self, forKey: .jsonrpc)
        hasID = container.contains(.id)
        id = try container.decodeIfPresent(RequestID.self, forKey: .id)
        method = try container.decodeIfPresent(String.self, forKey: .method)
        hasResult = container.contains(.result)
        error = try container.decodeIfPresent(RPCErrorObject.self, forKey: .error)
    }
}

/// The JSON coders of the protocol, the same on every side.
package enum RPCCoding {
    /// The encoder: no pretty printing, slashes are not escaped, and a `Date` is whole milliseconds since
    /// 1970, as a `Timestamp`.
    package static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Timestamp(date))
        }
        return encoder
    }

    /// The decoder.
    package static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }

    /// Encodes `value` as the payload of an `rpc` frame.
    ///
    /// - Parameter value: A JSON-RPC object.
    /// - Returns: UTF-8 JSON.
    /// - Throws: `HostError.internal` when the value cannot be encoded or is over `Frame.maximumRPCBytes`:
    ///   both are bugs of the side that builds it, and a large result goes through a stream.
    package static func encode(_ value: some Encodable) throws(HostError) -> [UInt8] {
        let json = try encodeWhole(value)
        guard json.count <= Frame.maximumRPCBytes else { throw .internal }
        return json
    }

    /// Encodes a value of any size, for a stream.
    ///
    /// - Throws: `HostError.internal` when the value cannot be encoded.
    package static func encodeWhole(_ value: some Encodable) throws(HostError) -> [UInt8] {
        guard let data = try? encoder.encode(value) else { throw .internal }
        return Array(data)
    }

    /// Decodes a JSON-RPC object of a known type.
    ///
    /// - Parameters:
    ///   - type: The type the method or pending call expects.
    ///   - json: The payload of an `rpc` frame.
    /// - Returns: The object.
    /// - Throws: `RPCErrorObject` with `invalidParams` when the object does not fit the type.
    package static func decode<T: Decodable>(_ type: T.Type, from json: [UInt8]) throws(RPCErrorObject) -> T {
        do {
            return try decoder.decode(type, from: Data(json))
        } catch {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "invalid params")
        }
    }
}
