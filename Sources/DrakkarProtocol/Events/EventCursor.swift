import DrakkarModel

/// What a subscriber gets from a host's journal, in order.
package enum EventDelivery: Hashable, Sendable {
    /// The topics' state as of `head`: the subscriber replaces what it knew of them.
    case snapshot(hostId: HostID, head: UInt64, [TopicSnapshot])
    case event(HostEvent)
}

/// A client's place in one host's journal for one subscription.
///
/// It turns replays and live events into one ordered sequence without repeats: live events that
/// arrive while `events.subscribe` is in flight wait for its replay, and an event at or below the
/// last delivered `seq` is dropped. After a reconnect the subscription resumes from `since`.
package struct EventCursor: Sendable {
    package private(set) var hostId: HostID?
    /// The last `seq` delivered.
    package private(set) var lastSeq: UInt64?
    private var replayPending = false
    private var held: [HostEvent] = []

    package init() {}

    /// The `since` of the next `events.subscribe`.
    package var since: UInt64? { lastSeq }

    /// Records the host the connection reached; a different host than before starts from nothing.
    package mutating func connected(to host: HostID) {
        guard host != hostId else { return }
        hostId = host
        lastSeq = nil
        held = []
    }

    /// Holds live events back until the replay of the `events.subscribe` being sent arrives.
    package mutating func replayRequested() {
        replayPending = true
        held = []
    }

    /// Takes the replay and the live events held back while it was in flight.
    ///
    /// - Parameter result: The result of `events.subscribe`.
    /// - Returns: What to deliver, in order.
    package mutating func apply(_ result: EventsSubscribeResult) -> [EventDelivery] {
        connected(to: result.hostId)
        replayPending = false
        var deliveries: [EventDelivery] = []
        if let snapshots = result.snapshots {
            deliveries.append(.snapshot(hostId: result.hostId, head: result.head, snapshots))
            lastSeq = result.head
        }
        let events = (result.events + held).sorted { $0.seq < $1.seq }
        held = []
        for event in events where accept(event) {
            deliveries.append(.event(event))
        }
        lastSeq = max(lastSeq ?? 0, result.head)
        return deliveries
    }

    /// Takes a live event.
    ///
    /// - Parameter event: An event of the subscription's topics.
    /// - Returns: The event, or nothing while the replay is in flight, for a repeat, or for
    ///   another host's event.
    package mutating func receive(_ event: HostEvent) -> [EventDelivery] {
        guard event.hostId == hostId else { return [] }
        if replayPending {
            held.append(event)
            return []
        }
        return accept(event) ? [.event(event)] : []
    }

    private mutating func accept(_ event: HostEvent) -> Bool {
        guard event.hostId == hostId, event.seq > lastSeq ?? 0 else { return false }
        lastSeq = event.seq
        return true
    }
}
