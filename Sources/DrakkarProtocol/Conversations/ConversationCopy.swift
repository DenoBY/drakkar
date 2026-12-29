import DrakkarModel

package struct ConversationCopy: Hashable, Sendable {
    package private(set) var session: AgentSession?
    package private(set) var revision = 0
    /// The number of the first of ``items``; 0 once the client has the whole conversation.
    package private(set) var first = 0
    package private(set) var items: [ConversationItem] = []
    package private(set) var failure: String?

    package init() {}

    /// - Returns: False for a line that does not go on from the ones before: the client follows anew.
    package mutating func take(_ line: ConversationLine) -> Bool {
        switch line {
        case .start(let session, let revision, let from, let items):
            self = ConversationCopy()
            self.session = session
            self.revision = revision
            first = from
            self.items = items
        case .changed(let from, let changed):
            guard from >= first, from <= first + items.count else { return false }
            let start = from - first
            items.replaceSubrange(start..<min(start + changed.count, items.count), with: changed)
        case .earlier(let from, let earlier):
            guard from + earlier.count == first else { return false }
            first = from
            items = earlier + items
        case .failed(let reason):
            failure = reason
        }
        return true
    }
}
