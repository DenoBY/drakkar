import DrakkarModel
import DrakkarProtocol

protocol AgentTerminalsEngine: AreaEngine {
    var agentTerminals: EngineAgentTerminals { get }
    nonisolated var terminals: any HostTerminals { get }

    func turnEntry(of agentID: String) -> AgentTurns.Entry?
    func workspace(ofAgent agentID: String) -> AgentWorkspace?
    func isOpen(_ connection: ObjectIdentifier) -> Bool
    func deviceKind(of peer: HostEngine.Peer) -> DeviceKind?
    func terminalChanged(_ session: TerminalSessionID, to state: AgentTerminalState?)
    func pressed(_ presses: [TerminalPress], ofAgent agentID: String)
}

extension AgentTerminalsEngine {
    func attachTerminal(_ params: TerminalAttachParams, input: InboundStream, by client: TerminalClient)
        async throws(HostError) -> any TerminalFeed
    {
        try await agentTerminals.attach(params, input: input, by: client, on: self)
    }

    func resizeTerminal(_ params: TerminalResizeParams, by client: TerminalClient) async throws(HostError) {
        try await agentTerminals.resize(params, by: client, on: self)
    }

    func takeControl(_ params: TerminalControlTakeParams, by client: TerminalClient) throws(HostError) -> UInt32 {
        try agentTerminals.takeControl(params, by: client, on: self)
    }

    func requestHistory(_ params: TerminalSnapshotParams, by client: TerminalClient) async throws(HostError) {
        try await agentTerminals.feed(params, of: client).requestHistory()
    }

    func listTerminals(for client: TerminalClient) async -> [TerminalSessionInfo] {
        await agentTerminals.list(for: client, on: self)
    }

    func signalTerminal(_ params: TerminalSignalParams, by client: TerminalClient) async throws(HostError) {
        try await agentTerminals.signal(params, by: client, on: self)
    }

    func paste(
        _ params: TerminalPasteParams,
        by client: TerminalClient,
        reading upload: @Sendable () async throws -> [UInt8]
    ) async throws -> String {
        try await agentTerminals.paste(params, by: client, reading: upload, on: self)
    }
}

extension HostEngine: AgentTerminalsEngine {
    func followTerminal(_ event: AgentEvent, of agentID: String) {
        agentTerminals.take(event, of: agentID, on: self)
    }

    package nonisolated func queueTerminalNews(_ news: TerminalSessionNews) {
        _ = hooks.order.enqueue {
            await self.isolated {
                switch news {
                case .leftByLastRun(let session, let agent): $0.resume(agent, in: session)
                case .ended(let session): $0.terminalEnded(session)
                }
            }
        }
    }

    private func terminalEnded(_ session: TerminalSessionID) {
        guard let agentID = agentTerminals.sessionEnded(session, on: self),
            turnEntry(of: agentID)?.turn.isStarting == true
        else { return }
        // No hook tells the end of an agent whose session never started, and no window may be there to tell its code.
        turns.take(.exited(code: 1), of: agentID, origin: nil, on: self)
    }

    private func resume(_ agent: TerminalAgent, in session: TerminalSessionID) {
        guard agentTerminals.resumes(agent, in: session, on: self) else { return }
        if !places.isPlaced(agent.agentID) {
            places.place(AgentPlacement(agentID: agent.agentID, workspace: agent.workspace))
        }
        turns.agents.resume(agent, at: turnNow())
        turns.readTitle(of: agent.agentID, on: self)
        followAgentsLeft([agent.agentID])
    }

    func deviceKind(of peer: Peer) -> DeviceKind? {
        #if DEBUG
            if case .responder = peer { return .iPhone }
        #endif
        return devices?.book.pairs.first { $0.device == peer.device }?.kind
    }

    func terminalChanged(_ session: TerminalSessionID, to state: AgentTerminalState?) {
        publish(state.map(HostEventBody.terminalChanged) ?? .terminalClosed, key: session.rawValue)
    }

    func pressed(_ presses: [TerminalPress], ofAgent agentID: String) {
        var leavesText = false
        for press in presses {
            if case .key(let key) = press, pendingAsks.answer(by: key, ofAgent: agentID, on: self) { continue }
            leavesText = leavesText || press.leavesText
        }
        guard leavesText, turnEntry(of: agentID)?.turn.displayStatus != .needsYou else { return }
        queueText(ofAgent: agentID)
    }
}

struct TerminalClient: Hashable, Sendable {
    let connection: ObjectIdentifier
    let origin: String
    let peer: HostEngine.Peer

    var hasTabs: Bool { peer.appliesWindowActions }
}

extension TerminalClient {
    init(_ call: HostCall) {
        self.init(connection: ObjectIdentifier(call.connection), origin: call.origin, peer: call.peer)
    }
}

extension TerminalSessionID {
    /// The session of a terminal that its window runs itself: the pane has one at a time.
    package init(pane agentID: String) {
        self.init(rawValue: agentID.lowercased())
    }
}
