import DrakkarModel
import DrakkarProtocol

package struct TerminalAgent: Codable, Hashable, Sendable {
    package var agentID: String
    package var kind: AgentKind
    package var sessionID: String?
    package var workspace: AgentWorkspace?

    package init(agentID: String, kind: AgentKind, sessionID: String?, workspace: AgentWorkspace?) {
        self.agentID = agentID
        self.kind = kind
        self.sessionID = sessionID
        self.workspace = workspace
    }
}

package enum TerminalSessionNews: Sendable, Hashable {
    case leftByLastRun(TerminalSessionID, TerminalAgent)
    case ended(TerminalSessionID)
}
