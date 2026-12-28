import DrakkarModel
import DrakkarProtocol

protocol AgentTerminalsEngine: AreaEngine {
    var agentTerminals: EngineAgentTerminals { get }
    nonisolated var terminals: any HostTerminals { get }

    func turnEntry(of agentID: String) -> AgentTurns.Entry?
    func isOpen(_ connection: ObjectIdentifier) -> Bool
    func terminalChanged(_ session: TerminalSessionID, to state: AgentTerminalState?)
}

extension AgentTerminalsEngine {
    func attachTerminal(_ params: TerminalAttachParams, input: InboundStream, by client: TerminalClient)
        async throws(HostError) -> any TerminalFeed
    {
        try await agentTerminals.attach(params, input: input, by: client, on: self)
    }

    func resizeTerminal(_ params: TerminalResizeParams, control: UInt32?, by client: TerminalClient)
        async throws(HostError)
    {
        try await agentTerminals.resize(params, control: control, by: client, on: self)
    }

    func takeControl(of session: TerminalSessionID, size: TerminalSize, by client: TerminalClient) throws(HostError)
        -> UInt32
    {
        try agentTerminals.takeControl(of: session, size: size, by: client, on: self)
    }
}

extension HostEngine: AgentTerminalsEngine {
    func followTerminal(_ event: AgentEvent, of agentID: String) {
        agentTerminals.take(event, of: agentID, on: self)
    }

    func terminalChanged(_ session: TerminalSessionID, to state: AgentTerminalState?) {}
}

struct AgentTerminalState: Hashable, Sendable {
    let session: TerminalSessionID
    let agentID: String
    var controller: String?
    var control: UInt32
    /// The grid the output is for; `nil` while no client looks at a copy.
    var size: TerminalSize?
}

struct TerminalClient: Hashable, Sendable {
    let connection: ObjectIdentifier
    let origin: String
    let peer: HostEngine.Peer

    var ownsTerminals: Bool { peer == .window }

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

extension HostError.RefusalReason {
    package static let notInControl = HostError.RefusalReason(rawValue: "notInControl")
}
