import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A group of methods the engine serves, such as `git.*`.
protocol CallService: Sendable {
    /// The group, the part of a method's name before its first dot.
    var group: String { get }

    /// Runs a call of the group.
    ///
    /// - Parameter call: The call.
    /// - Returns: How to answer it.
    /// - Throws: `HostError` or `RPCErrorObject` for the client; `CancellationError` when the client cancelled.
    func answer(_ call: HostCall) async throws -> CallReply
}

/// How a call is answered.
enum CallReply: Sendable {
    /// In the RPC answer.
    case value(any Codable & Sendable)
    /// On a stream the RPC answer names (`StreamedAnswer`): a result that can outgrow an RPC frame.
    case streamed(any Encodable & Sendable)
}

/// A call a client made, as a service sees it.
struct HostCall: Sendable {
    let method: String
    /// The whole request.
    let message: [UInt8]
    let connection: FrameConnection

    /// Decodes the call's params.
    ///
    /// - Throws: `RPCErrorObject` with `invalidParams` when they do not fit `type`.
    func params<Params: Codable & Sendable>(_ type: Params.Type) throws(RPCErrorObject) -> Params {
        try RPCCoding.decode(RPCRequest<Params>.self, from: message).params
    }

    /// Reads what the client uploads for the call on `stream`, to its `end`, and decodes it.
    ///
    /// - Throws: `HostError.offline` when the connection ends first, `RPCErrorObject` with `invalidParams` when
    ///   the bytes do not decode as `type`.
    func upload<Upload: Decodable>(_ stream: UInt32, as type: Upload.Type) async throws -> Upload {
        let inbound = await connection.inboundStream(stream)
        var bytes: [UInt8] = []
        do {
            for try await chunk in inbound {
                bytes += chunk.bytes
                await inbound.processed(chunk)
            }
        } catch {
            throw HostError.offline
        }
        do {
            return try RPCCoding.decoder.decode(type, from: Data(bytes))
        } catch {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "invalid upload")
        }
    }
}
