package enum InboxResumeRefusal: UserFacingError, Hashable, Sendable {
    case noSession
    case answerOnItsWay
    case stillRunning(automation: String)
    case automationGone(String)
    case waitsForAllow(automation: String)
    case unusableID
    case noAdapter(agent: String)

    package var sentence: String {
        switch self {
        case .automationGone(let name): "\(name) is gone."
        case .waitsForAllow(let name): "\(name) changed and waits for Allow, so its agent can't go on."
        case .unusableID: "This session can't be continued."
        case .noAdapter(let agent): "\(agent) can't go on in a terminal."
        case .noSession: "This run left no session to go on with."
        case .answerOnItsWay: "Your answer is on its way to the agent, so it can't go on in a terminal."
        case .stillRunning(let name): "\(name) is still running, so its agent can't go on in a terminal yet."
        }
    }
}

package struct InboxResumeFacts: Hashable, Sendable {
    /// `nil` while a run that just began has not told its session yet.
    package var session: String?
    package var isInUse: Bool
    package var hasWaitingAnswer: Bool

    package init(session: String?, isInUse: Bool, hasWaitingAnswer: Bool) {
        self.session = session
        self.isInUse = isInUse
        self.hasWaitingAnswer = hasWaitingAnswer
    }

    package var hasSession: Bool {
        session != nil || isInUse
    }

    package func freeSession(of automation: String) throws(InboxResumeRefusal) -> String {
        guard hasSession else { throw .noSession }
        if hasWaitingAnswer { throw .answerOnItsWay }
        guard !isInUse, let session else { throw .stillRunning(automation: automation) }
        return session
    }
}
