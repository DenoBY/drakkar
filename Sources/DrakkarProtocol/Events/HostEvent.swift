import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A topic of the host's event journal; a topic this build does not know still decodes.
package struct EventTopic: RawRepresentable, Codable, Hashable, Sendable {
    package let rawValue: String

    package init(rawValue: String) {
        self.rawValue = rawValue
    }

    package static let workspaces = EventTopic(rawValue: "workspaces")
    /// Agent statuses.
    package static let agents = EventTopic(rawValue: "agents")
    package static let backlog = EventTopic(rawValue: "backlog")
    /// Review's notes and drafts of a project's copies.
    package static let reviewNotes = EventTopic(rawValue: "reviewNotes")
    /// What Drakkar keeps about each project.
    package static let preferences = EventTopic(rawValue: "preferences")
    package static let inbox = EventTopic(rawValue: "inbox")
    package static let notices = EventTopic(rawValue: "notices")
    package static let automations = EventTopic(rawValue: "automations")
    package static let runs = EventTopic(rawValue: "runs")
    /// The requests left for the scheduler and the window of automations: a task to start, an item to show.
    package static let automationRequests = EventTopic(rawValue: "automationRequests")
    /// Repository status.
    package static let git = EventTopic(rawValue: "git")
    /// Machine health, the Claude login, disk space.
    package static let machine = EventTopic(rawValue: "machine")
    /// How the last call of each connection on the machine went (``ConnectionCallNews``).
    package static let connections = EventTopic(rawValue: "connections")
    /// Where the machine stands with its own sign-ins to the MCP servers of connections (``ConnectionSignInState``).
    package static let connectionSignIns = EventTopic(rawValue: "connectionSignIns")
    /// The connections of the user's Mac changed through its engine, and the deleted ones whose Undo works
    /// (``ConnectionBookSnapshot``).
    package static let connectionBook = EventTopic(rawValue: "connectionBook")
    /// The host's copy of the Mac's flows and the changes its agents ask for (``FlowsTopicSnapshot``).
    package static let flows = EventTopic(rawValue: "flows")
    /// The agents a host started itself in the workspaces its agents created, and the setups that wait before it does;
    /// its state is `{"started": [HostStartedAgent], "waiting": [HostSetupWait], "running": [HostRunningSetup]}`.
    package static let agentStarts = EventTopic(rawValue: "agentStarts")
    /// What the machine's agents wait for an answer to, away from their terminals too; its state is a list of
    /// ``PendingAsk``, each as ``PendingAsk/listed(within:)``.
    package static let pendingAsks = EventTopic(rawValue: "pendingAsks")
    /// The devices paired with the user's Mac (``DevicesState``), for its window alone.
    package static let devices = EventTopic(rawValue: "devices")
    /// The servers of the user's Mac, for its devices: a list of ``ServerOfMac``; `null` on a server.
    package static let servers = EventTopic(rawValue: "servers")
    package static let terminals = EventTopic(rawValue: "terminals")
    package static let limits = EventTopic(rawValue: "limits")
    /// The tabs of agents the Mac's window has open on the machine (``OpenTabs``); `null` while no window tells them.
    package static let openTabs = EventTopic(rawValue: "openTabs")
    /// How the setups of workspaces go and end; its state is a list of ``SetupOfWorkspace``.
    package static let setups = EventTopic(rawValue: "setups")
}

/// One entry of a host's event journal.
package struct HostEvent: Codable, Hashable, Sendable {
    package var hostId: HostID
    /// The entry's place in the host's journal: one sequence for all topics, so a gap in the
    /// numbers a client sees is other topics, not a loss.
    package var seq: UInt64
    package var topic: EventTopic
    /// What the event is about within its topic, such as a workspace id.
    package var key: String
    private var kind: String
    private var payload: JSONValue
    package var at: Timestamp
    /// The run of the host whose journal the event is in: `seq` counts within one run.
    package var runId: UUID

    /// Creates the event that tells `body`, in the body's topic.
    ///
    /// - Throws: `EncodingError` when the body's payload cannot be encoded.
    package init(
        hostId: HostID,
        seq: UInt64,
        key: String,
        body: HostEventBody,
        at: Timestamp,
        runId: UUID
    ) throws {
        self.hostId = hostId
        self.seq = seq
        topic = body.topic
        self.key = key
        kind = body.kind
        payload = try body.payload()
        self.at = at
        self.runId = runId
    }

    /// What happened, in the terms of the topic; an event the wire carries is kept as it came.
    package var body: HostEventBody {
        HostEventBody(topic: topic, kind: kind, payload: payload)
    }
}

/// The params of `events.subscribe`.
package struct EventsSubscribeParams: Codable, Hashable, Sendable {
    package var topics: Set<EventTopic>
    /// The last `seq` the client has of these topics, `nil` for none.
    package var since: UInt64?

    package init(topics: Set<EventTopic>, since: UInt64?) {
        self.topics = topics
        self.since = since
    }
}

/// The result of `events.subscribe`: the replay; live events follow with `seq` above `head`.
package struct EventsSubscribeResult: Codable, Hashable, Sendable {
    package var hostId: HostID
    /// The journal's last `seq` when the replay was taken.
    package var head: UInt64
    /// The topics' state as of `head`, when the journal no longer had everything after `since`:
    /// the client replaces what it knew of these topics.
    package var snapshots: [TopicSnapshot]?
    /// The topics' events after `since`, up to `head`.
    package var events: [HostEvent]
    /// The run of the host the replay is from.
    package var runId: UUID

    package init(
        hostId: HostID,
        head: UInt64,
        snapshots: [TopicSnapshot]?,
        events: [HostEvent],
        runId: UUID
    ) {
        self.hostId = hostId
        self.head = head
        self.snapshots = snapshots
        self.events = events
        self.runId = runId
    }
}

/// The state of one topic at a point of the journal.
package struct TopicSnapshot: Codable, Hashable, Sendable {
    package var topic: EventTopic
    package var payload: JSONValue

    package init(topic: EventTopic, payload: JSONValue) {
        self.topic = topic
        self.payload = payload
    }
}

/// The params of `events.unsubscribe`.
package struct EventsUnsubscribeParams: Codable, Hashable, Sendable {
    package var topics: Set<EventTopic>

    package init(topics: Set<EventTopic>) {
        self.topics = topics
    }
}
