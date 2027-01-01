#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How an agent starts in a pane, as Drakkar asks for it.
///
/// A new conversation's id is `nil` until its agent gives one (``givingID(_:)``); an agent that picks ids itself tells
/// its own with the first event. There is no "continue the latest session" start: an agent would pick a session by
/// itself, possibly one that is live in another pane; `AgentSession.latestResumable` picks one instead.
package enum AgentStart: Codable, Hashable, Sendable {
    case new(sessionID: String? = nil)
    case request(sessionID: String? = nil, prompt: String)
    case resume(sessionID: String)
    /// A copy of `sessionID`; the original stays as it was.
    case fork(sessionID: String, newSessionID: String? = nil)

    /// The session the agent runs once started, the new one of a fork; `nil` while only the agent knows it.
    package var runningSession: String? {
        switch self {
        case .new(let id), .request(let id, _): id
        case .resume(let id): id
        case .fork(_, let newID): newID
        }
    }

    /// Every session id the start names, the one it continues and the one it makes.
    package var sessionIDs: [String] {
        switch self {
        case .new(let id), .request(let id, _): [id].compactMap(\.self)
        case .resume(let id): [id]
        case .fork(let id, let newID): [id, newID].compactMap(\.self)
        }
    }

    /// An id read from a file an agent can write may be an option of its program.
    package var namesOnlyUUIDs: Bool { sessionIDs.allSatisfy { UUID(uuidString: $0) != nil } }

    package var earlierSession: String? {
        switch self {
        case .new, .request: nil
        case .resume(let id), .fork(let id, _): id
        }
    }

    package var prompt: String? {
        if case .request(_, let prompt) = self { return prompt }
        return nil
    }

    package var goesOnConversation: Bool {
        switch self {
        case .resume, .fork: true
        case .new, .request: false
        }
    }

    package func givingID(_ newID: @autoclosure () -> String?) -> AgentStart {
        switch self {
        case .new(nil): .new(sessionID: newID())
        case .request(nil, let prompt): .request(sessionID: newID(), prompt: prompt)
        case .fork(let id, nil): .fork(sessionID: id, newSessionID: newID())
        case .new, .request, .resume, .fork: self
        }
    }
}
