import DrakkarModel
import DrakkarProtocol

protocol FlowsEngine: AreaEngine {
    var flows: EngineFlows { get }
    nonisolated var adapters: HostAgentAdapters { get }
    nonisolated var places: AgentPlaces { get }
    var preferences: PreferencesStore { get }

    func publish(_ body: HostEventBody, key: String)
    func post(_ notice: HostNotice)
    func dismissNotice(subject: String)
    func reply(_ id: RequestID, _ result: some Codable & Sendable, on connection: FrameConnection)
    func send(_ failure: RPCFailure, on connection: FrameConnection)
}

extension HostEngine: FlowsEngine {}
