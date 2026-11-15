import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a subscriber gets from a host's journal, in order.
package enum EventDelivery: Hashable, Sendable {
    /// The topics' state as of `position`: the subscriber replaces what it knew of them.
    case snapshot(EventPosition, [TopicSnapshot])
    case event(HostEvent)

    /// Where in the host's journal the subscriber is once it took this delivery.
    package var position: EventPosition {
        switch self {
        case .snapshot(let position, _): position
        case .event(let event): EventPosition(hostId: event.hostId, runId: event.runId, seq: event.seq)
        }
    }
}

/// One delivery of a subscription, with the handshake of the connection whose answer to `events.subscribe` it came
/// under.
package struct SubscribedDelivery: Hashable, Sendable {
    package var delivery: EventDelivery
    /// The host's clock in that handshake.
    package var handshake: Timestamp

    package init(delivery: EventDelivery, handshake: Timestamp) {
        self.delivery = delivery
        self.handshake = handshake
    }
}

/// A place in one host's journal: the last `seq` a subscriber took, in the host's run that gave it.
package struct EventPosition: Hashable, Sendable {
    package var hostId: HostID
    /// `nil` when the run is not known: the position counts in whichever run the connection reaches.
    package var runId: UUID?
    package var seq: UInt64

    package init(hostId: HostID, runId: UUID? = nil, seq: UInt64) {
        self.hostId = hostId
        self.runId = runId
        self.seq = seq
    }
}

/// A subscriber fell so far behind its subscription that the client ended it rather than drop an
/// event; subscribing again after `position` resumes where it stopped.
package struct SubscriptionLagged: Error, Hashable, Sendable {
    /// The last delivery the subscriber took, `nil` when it took none.
    package var position: EventPosition?
}

/// A client's place in one host's journal for one subscription.
///
/// It turns replays and live events into one ordered sequence without repeats: live events that
/// arrive while `events.subscribe` is in flight wait for its replay, and an event at or below the
/// last delivered `seq` is dropped. After a reconnect the subscription resumes from `since`; a restarted
/// host counts `seq` anew, so a new run starts from nothing, as another host does.
package struct EventCursor: Sendable {
    package private(set) var hostId: HostID?
    /// The run of the host the cursor counts in.
    package private(set) var runId: UUID?
    /// The last `seq` delivered.
    package private(set) var lastSeq: UInt64?
    private var replayPending = false
    private var held: [HostEvent] = []

    /// Starts at the beginning, or right after `position` of an earlier subscription.
    package init(after position: EventPosition? = nil) {
        hostId = position?.hostId
        runId = position?.runId
        lastSeq = position?.seq
    }

    /// The `since` of the next `events.subscribe`.
    package var since: UInt64? { lastSeq }

    /// Records the host and its run the connection reached; a different host or run than before starts
    /// from nothing: the tail of another run's journal would skip what changed in between.
    ///
    /// - Parameters:
    ///   - host: The host.
    ///   - run: Its run, `nil` when unknown.
    package mutating func connected(to host: HostID, run: UUID?) {
        let same = host == hostId && Self.same(run, runId)
        hostId = host
        runId = run ?? (same ? runId : nil)
        guard !same else { return }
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
        connected(to: result.hostId, run: result.runId)
        replayPending = false
        var deliveries: [EventDelivery] = []
        if let snapshots = result.snapshots {
            let position = EventPosition(hostId: result.hostId, runId: runId, seq: result.head)
            deliveries.append(.snapshot(position, snapshots))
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
    ///   another host's or run's event.
    package mutating func receive(_ event: HostEvent) -> [EventDelivery] {
        guard event.hostId == hostId, Self.same(event.runId, runId) else { return [] }
        if replayPending {
            held.append(event)
            return []
        }
        return accept(event) ? [.event(event)] : []
    }

    /// Whether two runs may be the same: an unknown one may be any.
    private static func same(_ one: UUID?, _ other: UUID?) -> Bool {
        one == nil || other == nil || one == other
    }

    private mutating func accept(_ event: HostEvent) -> Bool {
        guard event.hostId == hostId, Self.same(event.runId, runId), event.seq > lastSeq ?? 0 else { return false }
        lastSeq = event.seq
        return true
    }
}
