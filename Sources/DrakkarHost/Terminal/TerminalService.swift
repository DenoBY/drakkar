import DrakkarProtocol

/// The `terminal.*` group over the machine's ``HostTerminals``.
///
/// An attachment is a live stream that drops for a snapshot: when the client's queue falls behind, the
/// connection drops it, and the session sends a snapshot of a new epoch on the same stream.
struct TerminalService: CallService {
    let terminals: any HostTerminals
    let attachments: Attachments
    /// Where the agents of the panes whose terminals it opens work.
    let places: AgentPlaces
    let scratch: ScratchFolder?
    let engine: EngineReach<any AgentTerminalsEngine>

    var group: String { "terminal" }

    func answer(_ call: HostCall) async throws -> CallReply {
        switch call.method {
        case RPCMethod.terminalOpen.name:
            return .value(try await open(try call.params(TerminalOpenParams.self)))
        case RPCMethod.terminalAttach.name:
            let params = try call.params(TerminalAttachParams.self)
            let input = await call.connection.inboundStream(params.inputStream)
            let feed = try await (try engine()).attachTerminal(params, input: input, by: TerminalClient(call))
            let attachments = attachments
            let connection = ObjectIdentifier(call.connection)
            return .live { stream in
                feed.goes(on: stream.id)
                await stream.dropsWhenLagging()
                let work = Task { await Self.forward(feed, to: stream) }
                await attachments.add(Attachments.Key(connection: connection, stream: stream.id), work)
                await withTaskCancellationHandler {
                    await work.value
                } onCancel: {
                    work.cancel()
                }
                await attachments.remove(Attachments.Key(connection: connection, stream: stream.id))
                await feed.detach()
            }
        case RPCMethod.terminalDetach.name:
            let params = try call.params(TerminalDetachParams.self)
            await attachments.stop(
                Attachments.Key(connection: ObjectIdentifier(call.connection), stream: params.streamId)
            )
            return .value(Empty())
        case RPCMethod.terminalResize.name, RPCMethod.terminalControlTake.name, RPCMethod.terminalSnapshot.name:
            return .value(try await controlled(call))
        case RPCMethod.terminalClose.name:
            try await terminals.close(try call.params(TerminalCloseParams.self).sessionId)
            return .value(Empty())
        case RPCMethod.terminalList.name:
            return .value(await (try engine()).listTerminals(for: TerminalClient(call)))
        case RPCMethod.terminalSignal.name:
            let params = try call.params(TerminalSignalParams.self)
            try await (try engine()).signalTerminal(params, by: TerminalClient(call))
            return .value(Empty())
        case RPCMethod.terminalForeground.name:
            return .value(try await terminals.foreground(of: try call.params(TerminalForegroundParams.self).sessionId))
        case RPCMethod.terminalPasteUpload.name:
            return .value(TerminalPaste(path: try await paste(try call.params(TerminalPasteParams.self), of: call)))
        default:
            throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: call.method)
        }
    }

    private func controlled(_ call: HostCall) async throws -> any Codable & Sendable {
        let (engine, client) = (try engine(), TerminalClient(call))
        switch call.method {
        case RPCMethod.terminalControlTake.name:
            let params = try call.params(TerminalControlTakeParams.self)
            return TakenTerminalControl(control: try await engine.takeControl(params, by: client))
        case RPCMethod.terminalSnapshot.name:
            try await engine.requestHistory(try call.params(TerminalSnapshotParams.self), by: client)
        default:
            try await engine.resizeTerminal(try call.params(TerminalResizeParams.self), by: client)
        }
        return Empty()
    }

    private func paste(_ params: TerminalPasteParams, of call: HostCall) async throws -> String {
        do {
            return try await (try engine()).paste(params, by: TerminalClient(call)) {
                try await call.upload(
                    params.upload,
                    atMost: TerminalPaste.limit,
                    patience: call.peer.uploadPatience
                )
            }
        } catch {
            await call.connection.discard(params.upload)
            throw error
        }
    }

    /// Opens a terminal, its pane placed first: the agent its shell runs may send a hook before the answer goes.
    private func open(_ params: TerminalOpenParams) async throws -> TerminalLaunch {
        if let placement = params.placement { places.place(placement) }
        if let folder = params.cwd { try scratch?.make(for: folder) }
        return try await terminals.open(params)
    }

    /// Sends the feed's chunks on the stream until the session ends or the attachment stops; a stop sends the
    /// stream's `end` itself, so the client's iteration ends too.
    static func forward(_ feed: any TerminalFeed, to stream: LiveStream) async {
        let resyncs = Task {
            for await _ in stream.lags {
                await feed.resync()
            }
        }
        defer { resyncs.cancel() }
        var last: DataChunk?
        var part = 0
        for await chunk in feed.chunks {
            let isSnapshot = chunk.flags.contains(.snapshot)
            if let limit = feed.partBytes, part > 0,
                !isSnapshot || chunk.epoch != last?.epoch || part + chunk.bytes.count > limit
            {
                await stream.flush()
                part = 0
            }
            if isSnapshot { part += chunk.bytes.count }
            // A last screen goes to the stream's queue, which holds it for a drop.
            stream.send(chunk)
            if chunk.flags.contains(.end) { return }
            if !chunk.flags.contains(.lastScreen) { last = chunk }
        }
        stream.send(
            DataChunk(stream: 0, epoch: last?.epoch ?? 0, offset: last.map(Self.after) ?? 0, flags: .end, bytes: [])
        )
    }

    /// The offset after a chunk: a snapshot does not move the stream.
    private static func after(_ chunk: DataChunk) -> UInt64 {
        chunk.flags.contains(.snapshot) ? chunk.offset : chunk.offset + UInt64(chunk.bytes.count)
    }
}

/// The attachments that run, by connection and stream: `terminal.detach` stops one.
actor Attachments {
    struct Key: Hashable {
        let connection: ObjectIdentifier
        let stream: UInt32
    }

    private var running: [Key: Task<Void, Never>] = [:]

    func add(_ key: Key, _ task: Task<Void, Never>) {
        running[key] = task
    }

    func remove(_ key: Key) {
        running[key] = nil
    }

    func stop(_ key: Key) {
        running.removeValue(forKey: key)?.cancel()
    }
}
