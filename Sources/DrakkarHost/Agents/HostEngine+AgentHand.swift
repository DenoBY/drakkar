import DrakkarModel
import DrakkarProtocol

extension HostEngine {
    /// Hands the agent `agentID` a text of the user through its adapter's courier, whatever its turn does: the agent keeps it until
    /// it can take it.
    func hand(_ text: String, to agentID: String) async -> Bool {
        guard let turn = openTurns[agentID], turn.exit == nil else { return false }
        let recipient = AgentRecipient(
            seat: AgentSeat(pane: agentID, session: turn.sessionID),
            type: { [weak self] bytes in
                await self?.isolated { $0.agentActions.type(bytes, toAgent: agentID, on: $0) } ?? false
            },
            isFromUser: true
        )
        guard let courier = adapters[followedAgent(of: agentID)]?.courier(to: recipient) else { return false }
        return await courier(text)
    }

    func give(model: String, toAgent agentID: String) async throws(HostError) {
        guard let turn = openTurns[agentID], turn.exit == nil else { throw .notFound }
        let seat = AgentSeat(pane: agentID, session: turn.sessionID)
        guard let set = adapters[followedAgent(of: agentID)]?.modelSetter(for: seat) else {
            throw .refused(.notOnThisMachine)
        }
        try await set(model)
    }

    func sendQueue(ofAgent agentID: String) async throws(HostError) -> Bool {
        guard let turn = openTurns[agentID], turn.exit == nil else { throw .notFound }
        let seat = AgentSeat(pane: agentID, session: turn.sessionID)
        guard let send = adapters[followedAgent(of: agentID)]?.queueSender(for: seat) else {
            throw .refused(.notOnThisMachine)
        }
        return try await send()
    }
}
