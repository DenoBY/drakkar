import DrakkarHost
import DrakkarProtocol

/// The terminal of a session: every byte the program writes goes into the headless terminal and the ring, and on
/// to the clients attached; their input goes to the program.
///
/// A client attaches with where its screen is. Still inside the ring and of an epoch this session gave, it gets
/// only the bytes it missed. Otherwise it gets a snapshot of a new epoch, taken where the stream is between
/// sequences, then the live stream from the snapshot's offset. A client whose stream fell behind (its queue
/// dropped for a slow connection) gets a snapshot of a new epoch the same way.
///
/// When the program ends, each stream gets the last screen before its `end`: a queue that drops the stream's DATA
/// after that, here or in the daemon, sends the screen in its place, since nobody is left to take a snapshot.
actor TerminalSession {
    private struct Attachment {
        let connection: FrameConnection
        let stream: UInt32
        var epoch: UInt32
        /// The snapshot it waits for the stream to reach ground for.
        var awaits: TerminalSnapshotScope?
        /// Passes the client's input on; it ends with the attachment.
        var input: Task<Void, Never>?
        var isCopy = false

        var awaitsSnapshot: Bool { awaits != nil }
        var takesOutput: Bool { awaits == nil || isCopy && epoch > 0 }
    }

    private let terminal: HeadlessTerminal
    private let pty: PseudoTerminal
    /// What goes to the program, in order: the clients' input and the terminal's answers.
    private nonisolated let writes: AsyncStream<[UInt8]>
    private nonisolated let writer: AsyncStream<[UInt8]>.Continuation
    private var ring = OutputRing()
    private var attachments: [AttachmentKey: Attachment] = [:]
    private var lastEpoch: UInt32 = 0
    private var nextStream: UInt32 = 1
    private var ended = false
    /// The connections whose daemon holds a stream's last screen for its client.
    private var lastScreenTakers: Set<ObjectIdentifier> = []
    private var sizeAskedByClients: TerminalSize
    private var holder: ObjectIdentifier?

    /// - Parameters:
    ///   - size: The terminal's size when the program starts.
    ///   - pty: The pseudo-terminal the program runs on.
    /// - Throws: `SystemError` when libghostty-vt cannot make a terminal.
    init(size: TerminalSize, pty: PseudoTerminal) throws(SystemError) {
        terminal = try HeadlessTerminal(size: size)
        self.pty = pty
        sizeAskedByClients = size
        (writes, writer) = AsyncStream.makeStream(of: [UInt8].self)
    }

    /// Writes the program's input on a thread of its own until the session ends; a write blocks while the
    /// program does not read.
    nonisolated func writeInput() async {
        let lane = BlockingLane()
        let pty = pty
        for await bytes in writes {
            _ = await lane.run { pty.writeBlocking(bytes) }
        }
        await lane.shutDown()
    }

    /// How many bytes the program wrote.
    var offset: UInt64 { ring.end }

    /// Whether the program and its terminal are gone.
    var hasEnded: Bool { ended }

    /// Gives the streams on `connection` the last screen when the program ends: its daemon said it holds it.
    func sendLastScreen(on connection: FrameConnection) {
        lastScreenTakers.insert(ObjectIdentifier(connection))
    }

    /// Takes bytes the program wrote.
    func take(_ bytes: [UInt8]) {
        bytes.withUnsafeBufferPointer { all in
            var start = 0
            while start < all.count {
                let rest = UnsafeBufferPointer(rebasing: all[start...])
                if attachments.values.contains(where: \.awaitsSnapshot), !terminal.isAtGround {
                    let count = terminal.writeUntilGround(rest)
                    guard count > 0 else {
                        // The terminal refused the bytes: they go in whole, and the snapshot waits for the next.
                        terminal.write(rest)
                        emit(rest)
                        break
                    }
                    emit(UnsafeBufferPointer(rebasing: rest[..<count]))
                    start += count
                    if terminal.isAtGround { takeAwaitedSnapshots() }
                } else {
                    terminal.write(rest)
                    emit(rest)
                    start = all.count
                }
            }
        }
        let answers = terminal.takeAnswers()
        if !answers.isEmpty { writer.yield(answers) }
    }

    /// Ends every attachment's stream: the program and its terminal are gone.
    func end() {
        ended = true
        writer.finish()
        // No more output comes to reach ground: whoever waits for a snapshot gets it as the terminal is.
        takeAwaitedSnapshots()
        lastEpoch += 1
        let anyTaker = attachments.values.contains { lastScreenTakers.contains(ObjectIdentifier($0.connection)) }
        let screen = anyTaker ? terminal.snapshot(.screen) : []
        for attachment in attachments.values {
            attachment.input?.cancel()
            if lastScreenTakers.contains(ObjectIdentifier(attachment.connection)) {
                send(screen, .screen, epoch: lastEpoch, flags: [.snapshot, .lastScreen], to: attachment)
            }
            try? attachment.connection.send(
                DataChunk(stream: attachment.stream, epoch: attachment.epoch, offset: ring.end, flags: .end, bytes: [])
            )
        }
        attachments = [:]
    }

    /// Attaches a client: its output stream on `connection` and its input.
    ///
    /// - Returns: The stream the output goes on.
    /// - Throws: `HostError.notFound` once the program ended.
    func attach(_ params: TerminalAttachParams, on connection: FrameConnection) async throws(HostError)
        -> TerminalAttachment
    {
        guard !ended else { throw .notFound }
        resize(params.size)
        let stream = nextStream
        nextStream += 1
        // The daemon passes the stream on: the last screen goes to it, held for clients whose queue drops.
        await connection.open(stream, policy: .dropsWhenLaggingToRelay)
        let key = AttachmentKey(connection: ObjectIdentifier(connection), stream: stream)
        if let resume = params.resume, resume.epoch > 0, resume.epoch <= lastEpoch,
            let missed = ring.bytes(from: resume.offset)
        {
            let attachment = Attachment(
                connection: connection,
                stream: stream,
                epoch: resume.epoch,
                awaits: nil
            )
            attachments[key] = attachment
            send(missed, from: resume.offset, to: attachment)
        } else {
            attachments[key] = Attachment(connection: connection, stream: stream, epoch: 0, awaits: .scrollback)
            if terminal.isAtGround { takeAwaitedSnapshots() }
        }
        terminal.answersQueries = false
        let inbound = await connection.inboundStream(params.inputStream)
        let writer = writer
        // Off the actor: input never waits behind the output the terminal is parsing.
        attachments[key]?.input = Task { await Self.forward(inbound, to: writer) }
        return TerminalAttachment(streamId: stream)
    }

    func copy(on connection: FrameConnection) async throws(HostError) -> TerminalAttachment {
        let stream = nextStream
        nextStream += 1
        await connection.open(stream, policy: .dropsWhenLaggingToRelay)
        guard !ended else { throw .notFound }
        let key = AttachmentKey(connection: ObjectIdentifier(connection), stream: stream)
        attachments[key] = Attachment(connection: connection, stream: stream, epoch: 0, awaits: .screen, isCopy: true)
        if terminal.isAtGround { takeAwaitedSnapshots() }
        return TerminalAttachment(streamId: stream)
    }

    func requestSnapshot(_ scope: TerminalSnapshotScope, of stream: UInt32, on connection: FrameConnection)
        throws(HostError) -> UInt32
    {
        let key = AttachmentKey(connection: ObjectIdentifier(connection), stream: stream)
        guard let copy = attachments[key], copy.isCopy else { throw .notFound }
        let epochBefore = lastEpoch
        attachments[key]?.awaits = max(copy.awaits ?? scope, scope)
        if terminal.isAtGround { takeAwaitedSnapshots() }
        return epochBefore
    }

    /// Stops a client's stream; its `end` goes out at once.
    func detach(_ stream: UInt32, on connection: FrameConnection) {
        let key = AttachmentKey(connection: ObjectIdentifier(connection), stream: stream)
        guard let attachment = attachments.removeValue(forKey: key) else { return }
        attachment.input?.cancel()
        try? connection.send(
            DataChunk(stream: stream, epoch: attachment.epoch, offset: ring.end, flags: .end, bytes: [])
        )
        answerQueriesIfAlone()
    }

    /// Forgets the attachments of a connection that ended.
    func forget(_ connection: FrameConnection) {
        lastScreenTakers.remove(ObjectIdentifier(connection))
        for (key, attachment) in attachments where key.connection == ObjectIdentifier(connection) {
            attachment.input?.cancel()
        }
        attachments = attachments.filter { $0.key.connection != ObjectIdentifier(connection) }
        answerQueriesIfAlone()
        release(from: connection)
    }

    /// Gives a client whose stream fell behind a snapshot of a new epoch.
    func resync(_ stream: UInt32, on connection: FrameConnection) {
        let key = AttachmentKey(connection: ObjectIdentifier(connection), stream: stream)
        // The client keeps its scrollback: only what was dropped of the screen is lost.
        guard let attachment = attachments[key], attachment.awaits == nil else { return }
        attachments[key]?.awaits = .screen
        if terminal.isAtGround { takeAwaitedSnapshots() }
    }

    /// Takes the client's size: the headless terminal's and the program's.
    func resize(_ size: TerminalSize) {
        guard size.cols > 0, size.rows > 0 else { return }
        sizeAskedByClients = size
        if holder == nil { apply(size) }
    }

    func hold(_ size: TerminalSize, for connection: FrameConnection) {
        guard size.cols > 0, size.rows > 0 else { return }
        holder = ObjectIdentifier(connection)
        apply(size)
    }

    func release(from connection: FrameConnection) {
        guard holder == ObjectIdentifier(connection) else { return }
        holder = nil
        guard sizeAskedByClients != terminal.size else { return }
        apply(sizeAskedByClients)
        replaceScreensLaidOutForTheHeldSize()
    }

    private func replaceScreensLaidOutForTheHeldSize() {
        for (key, attachment) in attachments where !attachment.isCopy && !attachment.awaitsSnapshot {
            attachments[key]?.awaits = .screen
        }
        if terminal.isAtGround { takeAwaitedSnapshots() }
    }

    private func apply(_ size: TerminalSize) {
        guard size != terminal.size else { return }
        terminal.resize(size)
        pty.resize(size)
        for copy in attachments.values where copy.isCopy && copy.takesOutput {
            send([], from: ring.end, to: copy)
        }
    }

    nonisolated func type(_ bytes: [UInt8]) {
        writer.yield(bytes)
    }

    private static func forward(_ inbound: InboundStream, to writer: AsyncStream<[UInt8]>.Continuation) async {
        do {
            for try await chunk in inbound where !chunk.bytes.isEmpty {
                writer.yield(chunk.bytes)
            }
        } catch {
            // The connection ended: the client attaches again on its next one.
        }
    }

    private func answerQueriesIfAlone() {
        if attachments.values.allSatisfy(\.isCopy) { terminal.answersQueries = true }
    }

    private func emit(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard !bytes.isEmpty else { return }
        let at = ring.end
        ring.append(bytes)
        let live = attachments.values.filter(\.takesOutput)
        guard !live.isEmpty else { return }
        let array = Array(bytes)
        for attachment in live {
            send(array, from: at, to: attachment)
        }
    }

    private func send(_ bytes: [UInt8], from offset: UInt64, to attachment: Attachment) {
        let most = attachment.isCopy ? SessionCopyChunk.mostContent : DataChunk.maximumBytes
        let isSizeAlone = attachment.isCopy && bytes.isEmpty
        for start in stride(from: 0, to: isSizeAlone ? 1 : bytes.count, by: most) {
            let piece = Array(bytes[start..<min(start + most, bytes.count)])
            let chunk = DataChunk(
                stream: attachment.stream,
                epoch: attachment.epoch,
                offset: offset + UInt64(start),
                bytes: attachment.isCopy ? SessionCopyChunk(size: terminal.size, content: piece).bytes : piece
            )
            // A connection that ended forgets its attachments.
            guard (try? attachment.connection.send(chunk)) != nil else { return }
        }
    }

    private func send(
        _ snapshot: [UInt8],
        _ scope: TerminalSnapshotScope,
        epoch: UInt32,
        flags: DataFlags,
        to attachment: Attachment
    ) {
        let most = attachment.isCopy ? SessionCopyChunk.mostContent : DataChunk.maximumBytes
        for start in stride(from: 0, to: max(snapshot.count, 1), by: most) {
            let end = min(start + most, snapshot.count)
            var piece = Array(snapshot[start..<end])
            if attachment.isCopy {
                let isLast = end == snapshot.count
                piece = SessionCopyChunk(size: terminal.size, scope: scope, isLastPart: isLast, content: piece).bytes
            }
            let chunk = DataChunk(
                stream: attachment.stream,
                epoch: epoch,
                offset: ring.end,
                flags: flags,
                bytes: piece
            )
            guard (try? attachment.connection.send(chunk)) != nil else { return }
        }
    }

    /// Sends a snapshot of a new epoch to each attachment that waits for one; the stream is at ground.
    private func takeAwaitedSnapshots() {
        let waiting = attachments.filter(\.value.awaitsSnapshot)
        guard !waiting.isEmpty else { return }
        var snapshots: [TerminalSnapshotScope: (TerminalSnapshotScope, [UInt8])] = [:]
        for (key, var attachment) in waiting {
            guard let asked = attachment.awaits else { continue }
            let (scope, snapshot) = snapshots[asked] ?? terminal.snapshot(answering: asked)
            snapshots[asked] = (scope, snapshot)
            lastEpoch += 1
            attachment.epoch = lastEpoch
            attachment.awaits = nil
            attachments[key] = attachment
            send(snapshot, scope, epoch: lastEpoch, flags: .snapshot, to: attachment)
        }
    }
}

private struct AttachmentKey: Hashable {
    let connection: ObjectIdentifier
    let stream: UInt32
}
