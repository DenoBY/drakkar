import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The terminals of the machine's agents, as clients without tabs of their own reach them: each gets a copy, and one
/// client at a time controls a terminal and gives it its size.
///
/// A terminal belongs to its owner, the window that shows it or, on a machine without one, nobody. A client takes
/// control until another takes it or it leaves, which gives the terminal and its size back. Each change has a new
/// number, never used again: input and sizes that carry another go nowhere.
///
/// It lives on its engine's actor: what reads or changes it takes that engine.
final class EngineAgentTerminals {
    /// A session of one run of its agent: the next run in the same pane may have the same id.
    private struct Key: Hashable {
        let session: TerminalSessionID
        let run: UInt32
    }

    private struct Client {
        let client: TerminalClient
        let feed: TerminalCopyFeed
        let typing: Task<Void, Never>?
    }

    private struct Copy {
        enum Request {
            case none
            case waiting
            case made(TerminalSnapshotScope)
        }

        let id: UInt32
        let reading: Task<Void, Never>?
        var opened: (any TerminalCopy)?
        var request = Request.made(.screen)
        var offset: UInt64 = 0
    }

    private final class Session {
        let key: Key
        private(set) var agent: TerminalAgent
        let source: any TerminalSource
        let launch: Int?
        let openedAt = Timestamp(Date())
        var controller: TerminalClient?
        var shownController: TerminalController?
        var control: UInt32
        var presses = TerminalPressReader()
        var size: TerminalSize?
        var told: AgentTerminalState?

        var wantedSize: TerminalSize?
        var heldSize: TerminalSize?
        var isSizeWaiting = false
        var sizePace = TerminalPace(every: TerminalLimits.sizeInterval)

        var clients: [Client] = []
        var copy: Copy?
        var snapshotPace = TerminalPace(TerminalLimits.snapshotsPerInterval, every: TerminalLimits.snapshotInterval)

        init(key: Key, agent: TerminalAgent, source: any TerminalSource, launch: Int?) {
            self.key = key
            self.agent = agent
            self.source = source
            self.launch = launch
            control = key.run
        }

        var agentID: String { agent.agentID }

        func runs(session: String) {
            guard agent.sessionID != session else { return }
            agent.sessionID = session
            source.keepForNextRun(agent)
        }

        var state: AgentTerminalState {
            AgentTerminalState(
                sessionId: key.session,
                agentID: agentID,
                controller: shownController,
                control: control,
                size: size
            )
        }

        func isControlled(by client: TerminalClient, under number: UInt32?) -> Bool {
            controller == client && control == number
        }
    }

    private var sessions: [TerminalSessionID: Session] = [:]
    private var filesOnTheirWay: [ObjectIdentifier: Int] = [:]
    private var lastNumber: UInt32 = 0
    private let clock: TerminalClock

    init(clock: TerminalClock = TerminalClock()) {
        self.clock = clock
    }

    var states: [AgentTerminalState] {
        sessions.values.map(\.state).sorted { $0.sessionId.rawValue < $1.sessionId.rawValue }
    }

    var snapshot: JSONValue { (try? JSONValue(encoding: states)) ?? .array([]) }

    var sessionsByAgent: [String: TerminalSessionID] {
        Dictionary(sessions.values.map { ($0.agentID, $0.key.session) }) { first, _ in first }
    }

    private func newNumber() -> UInt32 {
        lastNumber += 1
        return lastNumber
    }

    private subscript(key: Key) -> Session? {
        sessions[key.session].flatMap { $0.key == key ? $0 : nil }
    }

    // MARK: - Agents

    /// Takes the terminal an agent was started in; one the user started in a shell has none here.
    func runs(in launch: TerminalLaunch, agentID: String, on engine: isolated some AgentTerminalsEngine) {
        let id =
            switch launch {
            case .direct: TerminalSessionID(pane: agentID)
            case .session(let session): session
            }
        close(ofAgent: agentID, on: engine)
        // Its end may have come before the word of its terminal.
        guard let entry = engine.turnEntry(of: agentID), entry.turn.exit == nil, !entry.turn.isRetired,
            let source = engine.terminals.source(of: id)
        else { return }
        let agent = TerminalAgent(
            agentID: agentID,
            kind: entry.kind,
            sessionID: entry.turn.sessionID,
            workspace: engine.workspace(ofAgent: agentID)
        )
        source.keepForNextRun(agent)
        open(id, of: agent, source, on: engine)
    }

    func resumes(_ agent: TerminalAgent, in id: TerminalSessionID, on engine: isolated some AgentTerminalsEngine)
        -> Bool
    {
        let turn = engine.turnEntry(of: agent.agentID)?.turn
        guard turn?.exit == nil, turn?.isRetired != true, sessions[id] == nil,
            !sessions.values.contains(where: { $0.agentID == agent.agentID }),
            let source = engine.terminals.source(of: id)
        else { return false }
        open(id, of: agent, source, on: engine)
        return true
    }

    private func open(
        _ id: TerminalSessionID,
        of agent: TerminalAgent,
        _ source: any TerminalSource,
        on engine: isolated some AgentTerminalsEngine
    ) {
        let session = Session(
            key: Key(session: id, run: newNumber()),
            agent: agent,
            source: source,
            launch: engine.turnEntry(of: agent.agentID)?.launches
        )
        sessions[id] = session
        tell(session, on: engine)
    }

    func sessionEnded(_ id: TerminalSessionID, on engine: isolated some AgentTerminalsEngine) -> String? {
        guard let session = sessions[id] else { return nil }
        close(session, on: engine)
        guard let entry = engine.turnEntry(of: session.agentID), entry.launches == session.launch else { return nil }
        return session.agentID
    }

    func take(_ event: AgentEvent, of agentID: String, on engine: isolated some AgentTerminalsEngine) {
        // The shell it ran in may go on: that one is the user's.
        if case .sessionEnded(let reason) = event.kind, !reason.agentGoesOn {
            close(ofAgent: agentID, on: engine)
        } else {
            sessions.values.first { $0.agentID == agentID }?.runs(session: event.sessionID)
        }
    }

    func take(_ fact: AgentTurnFact, of agentID: String, on engine: isolated some AgentTerminalsEngine) {
        switch fact {
        case .launchFailed, .programMissing, .exited, .retired: close(ofAgent: agentID, on: engine)
        default: break
        }
    }

    func agentGone(_ agentID: String, on engine: isolated some AgentTerminalsEngine) {
        close(ofAgent: agentID, on: engine)
    }

    private func close(ofAgent agentID: String, on engine: isolated some AgentTerminalsEngine) {
        if let session = sessions.values.first(where: { $0.agentID == agentID }) { close(session, on: engine) }
    }

    private func close(_ session: Session, on engine: isolated some AgentTerminalsEngine) {
        sessions[session.key.session] = nil
        endCopy(of: session)
        session.wantedSize = nil
        applySize(of: session)
        session.source.keepForNextRun(nil)
        engine.terminalChanged(session.key.session, to: nil)
    }

    private func tell(_ session: Session, on engine: isolated some AgentTerminalsEngine) {
        let state = session.state
        guard session.told != state else { return }
        session.told = state
        engine.terminalChanged(state.sessionId, to: state)
    }

    // MARK: - Control

    /// The owner gets the size of its window back, whatever `size` says.
    func takeControl(
        _ params: TerminalControlTakeParams,
        by client: TerminalClient,
        on engine: isolated some AgentTerminalsEngine
    ) throws(HostError) -> UInt32 {
        let session = try session(params.sessionId, of: client, on: engine)
        guard !client.hasTabs else {
            giveBack(session, on: engine)
            return session.control
        }
        want(params.size, for: session, on: engine)
        if session.controller != client { change(session, to: client, on: engine) }
        return session.control
    }

    /// A client with tabs that sends no number is one that attached to the session itself.
    func resize(
        _ params: TerminalResizeParams,
        by client: TerminalClient,
        on engine: isolated some AgentTerminalsEngine
    ) async throws(HostError) {
        if params.control == nil, client.hasTabs { return try await engine.terminals.resize(params) }
        guard let session = sessions[params.sessionId] else { throw .notFound }
        guard session.isControlled(by: client, under: params.control) else { throw .refused(.notInControl) }
        want(params.size, for: session, on: engine)
    }

    func type(_ bytes: [UInt8], toAgent agentID: String) -> Bool {
        guard let session = sessions.values.first(where: { $0.agentID == agentID }) else { return false }
        session.source.write(bytes)
        return true
    }

    private func type(
        _ bytes: [UInt8],
        under control: UInt32,
        by client: TerminalClient,
        into key: Key,
        on engine: isolated some AgentTerminalsEngine
    ) {
        guard let session = self[key], session.isControlled(by: client, under: control) else { return }
        session.source.write(bytes)
        engine.pressed(session.presses.read(bytes), ofAgent: session.agentID)
    }

    func connectionGone(_ connection: ObjectIdentifier, on engine: isolated some AgentTerminalsEngine) {
        for session in sessions.values {
            for gone in session.clients where gone.client.connection == connection {
                remove(gone.feed, from: session.key, on: engine)
            }
            if session.controller?.connection == connection { giveBack(session, on: engine) }
        }
    }

    private func giveBack(_ session: Session, on engine: isolated some AgentTerminalsEngine) {
        guard session.controller != nil else { return }
        session.wantedSize = nil
        applySize(of: session)
        change(session, to: nil, on: engine)
    }

    private func change(
        _ session: Session,
        to controller: TerminalClient?,
        on engine: isolated some AgentTerminalsEngine
    ) {
        session.controller = controller
        session.shownController = controller.map { TerminalController(device: engine.deviceKind(of: $0.peer)) }
        session.control = newNumber()
        session.presses = TerminalPressReader()
        tell(session, on: engine)
    }

    // MARK: - Size

    private func want(_ size: TerminalSize, for session: Session, on engine: isolated some AgentTerminalsEngine) {
        session.wantedSize = TerminalLimits.clamped(size)
        guard !session.isSizeWaiting, session.wantedSize != session.heldSize else { return }
        let wait = session.sizePace.next(at: clock.now())
        guard wait > .zero else { return applySize(of: session) }
        session.isSizeWaiting = true
        after(wait, in: session.key, on: engine) { terminals, session in
            session.isSizeWaiting = false
            terminals.applySize(of: session)
        }
    }

    private func applySize(of session: Session) {
        guard session.wantedSize != session.heldSize else { return }
        session.heldSize = session.wantedSize
        session.source.hold(session.wantedSize)
    }

    private func after(
        _ wait: Duration,
        in key: Key,
        on engine: isolated some AgentTerminalsEngine,
        _ work: @escaping @Sendable (EngineAgentTerminals, Session) -> Void
    ) {
        let sleep = clock.sleep
        engine.background.follow { [weak engine] in
            guard (try? await sleep(wait)) != nil else { return }
            await engine?.isolated {
                guard let session = $0.agentTerminals[key] else { return }
                work($0.agentTerminals, session)
            }
        }
    }

    // MARK: - Clients

    /// A copy leaves the terminal its size, and the epoch of a chunk of `input` is the number of the control its keys
    /// are sent under.
    func attach(
        _ params: TerminalAttachParams,
        input: InboundStream,
        by client: TerminalClient,
        on engine: isolated some AgentTerminalsEngine
    ) async throws(HostError) -> any TerminalFeed {
        if client.hasTabs { return try await engine.terminals.attach(params, input: input) }
        let session = try session(params.sessionId, of: client, on: engine)
        guard copyCount(of: client) < client.peer.mostTerminals else { throw .refused(.tooMuchAtOnce) }
        let key = session.key
        let wanted = params.historyRows.map(TerminalLimits.history) ?? .screen
        let feed = TerminalCopyFeed(wanting: wanted) { [weak engine] in
            await engine?.isolated { $0.agentTerminals.askSnapshot(of: key, on: $0) }
        } leave: { [weak engine] feed in
            await engine?.isolated { $0.agentTerminals.remove(feed, from: key, on: $0) }
        }
        let typing = engine.background.follow { [weak engine] in
            do {
                for try await chunk in input where !chunk.bytes.isEmpty {
                    await engine?.isolated {
                        $0.agentTerminals.type(chunk.bytes, under: chunk.epoch, by: client, into: key, on: $0)
                    }
                }
            } catch {
                // The connection ended.
            }
        }
        session.clients.append(Client(client: client, feed: feed, typing: typing))
        if session.copy == nil { openCopy(of: session, on: engine) }
        if session.copy?.opened != nil {
            feed.open()
            askSnapshot(of: key, on: engine)
        }
        guard await feed.opened() else {
            remove(feed, from: key, on: engine)
            throw .notFound
        }
        return feed
    }

    private func session(
        _ id: TerminalSessionID,
        of client: TerminalClient,
        on engine: isolated some AgentTerminalsEngine
    ) throws(HostError) -> Session {
        guard let session = sessions[id], engine.isOpen(client.connection) else { throw .notFound }
        return session
    }

    private func copyCount(of client: TerminalClient) -> Int {
        sessions.values.reduce(0) { $0 + $1.clients.count { $0.client == client } }
    }

    private func remove(_ feed: TerminalCopyFeed, from key: Key, on engine: isolated some AgentTerminalsEngine) {
        feed.end()
        guard let session = self[key], let index = session.clients.firstIndex(where: { $0.feed === feed })
        else { return }
        let gone = session.clients.remove(at: index)
        gone.typing?.cancel()
        if session.clients.isEmpty { endCopy(of: session) }
        if gone.client == session.controller, !session.clients.contains(where: { $0.client == gone.client }) {
            giveBack(session, on: engine)
        }
        tell(session, on: engine)
    }

    func feed(_ params: TerminalSnapshotParams, of client: TerminalClient) throws(HostError) -> TerminalCopyFeed {
        let feeds = sessions[params.sessionId]?.clients.filter { $0.client == client }.map(\.feed) ?? []
        let named = feeds.first { $0.stream == params.streamId }
        let justAnswered = feeds.last { $0.stream == nil }
        guard let feed = named ?? justAnswered else { throw .notFound }
        return feed
    }

    func list(for client: TerminalClient, on engine: isolated some AgentTerminalsEngine) async
        -> [TerminalSessionInfo]
    {
        let running = await engine.terminals.list()
        guard !client.hasTabs else { return running }
        let starts = Dictionary(running.map { ($0.sessionId, $0.startedAt) }) { first, _ in first }
        return sessions.values
            .map { TerminalSessionInfo(sessionId: $0.key.session, startedAt: starts[$0.key.session] ?? $0.openedAt) }
            .sorted { $0.sessionId.rawValue < $1.sessionId.rawValue }
    }

    func signal(
        _ params: TerminalSignalParams,
        by client: TerminalClient,
        on engine: isolated some AgentTerminalsEngine
    ) async throws(HostError) {
        if !client.hasTabs { _ = try session(params.sessionId, of: client, on: engine) }
        try await engine.terminals.signal(params)
    }

    func paste(
        _ params: TerminalPasteParams,
        by client: TerminalClient,
        reading upload: @Sendable () async throws -> [UInt8],
        on engine: isolated some AgentTerminalsEngine
    ) async throws -> String {
        guard !client.hasTabs else {
            return try await engine.terminals.paste(try await upload(), named: params.name, into: params.sessionId)
        }
        _ = try session(params.sessionId, of: client, on: engine)
        let others = filesOnTheirWay[client.connection, default: 0]
        guard others < client.peer.mostFilesOnTheirWay else { throw HostError.refused(.tooMuchAtOnce) }
        filesOnTheirWay[client.connection] = others + 1
        defer {
            let left = filesOnTheirWay[client.connection, default: 1] - 1
            filesOnTheirWay[client.connection] = left > 0 ? left : nil
        }
        let bytes = try await upload()
        _ = try session(params.sessionId, of: client, on: engine)
        return try await engine.terminals.paste(bytes, named: params.name, into: params.sessionId)
    }

    // MARK: - The copy

    private func openCopy(of session: Session, on engine: isolated some AgentTerminalsEngine) {
        let (key, id, source, sleep) = (session.key, newNumber(), session.source, clock.sleep)
        let wait = session.snapshotPace.next(at: clock.now())
        let reading = engine.background.follow { [weak engine] in
            if (try? await sleep(wait)) != nil, let copy = await source.openCopy() {
                var isRead = await engine?.isolated { $0.agentTerminals.opened(copy, as: id, of: key) }
                while isRead == true, let piece = await copy.next() {
                    isRead = await engine?.isolated { $0.agentTerminals.take(piece, from: id, of: key, on: $0) }
                }
                copy.close()
            }
            await engine?.isolated { $0.agentTerminals.copyEnded(id, of: key, on: $0) }
        }
        session.copy = Copy(id: id, reading: reading)
        if reading == nil { endCopy(of: session) }
    }

    private func opened(_ copy: any TerminalCopy, as id: UInt32, of key: Key) -> Bool {
        guard let session = self[key], session.copy?.id == id else { return false }
        session.copy?.opened = copy
        for client in session.clients { client.feed.open() }
        return true
    }

    private func take(
        _ piece: TerminalPiece,
        from id: UInt32,
        of key: Key,
        on engine: isolated some AgentTerminalsEngine
    ) -> Bool {
        guard let session = self[key], let copy = session.copy, copy.id == id else { return false }
        let feeds = session.clients.map(\.feed)
        switch piece {
        case .output(let bytes):
            for feed in feeds { feed.take(output: bytes, at: copy.offset) }
            session.copy?.offset += UInt64(bytes.count)
        case .snapshot(let scope, let bytes, let size):
            // Before the output it is for: the events of a connection overtake its streams.
            take(size, of: session, on: engine)
            if case .made(let asked) = copy.request, scope >= asked { session.copy?.request = .none }
            for feed in feeds { feed.take(scope, bytes, at: copy.offset) }
            askSnapshot(of: key, on: engine)
        case .resized(let size):
            take(size, of: session, on: engine)
            // One that grew fills up from a scrollback the clients may not have.
            for feed in feeds { feed.wantScreen() }
            askSnapshot(of: key, on: engine)
        case .gap:
            for feed in feeds { feed.missOutput() }
            // The place in the output tells a client whether it missed any of it.
            session.copy?.offset += 1
        }
        return true
    }

    private func take(_ size: TerminalSize, of session: Session, on engine: isolated some AgentTerminalsEngine) {
        session.size = size
        tell(session, on: engine)
    }

    private func askSnapshot(of key: Key, on engine: isolated some AgentTerminalsEngine) {
        guard let session = self[key], let copy = session.copy, copy.opened != nil, case .none = copy.request,
            session.clients.contains(where: { $0.feed.wanted != nil })
        else { return }
        let wait = session.snapshotPace.next(at: clock.now())
        guard wait > .zero else { return requestSnapshot(of: session) }
        session.copy?.request = .waiting
        after(wait, in: key, on: engine) { [id = copy.id] terminals, session in
            guard session.copy?.id == id else { return }
            terminals.requestSnapshot(of: session)
        }
    }

    private func requestSnapshot(of session: Session) {
        let scope = session.clients.compactMap(\.feed.wanted).max()
        session.copy?.request = scope.map { .made($0) } ?? .none
        if let scope { session.copy?.opened?.requestSnapshot(scope) }
    }

    private func copyEnded(_ id: UInt32, of key: Key, on engine: isolated some AgentTerminalsEngine) {
        guard let session = self[key], session.copy?.id == id else { return }
        endCopy(of: session)
        giveBack(session, on: engine)
        tell(session, on: engine)
    }

    private func endCopy(of session: Session) {
        session.copy?.reading?.cancel()
        session.copy = nil
        session.size = nil
        for client in session.clients {
            client.typing?.cancel()
            client.feed.end()
        }
        session.clients = []
    }
}
