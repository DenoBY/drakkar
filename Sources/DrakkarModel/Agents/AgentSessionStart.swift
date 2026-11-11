/// The session an agent's start runs, as a client asks a host to start it: every start names its session, so the pane
/// knows it from the start.
package enum AgentSessionStart: Codable, Hashable, Sendable {
    /// A new session with the id the client chose.
    case new(sessionID: String)
    /// A new session that starts with `prompt` already sent.
    case request(sessionID: String, prompt: String)
    /// The session `sessionID`, continued under the same id.
    case resume(sessionID: String)
    /// A copy of `sessionID` under the new id `newSessionID`; the original stays as it was.
    case fork(sessionID: String, newSessionID: String)

    /// The session the agent runs once started: the new one of a fork.
    package var runningSession: String {
        switch self {
        case .new(let id), .request(let id, _), .resume(let id): id
        case .fork(_, let newID): newID
        }
    }

    /// The prompt the start sends, `nil` for none.
    package var prompt: String? {
        if case .request(_, let prompt) = self { return prompt }
        return nil
    }
}

extension ClaudeCommandLine {
    /// The options of `claude` that start the session of `start`, without its prompt.
    package static func sessionArguments(for start: AgentSessionStart) -> [String] {
        switch start {
        case .new(let id), .request(let id, _):
            ["--session-id", id]
        case .resume(let id):
            ["--resume", id]
        case .fork(let id, let newID):
            // Claude Code accepts --session-id next to --resume only together with --fork-session.
            ["--resume", id, "--fork-session", "--session-id", newID]
        }
    }
}
