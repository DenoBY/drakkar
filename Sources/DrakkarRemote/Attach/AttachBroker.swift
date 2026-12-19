import Darwin
import DrakkarModel
import DrakkarProtocol
import Foundation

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

    /// A pane's client connected to a host the pane may attach to.
    private struct ReachedClient {
        var client: HostClient
        var host: InitializeResult
        /// How the client may use the host.
        var compatibility: Compatibility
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
    /// How long a helper may take to name its pane once it dialed; the helper names it at once.
    private let openTimeout: Duration
    /// Connections that have not named their pane yet; one more is closed as it comes, so a process that dials and
    /// says nothing cannot pile them up.
    private let openingLimit: Int
    private nonisolated let opening = Shared(0)
    private var panes: [String: Registered] = [:]
    /// The panes attached to their session now: what their surface types reaches the machine.
    private var attached: Set<String> = []
    /// Those who wait for a pane to attach, each with its own id.
    private var attachWaiters: [String: [UUID: CheckedContinuation<Bool, Never>]] = [:]
    /// The panes whose session was gone when the machine answered again with a host started anew, with when the
    /// connection dropped.
    private var endedWithMachine: [String: Date] = [:]
    /// The relays' waits for their machine's client to connect, by pane: a move to another client ends one.
    private var clientWaits: [String: Task<(InitializeResult, Compatibility)?, Never>] = [:]
    /// How many relays wait for their pane's client to connect.
    var clientWaitCount: Int { clientWaits.count }
    /// How many times a relay found its machine's host about to be updated and waited for the update.
    private(set) var waitsForUpdatedHost = 0
    private var listener: DispatchSourceRead?
    private static let log = DrakkarLog(.terminal)

    /// - Parameters:
    ///   - socketPath: The socket's path in a private folder of this user's, short enough for `sun_path`.
    ///   - openTimeout: How long a helper may take to name its pane once it dialed.
    ///   - openingLimit: How many connections may wait to name their pane at once: far more than panes open together.
    package init(socketPath: String, openTimeout: Duration = .seconds(10), openingLimit: Int = 64) {
        self.socketPath = socketPath
        self.openTimeout = openTimeout
        self.openingLimit = openingLimit
    }

    /// Listens for helpers.
    ///
    /// - Throws: `LocalSocketError` when it cannot listen on its socket.
    package func start() throws(LocalSocketError) {
        guard listener == nil else { return }
        let descriptor = try LocalSocket.listen(socketPath)
        let opening = opening
        let openingLimit = openingLimit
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
            let admitted = opening.withLock { count in
                guard count < openingLimit else { return false }
                count += 1
                return true
            }
            guard admitted, isOwnUser(accepted) else {
                if admitted { opening.withLock { $0 -= 1 } }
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

    /// How many connections have not named their pane yet.
    nonisolated var connectionsNamingNoPane: Int {
        opening.withLock { $0 }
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

    /// Gives `pane` the client its machine is reached through from now on, as after the machine's link was replaced:
    /// its helper stays, and the broker attaches it through the new client from where its screen is.
    package func move(_ pane: String, to client: HostClient) {
        guard let registered = panes[pane], registered.pane.client !== client else { return }
        panes[pane]?.pane.client = client
        // The old client may never connect again.
        clientWaits.removeValue(forKey: pane)?.cancel()
    }

    /// Forgets a pane; its helper's next attach is refused.
    package func remove(_ pane: String) {
        panes[pane] = nil
        // Its relay waits no more for a client that may never connect.
        clientWaits.removeValue(forKey: pane)?.cancel()
        attached.remove(pane)
        endedWithMachine[pane] = nil
        for waiter in attachWaiters.removeValue(forKey: pane)?.values ?? [:].values { waiter.resume(returning: false) }
    }

    /// Returns once `pane` is attached to its session, at once when it is: text typed into it reaches the machine
    /// from then on.
    ///
    /// - Parameters:
    ///   - pane: The pane, as registered.
    ///   - limit: How long to wait at most: a protection, as the attach follows the machine's connection.
    /// - Returns: False for a pane not registered, one removed meanwhile, and after `limit`.
    package func waitAttached(_ pane: String, within limit: Duration) async -> Bool {
        if attached.contains(pane) { return true }
        guard panes[pane] != nil else { return false }
        let id = UUID()
        return await withCheckedContinuation { continuation in
            attachWaiters[pane, default: [:]][id] = continuation
            Task { [weak self] in
                try? await Task.sleep(for: limit)
                await self?.stopWaiting(id, for: pane)
            }
        }
    }

    /// When the connection to the machine of `pane` dropped, for a pane whose session was gone once the machine
    /// answered again with a host started anew, as after the machine restarted; `nil` for any other pane.
    package func endedWithMachine(_ pane: String) -> Date? {
        endedWithMachine[pane]
    }

    private func stopWaiting(_ id: UUID, for pane: String) {
        attachWaiters[pane]?.removeValue(forKey: id)?.resume(returning: false)
    }

    /// Notes whether `pane` is attached now; an attach lets its waiters go on.
    private func mark(_ pane: String, attached isAttached: Bool) {
        guard isAttached else {
            attached.remove(pane)
            return
        }
        attached.insert(pane)
        for waiter in attachWaiters.removeValue(forKey: pane)?.values ?? [:].values { waiter.resume(returning: true) }
    }

    // MARK: - Helpers

    private func serve(_ transport: any HostTransport) async {
        // A socket of this Mac cannot drop silently: no heartbeat.
        let connection = FrameConnection(transport: transport, role: .host, configuration: .inMemory)
        await connection.start()
        var messages = connection.rpcMessages.makeAsyncIterator()
        // A helper names its pane at once: one that says nothing is closed.
        let timeout = openTimeout
        let deadline = Task {
            try await Task.sleep(for: timeout)
            await connection.close()
        }
        let first = await messages.next()
        deadline.cancel()
        opening.withLock { $0 -= 1 }
        guard let first, case .request(let id, let method)? = try? RPCEnvelope(json: first),
            method == RPCMethod.attachOpen.name,
            let params = try? RPCCoding.decode(RPCRequest<AttachOpenParams>.self, from: first).params,
            let registered = panes[params.pane], Self.same(registered.token, params.token)
        else {
            Self.log.error("A helper named a pane or a token the app does not know.")
            await connection.close()
            return
        }
        panes[params.pane]?.size = params.size
        // A new helper runs in a new surface, whose screen is empty: it takes a snapshot, not what followed the last.
        panes[params.pane]?.position = nil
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
        // When the connection under the last attachment dropped, and the run of the host it was attached to; `nil`
        // until one did.
        var dropped: (date: Date, run: UUID)?
        // The run of the host the pane attaches to now.
        var run: UUID?
        // The state an attach was refused in for a reason that passes with it: the next attach waits for a change.
        var passing: HostClient.State?
        while !Task.isCancelled, panes[pane] != nil {
            guard let reached = await attachableClient(of: pane, other: passing) else { return }
            let (host, compatibility) = (reached.host, reached.compatibility)
            // Re-check after await: the pane may have gone, or been given another machine, meanwhile.
            guard let registered = panes[pane], registered.pane.client === reached.client else { continue }
            let client = registered.pane.client
            let seen = HostClient.State.connected(host, compatibility)
            passing = nil
            run = host.runId
            let params = TerminalAttachParams(
                sessionId: registered.pane.session,
                resume: registered.position,
                size: registered.size ?? TerminalSize(cols: 80, rows: 24),
                inputStream: 0
            )
            // Its own task: a helper that leaves meanwhile cancels the relay, and the attachment the host made then is
            // detached below rather than left sending to nobody.
            let attached = await Task { await Self.attach(params, on: client) }.value
            let opened: (result: TerminalAttachment, streams: TwoWayStream)
            switch attached {
            case .success(let value):
                opened = value
            case .failure(let error) where Self.passes(error, under: compatibility):
                passing = seen
                continue
            case .failure(let error):
                // The session ended while the machine was away, or the host refuses it: the pane's stream ends.
                noteRefused(pane, error, run: run, dropped: dropped)
                try? helper.send(DataChunk(stream: stream, offset: 0, flags: .end, bytes: []))
                return
            }
            input.use(opened.streams.outbound)
            await resizeIfMoved(pane, from: params.size, of: registered.pane)
            mark(pane, attached: true)
            defer {
                mark(pane, attached: false)
                input.stop()
            }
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
            if let run { dropped = (Date(), run) }
        }
    }

    /// Whether an attach refused with `error` is tried again once the client's state changed, rather than ending the
    /// pane's stream.
    private static func passes(_ error: HostError, under compatibility: Compatibility) -> Bool {
        switch error {
        // The connection dropped between the look and the call: attach again once it is back.
        case .offline: true
        // A host of another build answered between the look and the call: attach again once it is updated.
        case .versionMismatch: compatibility.hostUpdatedByDrakkar
        default: false
        }
    }

    /// Waits until the client of `pane` is connected to a host the pane may attach to (``attachable(_:other:)``): a move
    /// of the pane to another client ends the wait on the one it had, and the wait goes on for the new one.
    ///
    /// - Returns: The client and what its host answered; `nil` when the relay was cancelled meanwhile or the pane is
    ///   gone.
    private func attachableClient(of pane: String, other passing: HostClient.State?) async -> ReachedClient? {
        var passing = passing
        while let client = panes[pane]?.pane.client {
            let wait = Task { [passing] in await self.attachable(client, other: passing) }
            clientWaits[pane] = wait
            let reached = await withTaskCancellationHandler {
                await wait.value
            } onCancel: {
                wait.cancel()
            }
            if clientWaits[pane] == wait { clientWaits[pane] = nil }
            if let (host, compatibility) = reached {
                return ReachedClient(client: client, host: host, compatibility: compatibility)
            }
            guard !Task.isCancelled, panes[pane]?.pane.client !== client else { return nil }
            // A state of the old client says nothing of the new one.
            passing = nil
        }
        return nil
    }

    /// Waits until `client` is connected to a host a pane may attach to: not one Drakkar is about to update, whose
    /// daemon would soon hand over.
    ///
    /// - Parameters:
    ///   - client: The machine's client.
    ///   - passing: A state the client is in now that the attach should not take, until another came.
    /// - Returns: The host's answer and how the client may use it; `nil` when the wait was cancelled meanwhile.
    private func attachable(_ client: HostClient, other passing: HostClient.State?) async
        -> (InitializeResult, Compatibility)?
    {
        var passing = passing
        for await state in await client.states() {
            if state == passing { continue }
            passing = nil
            guard case .connected(let host, let compatibility) = state else { continue }
            guard !compatibility.hostBeingUpdated else {
                waitsForUpdatedHost += 1
                continue
            }
            return (host, compatibility)
        }
        return nil
    }

    /// Sends the session the pane's size when the helper changed it while the attach was on its way: the resize may
    /// have reached the session before the attach did.
    private func resizeIfMoved(_ pane: String, from attached: TerminalSize, of registered: Pane) async {
        guard let size = panes[pane]?.size, size != attached else { return }
        let resize = TerminalResizeParams(sessionId: registered.session, size: size)
        _ = try? await registered.client.call(.terminalResize, resize)
    }

    /// Notes why the host refused the attach of `pane` on its run `run`: a session gone with a host that started anew
    /// since the connection dropped ended with the machine, or its host, as after a restart; an agent that ended by
    /// itself meanwhile leaves the same run.
    private func noteRefused(_ pane: String, _ error: HostError, run: UUID?, dropped: (date: Date, run: UUID)?) {
        guard error == .notFound else {
            Self.log.error("A pane's attach failed", error: error)
            return
        }
        if let dropped, run != dropped.run { endedWithMachine[pane] = dropped.date }
    }

    /// Attaches to a session with `params`, its input on a stream of the client's.
    private static func attach(_ params: TerminalAttachParams, on client: HostClient) async
        -> Result<(result: TerminalAttachment, streams: TwoWayStream), HostError>
    {
        do {
            return .success(
                try await client.open { inputStream in
                    var params = params
                    params.inputStream = inputStream
                    return (RPCMethod.terminalAttach, params)
                }
            )
        } catch {
            return .failure(error)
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

    /// Drops what the helper sends from now on, until the next attachment: its stream ended with the connection.
    func stop() {
        current.withLock { $0 = (nil, 0) }
    }

    func forward(_ input: InboundStream) async {
        do {
            for try await chunk in input where !chunk.bytes.isEmpty {
                let (stream, offset) = current.withLock { current in
                    defer { current.offset += UInt64(chunk.bytes.count) }
                    return current
                }
                // Typed while the machine is away, the input is dropped, never sent later: the pane's strip says the
                // server is away, and keys typed blind could reach the agent long after.
                guard let stream else { continue }
                try? stream.send(chunk.bytes, at: offset, flags: .input)
            }
        } catch {
            // The helper left.
        }
    }
}

private extension Compatibility {
    var hostBeingUpdated: Bool { self == .hostUpdateNeeded }
    /// A host of another protocol is not updated by Drakkar, so a pane waiting for it would wait for ever.
    var hostUpdatedByDrakkar: Bool { self != .protocolMismatch }
}
