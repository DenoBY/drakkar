import DrakkarModel
import DrakkarProtocol

extension HostEngine {
    /// The turn of the agent in the pane `agentID` as the engine follows it, `nil` for a pane it knows no turn of.
    package func turn(ofAgent agentID: String) -> AgentTurn? {
        turns[agentID]?.turn
    }

    package func checksShells(ofAgent agentID: String) -> Bool {
        turns.checksShells(ofAgent: agentID)
    }

    #if DEBUG
        package func liveStatus(ofSession session: String, by kind: AgentKind) -> AgentPresence.Status? {
            turns.waits.live[kind]?.first { $0.sessionID == session }?.status
        }
    #endif

    package func forgetAgentSession(_ session: String) {
        turns.forgetSession(session, on: self)
    }
}
