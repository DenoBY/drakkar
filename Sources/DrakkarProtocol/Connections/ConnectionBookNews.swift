import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The connections of the user's Mac changed through its engine, as the `connectionBook` topic tells it, key `""`: the
/// client reads them again and makes what goes by a connection's name follow `renames`.
package struct ConnectionBookChange: Codable, Hashable, Sendable {
    /// The new names the change gave, in order.
    package var renames: [ConnectionRename]
    /// The connection of the client whose call made the change, `nil` for an agent's: the client that made it knows.
    package var origin: String?
    package var asked: AgentRequestNews?

    package init(renames: [ConnectionRename] = [], origin: String? = nil, asked: AgentRequestNews? = nil) {
        self.renames = renames
        self.origin = origin
        self.asked = asked
    }
}

package struct AgentRequestNews: Codable, Hashable, Sendable {
    package var request: UUID
    package var agentID: String

    package init(request: UUID, agentID: String) {
        self.request = request
        self.agentID = agentID
    }
}

/// A connection deleted through the engine, its Undo working until `until`, as `connectionBook` tells it, key the
/// connection.
package struct ConnectionDeletion: Codable, Hashable, Sendable {
    /// When its Undo ends and its values go.
    package var until: Timestamp
    /// The agent that deleted it, `nil` for the user.
    package var by: AgentChangeAuthor?
    /// The connection of the client whose call deleted it, `nil` for an agent's.
    package var origin: String?

    package init(until: Timestamp, by: AgentChangeAuthor?, origin: String?) {
        self.until = until
        self.by = by
        self.origin = origin
    }
}

/// The Undo of a deleted connection ended, as `connectionBook` tells it, key the connection.
package struct ConnectionDeleteEnd: Codable, Hashable, Sendable {
    /// Whether the Undo put it back; otherwise its values went, its time over or its name taken again.
    package var undone: Bool

    package init(undone: Bool) {
        self.undone = undone
    }
}

/// The state of `connectionBook` for a client that missed its events.
package struct ConnectionBookSnapshot: Codable, Hashable, Sendable {
    /// One deleted connection whose Undo still works.
    package struct Deleting: Codable, Hashable, Sendable {
        package var name: String
        package var until: Timestamp

        package init(name: String, until: Timestamp) {
            self.name = name
            self.until = until
        }
    }

    /// The deleted connections whose Undo still works, by name.
    package var deleting: [Deleting]

    package init(deleting: [Deleting]) {
        self.deleting = deleting
    }
}
