import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a host tells the user of its agents' events: an agent done, failed, at the limit or waiting for the user is
/// kept as a notice, and the agent at work again takes its notice back.
///
/// Each agent has at most one notice standing: a later one replaces it. A subagent's events tell nothing: its agent's
/// do.
enum AgentNotices {
    /// What an event does to the notices.
    struct Outcome: Equatable {
        /// The notices to post, in order.
        var posted: [HostNotice] = []
        /// The subjects whose notice goes.
        var dismissed: [String] = []
    }

    /// The error class of a `StopFailure` whose agent is not signed in: the machine's trouble, not the agent's.
    static let loginError = "authentication_failed"

    /// What `event` does to the notices.
    static func outcome(of event: AgentEvent, at now: Date) -> Outcome {
        guard event.subagentID == nil else { return Outcome() }
        let subject = HostNotice.subject(ofAgent: event.paneID ?? event.sessionID)
        let login = HostNotice.subject(of: .claudeLogin)
        func notice(_ kind: HostNotice.Kind, body: String?, ask: AgentAsk.Draft? = nil) -> HostNotice {
            HostNotice(
                at: Timestamp(now),
                kind: kind,
                subject: subject,
                agent: event.agent,
                agentID: event.paneID,
                sessionID: event.sessionID,
                folder: event.cwd?.path(percentEncoded: false),
                body: body,
                ask: ask
            )
        }
        switch event.kind {
        case .promptSubmitted, .working, .helperLaunched:
            // The user answered, here or on another client, or the agent woke: what it was told of is over.
            return Outcome(dismissed: [subject])
        case .needsUser(_, let ask):
            return Outcome(posted: [notice(.needsYou, body: nil, ask: ask)])
        case .turnEnded(let message, let work):
            // The agent still waits for its background work: it is told of once that ends too.
            if let work, !work.agentsInFlight.isEmpty || !work.tasks.isEmpty || work.wakeExpected {
                return Outcome(dismissed: [subject])
            }
            return Outcome(posted: [notice(.done, body: message)], dismissed: [login])
        case .turnFailed(let error, let details, let message, _):
            var outcome = Outcome(posted: [notice(.failed, body: details ?? error ?? message)])
            if error == loginError {
                let trouble = HostNotice(
                    at: Timestamp(now),
                    kind: .machine,
                    subject: login,
                    agent: event.agent,
                    trouble: .claudeLogin
                )
                outcome.posted.append(trouble)
            }
            return outcome
        case .limitReached(let message, _):
            return Outcome(posted: [notice(.limit, body: message)])
        case .sessionStarted, .sessionEnded, .subagentStarted, .subagentEnded:
            return Outcome()
        }
    }
}
