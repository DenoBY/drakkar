package enum WorkspaceMessageAnswer: Sendable, Hashable {
    case onItsWay
    case atTurnEnd
    /// Nothing wakes its reader now, such as one the user interrupted or one reopened since its last turn.
    case atNextTurn
    case noText
    case tooLong
    case ownWorkspace
    case notYours
    case gettingReady
    case noAgent
    case tooMany

    package var isError: Bool {
        switch self {
        case .onItsWay, .atTurnEnd, .atNextTurn: false
        case .noText, .tooLong, .ownWorkspace, .notYours, .gettingReady, .noAgent, .tooMany: true
        }
    }

    package func text(of name: String) -> String {
        let goOn = " Don't wait for an answer in this turn: it comes to you by itself."
        return switch self {
        case .onItsWay: "The agent of \(name) wakes with your message now." + goOn
        case .atTurnEnd: "The agent of \(name) is at work and gets your message once its turn ends." + goOn
        case .atNextTurn:
            "Nothing can wake the agent of \(name) now: it gets your message once the user continues it and that turn "
                + "ends. Tell the user when it can't wait."
        case .noText: "`text` is required: the message."
        case .tooLong: "The message is over \(WorkspaceMessage.maxText) characters. Send a shorter one."
        case .ownWorkspace:
            "\(name) is your own workspace. Name one you created, or the one of the agent that created yours."
        case .notYours:
            "You can message only the agents of workspaces this conversation created and the agent that created yours, "
                + "while it is open; \(name) is neither."
        case .gettingReady: "\(name) is still being set up and its agent has not started. Message it once it works."
        case .tooMany:
            "Too many messages wait for the agent of \(name) already; this one was not sent. Wait until its turn ends."
        case .noAgent: "No agent runs in \(name), so nobody would read the message. Ask the user to start one there."
        }
    }
}
