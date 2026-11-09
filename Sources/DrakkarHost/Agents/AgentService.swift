import DrakkarModel
import DrakkarProtocol

/// A fact about the turn of a pane's agent that a client told, on its way into the engine's order of hooks.
struct ToldTurnFact: Sendable {
    var told: AgentTurnParams
    /// The agent of a launch, whose own timings its waits take.
    var agent: AgentKind?
    /// The connection of the client that told it, which does not take it back.
    var origin: String
    /// Called once the fact is queued after every hook queued before it.
    var queued: @Sendable () -> Void
}

/// The `agent.*` group: the agents a client starts in terminals of the host's machine, the workspace of each agent
/// pane (``AgentPlaces``) and what the client learns of their turns.
struct AgentService: CallService {
    let terminals: any HostTerminals
    let places: AgentPlaces
    /// Told the pane of each `agent.forget`, whose agent no longer keeps the machine awake.
    let forgotten: AsyncStream<String>.Continuation
    /// Told each fact about the turn of a pane's agent: its start, and what the client tells with `agent.turn`.
    let turns: AsyncStream<ToldTurnFact>.Continuation

    var group: String { "agent" }

    func answer(_ call: HostCall) async throws -> CallReply {
        switch call.method {
        case RPCMethod.agentStart.name:
            let params = try call.params(AgentStartParams.self)
            // Placed and started before the program runs: its first hook comes after both.
            if let placement = params.placement {
                places.place(placement)
                let launched = AgentTurnFact.launched(withPrompt: params.withPrompt ?? false, session: params.sessionID)
                await queue(AgentTurnParams(agentID: placement.agentID, fact: launched), of: params.agent, call)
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
            await queue(try call.params(AgentTurnParams.self), of: nil, call)
            return .value(Empty())
        default:
            throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: call.method)
        }
    }

    /// Hands `told` to the engine and waits until it is queued after the hooks read so far: the answer, and so the
    /// agent's program, comes after it.
    private func queue(_ told: AgentTurnParams, of agent: AgentKind?, _ call: HostCall) async {
        await withCheckedContinuation { (queued: CheckedContinuation<Void, Never>) in
            let fact = ToldTurnFact(told: told, agent: agent, origin: call.origin) { queued.resume() }
            // An engine that is gone takes nothing: the answer need not wait.
            if case .terminated = turns.yield(fact) { queued.resume() }
        }
    }
}
