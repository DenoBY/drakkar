import DrakkarModel
import DrakkarProtocol

protocol PendingAsksEngine: AreaEngine {
    var pendingAsks: EnginePendingAsks { get }
    var hasResponder: Bool { get }

    func turnEntry(of agentID: String) -> AgentTurns.Entry?
    func publish(_ body: HostEventBody, key: String)
    func answered(subagent id: String, of agentID: String)
}

extension HostEngine: PendingAsksEngine {
    func answered(subagent id: String, of agentID: String) {
        turns.take(.subagentAnswered(id), of: agentID, origin: nil, on: self)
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

    func followAsks(_ event: AgentEvent, of agentID: String) {
        pendingAsks.take(event, of: agentID, on: self)
    }

    func followAsks(ofTurnOf agentID: String) {
        pendingAsks.turnChanged(of: agentID, on: self)
    }
}
