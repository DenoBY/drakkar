import DrakkarModel
import DrakkarProtocol

/// The `agent.*` group: the agents a client starts in terminals of the host's machine, the workspace of each agent
/// pane (``AgentPlaces``) and what the client learns of their turns.
struct AgentService: CallService {
    let terminals: any HostTerminals
    let places: AgentPlaces
    /// Told the pane of each `agent.forget`, whose agent no longer keeps the machine awake.
    let forgotten: AsyncStream<String>.Continuation
    /// Told each fact about the turn of a pane's agent: its start, and what the client tells with `agent.turn`.
    let turns: AsyncStream<AgentTurnParams>.Continuation

    var group: String { "agent" }

    func answer(_ call: HostCall) async throws -> CallReply {
        switch call.method {
        case RPCMethod.agentStart.name:
            let params = try call.params(AgentStartParams.self)
            // Placed and started before the program runs: its first hook may come before the answer does.
            if let placement = params.placement {
                places.place(placement)
                let launched = AgentTurnFact.launched(withPrompt: params.withPrompt ?? false, session: params.sessionID)
                turns.yield(AgentTurnParams(agentID: placement.agentID, fact: launched))
            }
            return .value(try await terminals.open(params.terminal))
        case RPCMethod.agentPlace.name:
            places.place(try call.params(AgentPlacement.self))
            return .value(Empty())
        case RPCMethod.agentForget.name:
            let agentID = try call.params(AgentForgetParams.self).agentID
            places.forget(agentID)
            forgotten.yield(agentID)
            return .value(Empty())
        case RPCMethod.agentTurn.name:
            turns.yield(try call.params(AgentTurnParams.self))
            return .value(Empty())
        default:
            throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: call.method)
        }
    }
}
