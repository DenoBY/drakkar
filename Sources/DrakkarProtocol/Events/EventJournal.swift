import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The recent part of a host's event journal, which replays what a reconnecting client missed.
///
/// `seq` grows by one with every event of any topic. The journal keeps the last `capacity`
/// events; a client asking from before them gets a snapshot instead.
package struct EventJournal: Sendable {
    package let hostId: HostID
    /// The run of the host the journal belongs to, stamped on every event.
    package let runId: UUID?
    package let capacity: Int
    /// The `seq` of the last event, 0 before the first.
    package private(set) var head: UInt64
    private var retained: [HostEvent] = []
    private var first = 0

    /// Creates a journal that goes on after `head`, the last `seq` a previous run of the host gave.
    package init(hostId: HostID, runId: UUID? = nil, capacity: Int, head: UInt64 = 0) {
        precondition(capacity > 0, "a journal keeps at least one event")
        self.hostId = hostId
        self.runId = runId
        self.capacity = capacity
        self.head = head
    }

    /// Events still kept, oldest first.
    package var events: ArraySlice<HostEvent> { retained[first...] }

    /// Adds an event with the next `seq`.
    ///
    /// - Parameters:
    ///   - topic: The topic.
    ///   - key: What the event is about within the topic.
    ///   - kind: What happened.
    ///   - payload: The event's data.
    ///   - at: When it happened.
    /// - Returns: The event as clients get it.
    @discardableResult
    package mutating func append(
        topic: EventTopic,
        key: String,
        kind: String,
        payload: JSONValue,
        at: Timestamp
    ) -> HostEvent {
        head += 1
        let event = HostEvent(
            hostId: hostId,
            seq: head,
            topic: topic,
            key: key,
            kind: kind,
            payload: payload,
            at: at,
            runId: runId
        )
        retained.append(event)
        if retained.count - first > capacity {
            first += 1
            // Drop the dead prefix in one go once it is as long as the live part.
            if first >= capacity {
                retained.removeFirst(first)
                first = 0
            }
        }
        return event
    }

    /// The events of `topics` after `since`.
    ///
    /// - Parameters:
    ///   - since: The last `seq` the client has; `nil` for a client that has nothing yet.
    ///   - topics: The topics the client asks for.
    /// - Returns: The tail, or `snapshotNeeded` when the client has nothing, its `seq` is from
    ///   before the oldest kept event, or it is past `head` (the journal was not kept across a restart).
    package func replay(since: UInt64?, topics: Set<EventTopic>) -> JournalReplay {
        guard let since, since <= head else { return .snapshotNeeded }
        let oldest = retained.indices.contains(first) ? retained[first].seq : head + 1
        guard since + 1 >= oldest else { return .snapshotNeeded }
        let start = first + Int(since + 1 - oldest)
        return .tail(retained[start...].filter { topics.contains($0.topic) })
    }
}

/// What the journal can replay to a client.
package enum JournalReplay: Hashable, Sendable {
    /// Every event of the topics the client missed, oldest first.
    case tail([HostEvent])
    /// The journal no longer has what the client missed: it needs the topics' current state.
    case snapshotNeeded
}
