import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `ask.*` group: questions to an agent about the code of a copy on the host's machine, and the
/// conversations they make, kept by the host.
///
/// The method is `ask.<name>`; its params are the call itself.
package enum AskCall: Codable, Hashable, Sendable {
    /// Asks `question` in the copy: a live stream of ``AskLine``s until it ends, the connection drops, or `stop`
    /// with `id`.
    case question(AskQuestion, id: UUID)
    /// Stops the question `id`, and answers once its program is gone, after a stop that came first too: its session
    /// may be resumed then. A program that outlives its kill fails the stop with `HostError.internal`.
    case stop(id: UUID)
    /// The conversations of `project`, on a stream: they can outgrow an RPC frame.
    case conversations(project: String)
    /// Keeps `conversation` among those of `project`, in place of the one of its session.
    case save(project: String, conversation: AskConversation)
    /// Drops the conversation of `sessionID` from those of `project`.
    case delete(project: String, sessionID: String)

    /// The method's name.
    package var method: String {
        switch self {
        case .question: "ask.question"
        case .stop: "ask.stop"
        case .conversations: "ask.conversations"
        case .save: "ask.save"
        case .delete: "ask.delete"
        }
    }

    /// True for a call that changes what the host keeps: it carries a `requestKey`.
    package var changesState: Bool {
        switch self {
        case .save, .delete: true
        case .question, .stop, .conversations: false
        }
    }
}

/// A line of `ask.question`.
package enum AskLine: Codable, Hashable, Sendable {
    /// The agent named its session.
    case started(sessionID: String)
    /// A piece of the answer, before its message is whole.
    case textDelta(String)
    /// A whole message of the answer: it takes the place of every ``textDelta(_:)`` since the message before it.
    case text(String)
    /// The agent reads files until the next ``textDelta(_:)`` or ``text(_:)``. A host of an earlier version names the
    /// file, and a client of one shows the name after `Reading`.
    case reading(String)
    /// The answer is complete; the stream ends after it.
    case finished
    /// The question failed: why, in words for the person, and what the agent's program printed besides its answer.
    /// The stream ends after it.
    case failed(reason: String, output: String)
    /// The agent's program is not on the host's machine; the stream ends after it.
    case programNotFound(reason: String)

    package static let readingFiles = AskLine.reading("files…")

    /// The agent reads no file now: an empty piece, which adds nothing to the answer of a client that knows no such
    /// line; a case of its own would end the answer there.
    package static let notReading = AskLine.textDelta("")
}
