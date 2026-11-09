import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The engine of a host: it serves its clients' connections and answers their calls, the same in the app
/// for this Mac as in `drakkar-host` on a server.
///
/// - A connection starts with `host.initialize`; any other call before it is refused with `unauthorized`.
/// - A method the engine does not know gets JSON-RPC `methodNotFound`, which a client reads as a host of
///   another build.
/// - The machine it runs on comes in through `HostPlatform`; a daemon of its own, on a server, through
///   `HostDaemonControl`.
package actor HostEngine {
    /// Who the host is in the handshake.
    package struct Identity: Sendable, Hashable {
        package var hostId: HostID
        /// The build the host runs: a Mac's client asks for its own build exactly.
        package var build: String

        package init(hostId: HostID, build: String) {
            self.hostId = hostId
            self.build = build
        }
    }

    package nonisolated let identity: Identity
    /// The run of this engine: it keeps no `requestKey` results from an earlier one.
    private let runId = UUID()
    private let platform: any HostPlatform
    private let daemon: (any HostDaemonControl)?
    private let configuration: FrameConnection.Configuration
    private var clients: [ObjectIdentifier: Client] = [:]

    /// How long a daemon that gave way waits for its caller to hang up on the answer before it ends anyway.
    static let hangUpWait: Duration = .seconds(10)

    /// - Parameters:
    ///   - identity: Who the host is in the handshake.
    ///   - platform: The machine the engine runs on.
    ///   - daemon: The daemon the engine runs in, `nil` inside the app.
    ///   - configuration: The limits and timings of its connections.
    package init(
        identity: Identity,
        platform: any HostPlatform,
        daemon: (any HostDaemonControl)? = nil,
        configuration: FrameConnection.Configuration = FrameConnection.Configuration()
    ) {
        self.identity = identity
        self.platform = platform
        self.daemon = daemon
        self.configuration = configuration
    }

    /// How many connections the engine serves: one ends when either side closes it.
    var connectionCount: Int { clients.count }

    /// Serves a connection over `transport` until it ends.
    private func accept(_ transport: any HostTransport, configuration: FrameConnection.Configuration) async {
        let connection = FrameConnection(transport: transport, role: .host, configuration: configuration)
        let key = ObjectIdentifier(connection)
        clients[key] = Client(connection: connection)
        await connection.start()
        Task { [weak self] in
            for await message in connection.rpcMessages {
                await self?.received(message, from: key)
            }
            await self?.ended(key)
        }
    }

    /// Opens a connection in memory, framed as over ssh: the app reaches this Mac's own host so.
    ///
    /// In memory the connection has no heartbeat: it cannot drop silently, and PINGs would only wake
    /// the Mac.
    ///
    /// - Returns: The client's end.
    package func connectInMemory() async -> any HostTransport {
        let (client, host) = InMemoryTransport.pair()
        var configuration = configuration
        configuration.pingInterval = nil
        await accept(host, configuration: configuration)
        return client
    }

    // MARK: - Calls

    private func received(_ message: [UInt8], from key: ObjectIdentifier) async {
        guard let connection = clients[key]?.connection else { return }
        let envelope: RPCEnvelope
        do {
            envelope = try RPCEnvelope(json: message)
        } catch {
            send(RPCFailure(id: nil, error: error), on: connection)
            return
        }
        switch envelope {
        case .request(let id, let method):
            answer(id, method, message, from: key)
        case .notification:
            // Only long calls listen to `$/cancel`, and a newer client's other notifications are additive.
            break
        case .success, .failure:
            // The host calls no client: a client that answers one disagrees with it about the protocol.
            platform.log.error("A client sent a response, but the host makes no calls; closing its connection.")
            await connection.close()
        }
    }

    private func answer(_ id: RequestID, _ method: String, _ message: [UInt8], from key: ObjectIdentifier) {
        guard var client = clients[key] else { return }
        if method == RPCMethod.initialize.name {
            do {
                _ = try RPCCoding.decode(RPCRequest<InitializeParams>.self, from: message)
            } catch {
                send(RPCFailure(id: id, error: error), on: client.connection)
                return
            }
            client.isIntroduced = true
            clients[key] = client
            reply(id, handshake(), on: client.connection)
            return
        }
        guard client.isIntroduced else {
            send(RPCFailure(id: id, error: RPCErrorObject(.unauthorized)), on: client.connection)
            return
        }
        switch method {
        case RPCMethod.handover.name:
            stop(id, message, on: client.connection) { (daemon, params: HandoverParams) async throws(HostError) in
                try await daemon.handOver(to: params.build)
            }
            return
        case RPCMethod.shutdown.name:
            stop(id, message, on: client.connection) { (daemon, _: Empty) async throws(HostError) in
                try await daemon.shutDown()
            }
            return
        default:
            break
        }
        send(
            RPCFailure(id: id, error: RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)),
            on: client.connection
        )
    }

    private func handshake() -> InitializeResult {
        InitializeResult(
            hostId: identity.hostId,
            build: identity.build,
            protocolVersion: ProtocolVersion.current,
            capabilities: Capability.current,
            os: platform.system.os,
            arch: platform.system.arch,
            hostTime: Timestamp(Date()),
            runId: runId
        )
    }

    /// Answers `host.handover` or `host.shutdown`: the daemon lets go, the caller gets the answer, and the
    /// process ends once the caller hangs up on it, since the answer may still be queued until then.
    private func stop<Params: Codable & Sendable>(
        _ id: RequestID,
        _ message: [UInt8],
        on connection: FrameConnection,
        _ body: @escaping @Sendable (any HostDaemonControl, Params) async throws(HostError) -> Void
    ) {
        let params: Params
        do {
            params = try RPCCoding.decode(RPCRequest<Params>.self, from: message).params
        } catch {
            send(RPCFailure(id: id, error: error), on: connection)
            return
        }
        guard let daemon else {
            send(RPCFailure(id: id, error: RPCErrorObject(.refused(.notADaemon))), on: connection)
            return
        }
        Task {
            do throws(HostError) {
                try await body(daemon, params)
            } catch {
                send(RPCFailure(id: id, error: RPCErrorObject(error)), on: connection)
                return
            }
            reply(id, Empty(), on: connection)
            await Self.waitForEnd(of: connection, upTo: Self.hangUpWait)
            await daemon.exit()
        }
    }

    /// Waits until `connection` ends, or `limit` passes.
    private static func waitForEnd(of connection: FrameConnection, upTo limit: Duration) async {
        let (signal, continuation) = AsyncStream.makeStream(of: Void.self)
        let ended = Task {
            _ = await connection.ended()
            continuation.yield()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            continuation.yield()
        }
        for await _ in signal { break }
        ended.cancel()
        timer.cancel()
    }

    private func reply(_ id: RequestID, _ result: some Codable & Sendable, on connection: FrameConnection) {
        do {
            try connection.sendRPC(try RPCCoding.encode(RPCSuccess(id: id, result: result)))
        } catch is HostError {
            send(RPCFailure(id: id, error: RPCErrorObject(.internal)), on: connection)
        } catch {
            // The connection ended: nobody is left to answer.
        }
    }

    private func send(_ failure: RPCFailure, on connection: FrameConnection) {
        guard let json = try? RPCCoding.encode(failure) else { return }
        try? connection.sendRPC(json)
    }

    private func ended(_ key: ObjectIdentifier) async {
        guard let client = clients.removeValue(forKey: key) else { return }
        let end = await client.connection.ended()
        switch end {
        case .closed, .transportClosed:
            break
        case .timedOut, .violation, .creditViolation, .misdirectedInput:
            platform.log.error("A client connection broke: \(end)")
        }
    }
}

/// One client connection of the engine.
private struct Client {
    let connection: FrameConnection
    /// Whether the client made the handshake, which every other call waits for.
    var isIntroduced = false
}
