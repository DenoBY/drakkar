#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What an agent's request changes, one thing at a time: a line of a flow, a connection, an automation, a project's
/// commands.
package protocol AgentRequestChange: Sendable, Hashable, Codable {
    associatedtype Subject: Sendable, Hashable

    var subject: Subject { get }
}

/// A change an agent made with Drakkar's tools, which waits for the user's answer.
///
/// The same rule everywhere: a request is kept apart from what works, so what it changes works as it was, and what it
/// adds does not work, until the user's Allow; Allow makes exactly the request that was shown; Decline forgets it.
package struct AgentRequest<Change: AgentRequestChange>: Sendable, Hashable, Codable, Identifiable {
    /// New with every change the agent makes, so an answer to one never counts for another.
    package var id: UUID
    package var author: AgentChangeAuthor
    package var change: Change

    package init(id: UUID = UUID(), by author: AgentChangeAuthor, _ change: Change) {
        self.id = id
        self.author = author
        self.change = change
    }
}

/// The requests of one kind that wait, at most one a subject: a later one takes the place of the one before it.
package struct AgentRequests<Change: AgentRequestChange>: Sendable, Hashable {
    package private(set) var bySubject: [Change.Subject: AgentRequest<Change>]

    package init(_ requests: [AgentRequest<Change>] = []) {
        bySubject = Dictionary(requests.map { ($0.change.subject, $0) }) { _, later in later }
    }

    package subscript(_ subject: Change.Subject) -> AgentRequest<Change>? { bySubject[subject] }

    package func holds(_ shown: AgentRequest<Change>) -> Bool { bySubject[shown.change.subject] == shown }

    package mutating func put(_ request: AgentRequest<Change>) {
        bySubject[request.change.subject] = request
    }

    package mutating func change(_ change: (AgentRequest<Change>) -> AgentRequest<Change>) {
        self = AgentRequests(bySubject.values.map(change))
    }

    package mutating func drop(where isGone: (AgentRequest<Change>) -> Bool) {
        bySubject = bySubject.filter { !isGone($0.value) }
    }
}

package enum AgentRequestVerb: String, Sendable, Hashable {
    case add
    case change
    case remove
    case turnOn = "turn on"
    case turnOff = "turn off"
}
