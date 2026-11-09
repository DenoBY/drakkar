import Darwin
import DrakkarProtocol
import Foundation
import os

/// The app's end of the terminals of its servers: `drakkar-remote attach`, run by a surface, dials its socket
/// and names its pane; the broker attaches it to the pane's session over the machine's one connection.
///
/// - The helper never reaches ssh: the machine's `HostClient` is the app's, and the connection's credits are
///   shared by its terminals.
/// - A chunk of the session counts as processed once the helper's connection took it: a helper that does not
///   keep up holds the session's stream back, and the host sends a snapshot when it falls behind.
/// - A dropped connection to the machine is not the helper's business: the broker attaches again with where the
///   pane's screen is, and the helper gets the bytes it missed, or a snapshot of a new epoch.
package actor AttachBroker {
    /// What a pane shows: a session of a machine.
    package struct Pane: Sendable {
        package var client: HostClient
        package var session: TerminalSessionID

        package init(client: HostClient, session: TerminalSessionID) {
            self.client = client
            self.session = session
        }
    }

    private struct Registered {
        var pane: Pane
        var token: String
        /// Where the pane's screen is, for the next attach.
        var position: TerminalPosition?
        var size: TerminalSize?
    }

    /// The socket the helpers dial.
    package nonisolated let socketPath: String
    /// How long a reattach waits between looks at a machine that is not connected.
    static let reconnectLook: Duration = .milliseconds(250)
    private var panes: [String: Registered] = [:]
    private var listener: DispatchSourceRead?
    private static let log = Logger(subsystem: "dev.drakkar", category: "terminal")

    /// - Parameter socketPath: The socket's path in a private folder of this user's, short enough for `sun_path`.
    package init(socketPath: String) {
        self.socketPath = socketPath
    }

    /// Listens for helpers.
    ///
    /// - Throws: `LocalSocketError` when it cannot listen on its socket.
    package func start() throws(LocalSocketError) {
        guard listener == nil else { return }
        let descriptor = try LocalSocket.listen(socketPath)
        let source = DispatchSource.makeReadSource(
            fileDescriptor: descriptor,
            queue: DispatchQueue(label: "dev.drakkar.attach.accept")
        )
        source.setEventHandler { [weak self] in
            let accepted = accept(descriptor, nil, nil)
            guard accepted >= 0 else { return }
            _ = fcntl(accepted, F_SETFD, FD_CLOEXEC)
            var one: Int32 = 1
            setsockopt(accepted, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            guard isOwnUser(accepted) else {
                close(accepted)
                return
            }
            let transport = DescriptorTransport(descriptor: accepted)
            Task { await self?.serve(transport) }
        }
        source.setCancelHandler {
            close(descriptor)
        }
        source.resume()
        listener = source
    }

    /// Stops listening; the helpers attached run on until their sessions end.
    package func stop() {
        listener?.cancel()
        listener = nil
        unlink(socketPath)
    }

    /// Registers a pane for its helper.
    ///
    /// - Returns: The token the helper proves its pane with, for `DRAKKAR_ATTACH_TOKEN`.
    package func register(_ pane: String, _ target: Pane) -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        arc4random_buf(&bytes, bytes.count)
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        panes[pane] = Registered(pane: target, token: token)
        return token
    }

    /// Forgets a pane; its helper's next attach is refused.
    package func remove(_ pane: String) {
        panes[pane] = nil
    }

    // MARK: - Helpers

    private func serve(_ transport: any HostTransport) async {
        // A socket of this Mac cannot drop silently: no heartbeat.
        let connection = FrameConnection(transport: transport, role: .host, configuration: .inMemory)
        await connection.start()
        var messages = connection.rpcMessages.makeAsyncIterator()
        guard let first = await messages.next(), case .request(let id, let method)? = try? RPCEnvelope(json: first),
            method == RPCMethod.attachOpen.name,
            let params = try? RPCCoding.decode(RPCRequest<AttachOpenParams>.self, from: first).params,
            let registered = panes[params.pane], Self.same(registered.token, params.token)
        else {
            Self.log.error("A helper named a pane or a token the app does not know.")
            await connection.close()
            return
        }
        panes[params.pane]?.size = params.size
        let stream: UInt32 = 1
        reply(id, TerminalAttachment(streamId: stream), on: connection)
        let input = await connection.inboundStream(params.inputStream)
        let hostInput = HostInput()
        let forwarding = Task { await hostInput.forward(input) }
        let relay = Task { await self.relay(params.pane, to: connection, on: stream, input: hostInput) }
        while let message = await messages.next() {
            await answer(message, of: params.pane, on: connection)
        }
        relay.cancel()
        forwarding.cancel()
    }

    private func answer(_ message: [UInt8], of pane: String, on connection: FrameConnection) async {
        guard case .request(let id, let method)? = try? RPCEnvelope(json: message) else { return }
        guard method == RPCMethod.attachResize.name,
            let size = try? RPCCoding.decode(RPCRequest<AttachResizeParams>.self, from: message).params.size,
            let registered = panes[pane]
        else {
            let error = RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)
            if let json = try? RPCCoding.encode(RPCFailure(id: id, error: error)) { try? connection.sendRPC(json) }
            return
        }
        panes[pane]?.size = size
        reply(id, Empty(), on: connection)
        // Offline, the size goes with the next attach.
        _ = try? await registered.pane.client.call(
            .terminalResize,
            TerminalResizeParams(sessionId: registered.pane.session, size: size)
        )
    }

    /// Passes the pane's session to the helper until the session ends, attaching again after each drop.
    ///
    /// A helper that leaves detaches the session's stream: the host would go on sending to nobody, and its terminal
    /// would leave the program's queries unanswered.
    private func relay(_ pane: String, to helper: FrameConnection, on stream: UInt32, input: HostInput) async {
        while !Task.isCancelled, let registered = panes[pane] {
            let client = registered.pane.client
            guard case .connected = await client.state else {
                try? await Task.sleep(for: Self.reconnectLook)
                continue
            }
            let size = registered.size ?? TerminalSize(cols: 80, rows: 24)
            let opened: (result: TerminalAttachment, streams: TwoWayStream)
            do {
                opened = try await client.open { inputStream in
                    (
                        RPCMethod.terminalAttach,
                        TerminalAttachParams(
                            sessionId: registered.pane.session,
                            resume: registered.position,
                            size: size,
                            inputStream: inputStream
                        )
                    )
                }
            } catch .offline {
                // The connection dropped between the look and the call: attach again once it is back.
                continue
            } catch {
                // The session ended while the machine was away, or the host refuses it: the pane's stream ends.
                if error != .notFound { Self.log.error("A pane's attach failed: \(String(describing: error))") }
                try? helper.send(DataChunk(stream: stream, offset: 0, flags: .end, bytes: []))
                return
            }
            input.use(opened.streams.outbound)
            do {
                if try await pass(opened.streams.inbound.confirmedWhenProcessed, of: pane, to: helper, on: stream) {
                    return
                }
            } catch {
                // The helper's connection ended, or the machine's: only the second is attached again.
            }
            let helperLeft = await helper.end != nil
            if Task.isCancelled || helperLeft {
                let detach = TerminalDetachParams(sessionId: registered.pane.session, streamId: opened.result.streamId)
                // Its own task: a cancelled one would fail the call at once.
                Task { _ = try? await client.call(.terminalDetach, detach) }
                return
            }
        }
    }

    /// Passes one attachment's chunks to the helper.
    ///
    /// - Returns: True when the session ended.
    private func pass(_ output: InboundStream, of pane: String, to helper: FrameConnection, on stream: UInt32)
        async throws -> Bool
    {
        for try await chunk in output {
            var passed = chunk
            passed.stream = stream
            try await helper.write(passed)
            await output.processed(chunk)
            if chunk.flags.contains(.end) { return true }
            if chunk.flags.contains(.snapshot) {
                panes[pane]?.position = TerminalPosition(epoch: chunk.epoch, offset: chunk.offset)
            } else {
                let offset = chunk.offset + UInt64(chunk.bytes.count)
                panes[pane]?.position = TerminalPosition(epoch: chunk.epoch, offset: offset)
            }
        }
        return false
    }

    private func reply<Result: Codable & Sendable>(_ id: RequestID, _ result: Result, on connection: FrameConnection) {
        guard let json = try? RPCCoding.encode(RPCSuccess(id: id, result: result)) else { return }
        try? connection.sendRPC(json)
    }

    /// Compares tokens in time that does not depend on where they differ.
    private static func same(_ left: String, _ right: String) -> Bool {
        let left = Array(left.utf8)
        let right = Array(right.utf8)
        guard left.count == right.count else { return false }
        return zip(left, right).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// Whether the process at the other end of a socket runs as this user.
private func isOwnUser(_ descriptor: Int32) -> Bool {
    var user: uid_t = 0
    var group: gid_t = 0
    return getpeereid(descriptor, &user, &group) == 0 && user == getuid()
}

/// The helper's input on its way to the machine: the stream of the current attachment, which changes with each
/// reconnect.
private final class HostInput: Sendable {
    private let current = Shared<(stream: OutboundStream?, offset: UInt64)>((nil, 0))

    func use(_ stream: OutboundStream) {
        current.withLock { $0 = (stream, 0) }
    }

    func forward(_ input: InboundStream) async {
        do {
            for try await chunk in input where !chunk.bytes.isEmpty {
                let (stream, offset) = current.withLock { current in
                    defer { current.offset += UInt64(chunk.bytes.count) }
                    return current
                }
                // Typed while the machine is away, the input is lost, as on a terminal whose program is busy
                // elsewhere; a dropped connection already refuses it.
                try? stream?.send(chunk.bytes, at: offset, flags: .input)
            }
        } catch {
            // The helper left.
        }
    }
}
