import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol PendingAsksEngine: AreaEngine {
    var pendingAsks: EnginePendingAsks { get }
    var hasResponder: Bool { get }
    /// `nil` on a server: its agents' terminals are on whichever Mac shows them.
    var nameOfThisMac: String? { get }

    func turnEntry(of agentID: String) -> AgentTurns.Entry?
    func publish(_ body: HostEventBody, key: String)
    func answered(subagent id: String, of agentID: String)
    func answered(agent agentID: String, at date: Date)
    func turnNow() -> Date
    func name(of peer: HostEngine.Peer, at origin: String) -> String?
}

extension HostEngine: PendingAsksEngine {
    var nameOfThisMac: String? { devices.map { PlainLine($0.machineName()).text } }

    func name(of peer: Peer, at origin: String) -> String? {
        switch peer {
        case .window: nameOfThisMac
        case .stranger: nil
        case .device(let id): pairedDevices.name(of: id)?.text
        case .socket, .provenWindow: nameGiven(at: origin)
        #if DEBUG
            case .responder: nameGiven(at: origin)
        #endif
        }
    }

    func answered(subagent id: String, of agentID: String) {
        turns.take(.subagentAnswered(id), of: agentID, origin: nil, on: self)
    }

    func answered(agent agentID: String, at date: Date) {
        turns.take(.askAnswered(at: date), of: agentID, origin: nil, on: self)
    }

    func wholeAsk(_ id: PendingAsk.ID, for origin: String, as peer: Peer) throws(HostError) -> PendingAsk {
        try pendingAsks.whole(id, for: origin, as: peer)
    }

    func answerAsk(_ params: PendingAskAnswerParams, by origin: String, as peer: Peer) async throws(HostError)
        -> PendingAskOutcome
    {
        try await pendingAsks.answer(params, by: origin, as: peer, on: self)
    }

    func returnAsk(_ id: PendingAsk.ID) {
        pendingAsks.close(id, as: .alreadyAnswered, on: self)
    }

    func hasAsk(of agentID: String) -> Bool { pendingAsks.hasAsk(of: agentID) }

    func wasJustAnswered(_ agentID: String, within limit: Duration) -> Bool {
        pendingAsks.wasJustAnswered(agentID, within: limit)
    }

    func followAsks(_ event: AgentEvent, of agentID: String) {
        pendingAsks.take(event, of: agentID, on: self)
    }

    func followAsks(ofTurnOf agentID: String) {
        pendingAsks.turnChanged(of: agentID, on: self)
    }
}
