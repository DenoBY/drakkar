import DrakkarModel
import DrakkarProtocol

protocol AgentTerminalsEngine: AreaEngine {
    var agentTerminals: EngineAgentTerminals { get }
    nonisolated var terminals: any HostTerminals { get }

    func turnEntry(of agentID: String) -> AgentTurns.Entry?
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
}

extension HostEngine: AgentTerminalsEngine {
    func followTerminal(_ event: AgentEvent, of agentID: String) {
        agentTerminals.take(event, of: agentID, on: self)
    }

    func deviceKind(of peer: Peer) -> DeviceKind? {
        devices?.book.pairs.first { $0.device == peer.device }?.kind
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
