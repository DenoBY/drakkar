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
        case .start(let start):
            self = ConversationCopy()
            session = start.session
            revision = start.revision
            first = start.from
            items = start.items
        case .changed(let change):
            guard change.from >= first, change.from <= first + items.count, change.count >= first else { return false }
            let start = change.from - first
            items.replaceSubrange(start..<min(start + change.items.count, items.count), with: change.items)
            guard first + items.count >= change.count else { return false }
            items.removeLast(first + items.count - change.count)
            revision = change.revision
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
