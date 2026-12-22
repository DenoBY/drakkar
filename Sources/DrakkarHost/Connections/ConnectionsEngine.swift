import DrakkarModel
import DrakkarProtocol

protocol ConnectionsEngine: AreaEngine {
    var connections: EngineConnections { get }
    nonisolated var connectionsBook: (any ConnectionsBook)? { get }
    nonisolated var connectionEdits: (any ConnectionsBookEdits)? { get }

    func publish(_ body: HostEventBody, key: String)
}

extension HostEngine: ConnectionsEngine {}

protocol ConnectionBookEngine: AreaEngine {
    func answerConnectionBook(_ call: ConnectionBookCall, origin: String) async throws(ConnectionsBookError)
        -> CallReply
}

extension HostEngine: ConnectionBookEngine {}
