import DrakkarProtocol

/// The daemon's connection to one session: its calls and their answers, and the streams of its terminal.
actor SessionLink {
    let connection: FrameConnection
    private var nextID: Int64 = 1
    private var nextStream: UInt32 = 1
    private var waiting: [RequestID: CheckedContinuation<[UInt8]?, Never>] = [:]
    private var ended = false

    init(connection: FrameConnection) {
        self.connection = connection
    }

    /// Reads the session's answers until the connection ends.
    func start() {
        Task {
            for await message in connection.rpcMessages {
                self.received(message)
            }
            self.finish()
        }
    }

    /// Calls a method of the session.
    ///
    /// - Throws: The session's `HostError`; `HostError.notFound` once the session is gone.
    func call<Params, Result>(_ method: RPCMethod<Params, Result>, _ params: Params) async throws(HostError) -> Result {
        guard !ended else { throw .notFound }
        let id = RequestID(rawValue: nextID)
        nextID += 1
        guard let json = try? RPCCoding.encode(RPCRequest(id: id, method: method.name, params: params)) else {
            throw .internal
        }
        let reply = await withCheckedContinuation { continuation in
            waiting[id] = continuation
            do {
                try connection.sendRPC(json)
            } catch {
                waiting.removeValue(forKey: id)?.resume(returning: nil)
            }
        }
        guard let reply else { throw .notFound }
        if let success = try? RPCCoding.decode(RPCSuccess<Result>.self, from: reply) { return success.result }
        if case .failure(_, let error) = try? RPCEnvelope(json: reply) { throw error.hostError }
        throw .internal
    }

    /// Attaches to the session's terminal: its output stream, and a stream of the daemon's for the input.
    func attach(_ params: TerminalAttachParams) async throws(HostError) -> SessionAttachment {
        let stream = nextStream
        nextStream += 1
        var params = params
        params.inputStream = stream
        let attachment = try await call(.terminalAttach, params)
        let output = await connection.inboundStream(attachment.streamId)
        return SessionAttachment(
            stream: attachment.streamId,
            streams: TwoWayStream(inbound: output, outbound: OutboundStream(id: stream, connection: connection))
        )
    }

    func copy() async throws(HostError) -> (stream: UInt32, chunks: InboundStream) {
        let stream = try await call(.sessionCopy, Empty()).streamId
        return (stream, await connection.inboundStream(stream))
    }

    private func received(_ message: [UInt8]) {
        guard let envelope = try? RPCEnvelope(json: message) else { return }
        switch envelope {
        case .success(let id), .failure(.some(let id), _):
            waiting.removeValue(forKey: id)?.resume(returning: message)
        case .request, .notification, .failure(nil, _):
            break
        }
    }

    private func finish() {
        ended = true
        for continuation in waiting.values {
            continuation.resume(returning: nil)
        }
        waiting = [:]
    }
}

/// An attachment to a session's terminal, as the daemon holds it.
struct SessionAttachment: Sendable {
    /// The session's id of the output stream, which `session.resync` and `terminal.detach` name.
    let stream: UInt32
    /// The output, and the daemon's stream for the input.
    let streams: TwoWayStream
}
