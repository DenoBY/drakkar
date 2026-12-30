import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a host tells the user of its agents: an agent whose turn went to done, failed, the usage limit or a question
/// for the user is kept as a notice, and the agent at work again takes its notice back.
///
/// The rules are the window's: a notice goes with a change of the agent's status as its dot shows it, so each status
/// is told once, whatever events or facts brought it. Each agent has at most one notice standing: a later one replaces
/// it. A subagent's events tell through its agent's turn, as its question makes the agent need the user.
enum AgentNotices {
    /// What a change of the turn, or an event, does to the notices.
    struct Outcome: Equatable {
        /// The notices to post, in order.
        var posted: [HostNotice] = []
        /// The subjects whose notice goes.
        var dismissed: [String] = []
    }

    /// What the change of a turn tells.
    enum Told: Equatable {
        /// A notice of this kind.
        case notice(HostNotice.Kind)
        /// The agent is at work again, or its question is over with its turn: its notice goes.
        case noticeOver
        /// Nothing.
        case nothing
    }

    /// What an agent's turn carries from one change to the next for its notices, besides the turn itself.
    struct Marks: Equatable {
        /// The reports of its workspaces woke the agent: its answer is no news, each workspace told of its own end.
        var wokenByReports = false
    }

    /// What the agent's turn going from `before` to `after` tells, as the window tells its pane's: a question, a turn
    /// done, failed or at the agent's own usage limit, the answer to the user's prompt whatever still holds the agent
    /// (``UserAnswer``), or the agent back at work.
    ///
    /// - Parameters:
    ///   - before: The status the agent showed before the change.
    ///   - after: The turn after it; its news are taken, as the window takes its pane's.
    ///   - marks: What the turn carries; a turn's end takes them.
    /// - Returns: What the change tells.
    static func told(from before: AgentStatus, to after: inout AgentTurn, marks: inout Marks) -> Told {
        let status = after.displayStatus
        let news = after.takeNews()
        let own = after.ownStatus
        let turnEnded = own == .done || own == .error || own.isLimit
        let answeredReports = marks.wokenByReports && turnEnded
        if answeredReports { marks.wokenByReports = false }
        // The user's prompt to an agent at work ends the standing of its answer with no change of its status.
        if status == .working { return after.answerMayBeUnseen ? .nothing : .noticeOver }
        guard before != status || news.answersUser else { return .nothing }
        if status == .needsYou { return .notice(.needsYou) }
        if status == .done, before.isBusy, !answeredReports, !news.repeatsAnswer { return .notice(.done) }
        if status == .error { return .notice(.failed) }
        if status.isLimit, news.reachedOwnLimit { return .notice(.limit) }
        if news.answersUser { return .notice(.done) }
        return before == .needsYou ? .noticeOver : .nothing
    }

    /// The notices of `told` for the agent in the pane `agent.id`.
    ///
    /// - Parameters:
    ///   - told: What the change of its turn told.
    ///   - agent: The pane and the agent in it.
    ///   - turn: Its turn after the change.
    ///   - event: The event that changed it, which gives the words; `nil` for a fact the engine found.
    ///   - now: The time of the notice.
    /// - Returns: The notice to post, or the subject whose notice goes.
    static func outcome(
        of told: Told,
        agent: (id: String, kind: AgentKind),
        turn: AgentTurn,
        event: AgentEvent?,
        at now: Date
    ) -> Outcome {
        let subject = HostNotice.subject(ofAgent: agent.id)
        switch told {
        case .nothing: return Outcome()
        case .noticeOver: return Outcome(dismissed: [subject])
        case .notice(let noticeKind):
            let notice = HostNotice(
                at: Timestamp(now),
                kind: noticeKind,
                subject: subject,
                agent: agent.kind,
                agentID: agent.id,
                sessionID: turn.sessionID ?? event?.sessionID,
                folder: event?.cwd?.path(percentEncoded: false),
                body: event.flatMap(words(of:)) ?? turn.statusDetail,
                ask: noticeKind == .needsYou ? event.map(ask(of:)) ?? startAsk(of: turn) : nil
            )
            return Outcome(posted: [notice])
        }
    }

    /// What an agent's event alone does to the notices of its machine: a turn failed for the login is the machine's
    /// trouble, and a turn done ends it.
    static func machineOutcome(of event: AgentEvent, at now: Date) -> Outcome {
        guard event.subagentID == nil else { return Outcome() }
        let login = HostNotice.subject(ofSignInOf: event.agent)
        switch event.kind {
        case .turnEnded(_, let work):
            // The agent still waits for its background work: its turn is not over.
            if let work, work.holds { return Outcome() }
            return Outcome(dismissed: [login])
        case .turnFailed(_, _, _, _, let signedOut) where signedOut == true:
            // Not signed in: the machine's trouble, not the agent's.
            let trouble = HostNotice(
                at: Timestamp(now),
                kind: .machine,
                subject: login,
                agent: event.agent,
                trouble: .agentLogin
            )
            return Outcome(posted: [trouble])
        default:
            return Outcome()
        }
    }

    /// What the agent said, or the detail of its failure.
    private static func words(of event: AgentEvent) -> String? {
        let told: String? =
            switch event.kind {
            case .turnEnded(let message, _): message
            case .turnFailed(let error, let details, let message, _, _): details ?? error ?? message
            case .limitReached(let message, _): message
            default: nil
            }
        return told.map(PlainMarkdown.text).flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func startAsk(of turn: AgentTurn) -> AgentAsk.Draft? {
        turn.startQuestion.map { AgentAsk.Draft(verb: .answer, subject: .text($0)) }
    }

    private static func ask(of event: AgentEvent) -> AgentAsk.Draft? {
        if case .needsUser(_, let ask) = event.kind { ask } else { nil }
    }
}
