import DrakkarModel
import Foundation

/// An agent's request that waits for the user, whatever it changes: `claude wants to change a rule · Use tabs` with
/// Allow, Decline and Show.
package struct AgentRequestNotice: Sendable, Hashable, Identifiable {
    /// What the request changes, by the part of Drakkar that keeps it.
    package enum Subject: Sendable, Hashable {
        case flowLine(FlowLineRef)
        case workspaceCommands(project: URL)
        /// By the name it had as the agent asked.
        case connection(String)
        case automation(UUID)
    }

    /// The request's id: an answer on the notice counts only for it.
    package let id: UUID
    package let subject: Subject
    package let agent: AgentKind
    package let title: String
    /// `claude in drakkar · main`.
    package let place: String
    /// Whether the title says all that Allow makes, so the notice offers it; else Allow is where Show leads.
    package let isWhole: Bool
    /// The server of the agent; `nil` for one of this Mac.
    package let machine: String?
    /// A follow-up saying an answer could not be given; it offers only Show.
    package var isProblem = false

    package init(
        id: UUID,
        subject: Subject,
        agent: AgentKind,
        title: String,
        place: String,
        isWhole: Bool = false,
        machine: String? = nil
    ) {
        self.id = id
        self.subject = subject
        self.agent = agent
        self.title = title
        self.place = place
        self.isWhole = isWhole
        self.machine = machine
    }

    /// The follow-up of an answer `action` that failed on `error`.
    func problem(_ action: String, isStale: Bool, error: any Error) -> AgentRequestNotice {
        let reason = isStale ? "it changed since it was shown" : ErrorText.of(error)
        var notice = AgentRequestNotice(
            id: id,
            subject: subject,
            agent: agent,
            title: "Couldn’t \(action): \(reason)",
            place: place,
            machine: machine
        )
        notice.isProblem = true
        return notice
    }

    var words: NoticeWords {
        var words = NoticeWords(title, isProblem ? "look at it again" : isWhole ? nil : "waits for Allow")
        if !isProblem { words.author = place }
        return words
    }
}
