package struct AgentSessionAddress: Sendable, Hashable {
    /// What the tool takes as the recipient: the exact address of the session, else its name.
    package var recipient: String
    package var name: String?
    package var tool: String

    package init?(address: String?, name: String?, tool: String) {
        let name = name.flatMap { $0.isEmpty ? nil : $0 }
        guard let recipient = address ?? name else { return nil }
        self.recipient = recipient
        self.name = name
        self.tool = tool
    }
}

/// How an agent answers another: with a message tool both have, else with Drakkar's.
package enum AgentReplyWay: Sendable, Hashable {
    case session(AgentSessionAddress)
    /// `message_workspace` with the other's workspace, by its name in Drakkar's tools.
    case workspace(String)

    /// `message "<address>" (session cart-3a) with <tool>`.
    package var words: String {
        switch self {
        case .session(let address):
            let name = address.name.flatMap { $0 == address.recipient ? nil : " (session \($0))" } ?? ""
            return "message \"\(address.recipient)\"\(name) with \(address.tool)"
        case .workspace(let workspace):
            return "call \(DrakkarMCPTools.messageWorkspace) with workspace \"\(workspace)\""
        }
    }
}
