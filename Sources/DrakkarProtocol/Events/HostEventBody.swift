import DrakkarModel

/// What an event of a host's journal tells: the typed form of its `kind` and `payload`, by topic.
///
/// Each body knows its topic (``topic``); the cases told on several topics carry it, and the wire carries it beside
/// `kind` and `payload`. A kind this build does not know, or a payload it cannot read, is
/// ``unknown(_:kind:payload:)``: it keeps them as they came, so an event passes through unchanged.
package enum HostEventBody: Hashable, Sendable {
    /// `agents`: what a hook or the status line told, or a fact of a turn; `source` is the kind, the hook's route
    /// (`/hook`, `/statusline`) or `agent.turn`.
    case agentNotice(AgentNotice, source: String)
    /// `notices`: the host's journal of notices changed.
    case notice(NoticeChange)
    /// `notices`, key the notice's id, not in the journal of notices.
    case noticeShown(NoticeShown)
    /// `machine`, key ``AwakeStatus/eventKey``: what keeps the machine awake changed.
    case awake(AwakeStatus)
    /// `flows`: a client sent a copy of the flows of this version.
    case flowsSynced(version: String)
    /// `flows`, key the proposal's id: an agent asked for a change.
    case flowProposed(FlowProposal)
    /// `flows`: a client took proposals.
    case flowProposalsTaken(FlowProposalsTakeParams)
    /// `agentStarts`, key its pane: the host started an agent.
    case agentStarted(HostStartedAgent)
    /// `agentStarts`, key its pane: a client closed the pane of an agent the host started.
    case agentForgotten
    /// `agentStarts`, key its workspace: a setup waits for the user.
    case setupWaiting(HostSetupWait)
    /// `agentStarts`, key its workspace: a setup no longer waits: it was answered, or its workspace went.
    case setupSettled
    /// `agentStarts`, key its workspace: the host runs a setup or full setup itself.
    case setupRunning(HostRunningSetup)
    /// `agentStarts`, key its workspace: a setup the host ran ended.
    case setupEnded
    /// `agentStarts`, key the agent's pane, not in the topic's state: an agent asks to save its project's workspace
    /// settings.
    ///
    /// The client the save names makes it and answers with `agent.settingsSaved`; one that does not show the pane
    /// answers `nil` and the host asks the next.
    case settingsSave(AgentSettingsSave)
    /// `agentStarts`, key the apply's id, not in the topic's state.
    case windowApply(WindowApply)
    /// `pendingAsks`, key the ask's id.
    case askAppeared(PendingAsk)
    /// `pendingAsks`, key the ask's id: it was answered, or takes no answer any more; `nil` when the host does
    /// not know where.
    case askClosed(PendingAskEnd?)
    /// `workspaces`, key the workspace's path: a workspace of a project came, changed or went.
    case workspaceListed(WorkspaceListEvent.Kind, WorkspaceListEvent)
    /// `workspaces`, key the workspace's path: a Delete the host runs is about to remove the folders, or ended.
    case delete(DeleteNews)
    /// `workspaces`, key the purged batches: a purge the host's keeper of the trash started itself.
    case trashPurged(TrashPurge)
    /// `workspaces`, key the batch: a device brought back what a Delete had taken.
    case trashRestored(TrashRestored)
    /// What `key` names changed, on `backlog`, `reviewNotes`, `preferences`, `git`, the topics of automations and
    /// another kind of `workspaces`.
    ///
    /// `kind` is the method of the call that changed it, or the host's own word (``folderChanged(on:)``); `origin` is the
    /// connection of the client that made the change, when the event names it.
    case changed(EventTopic, kind: String, origin: String?)
    /// `connections`, key the connection: a call of it ended.
    case connectionCall(ConnectionCallNews)
    /// `connectionSignIns`, key the connection: where the machine stands with its sign-in.
    case connectionSignIn(ConnectionSignInState)
    /// `connectionBook`, key `""`: the connections changed through the engine.
    case connectionsChanged(ConnectionBookChange)
    /// `connectionBook`, key the connection: it was deleted, its Undo working for a while.
    case connectionDeleted(ConnectionDeletion)
    /// `connectionBook`, key the connection: the Undo of its deletion ended.
    case connectionDeleteEnded(ConnectionDeleteEnd)
    case devices(DevicesState)
    case servers([ServerOfMac])
    case terminalChanged(AgentTerminalState)
    case terminalClosed
    case limits([AgentLimits])
    /// `openTabs`: all of them, in place of those told before; `nil` once no window tells them.
    case openTabs(OpenTabs?)
    /// `openTabs`: a place among them, in place of the one of its address.
    case openPlace(OpenPlace)
    /// `setups`, key the workspace's id.
    case setup(SetupOfWorkspace)
    /// `setups`, key the workspace's id: there is nothing to tell of its setup any more, as once it was deleted.
    case setupGone
    /// A kind this build does not know, or a payload it cannot read, as it came.
    case unknown(EventTopic, kind: String, payload: JSONValue)

    /// A folder of the automations topic `topic` changed on the host's disk, whoever changed it.
    package static func folderChanged(on topic: EventTopic) -> Self {
        .changed(topic, kind: "changed", origin: nil)
    }

    /// Reads the event of `topic` the wire tells by `kind` and `payload`.
    package init(topic: EventTopic, kind: String, payload: JSONValue) {
        self = Self.read(topic: topic, kind: kind, payload: payload) ?? .unknown(topic, kind: kind, payload: payload)
    }

    /// The topic of the journal the event is in.
    package var topic: EventTopic {
        switch self {
        case .agentNotice: .agents
        case .notice, .noticeShown: .notices
        case .awake: .machine
        case .flowsSynced, .flowProposed, .flowProposalsTaken: .flows
        case .agentStarted, .agentForgotten, .setupWaiting, .setupSettled, .setupRunning, .setupEnded, .settingsSave,
            .windowApply:
            .agentStarts
        case .askAppeared, .askClosed: .pendingAsks
        case .workspaceListed, .delete, .trashPurged, .trashRestored: .workspaces
        case .changed(let topic, _, _), .unknown(let topic, _, _): topic
        case .connectionCall: .connections
        case .connectionSignIn: .connectionSignIns
        case .connectionsChanged, .connectionDeleted, .connectionDeleteEnded: .connectionBook
        case .devices: .devices
        case .servers: .servers
        case .terminalChanged, .terminalClosed: .terminals
        case .limits: .limits
        case .openTabs, .openPlace: .openTabs
        case .setup, .setupGone: .setups
        }
    }

    /// The event's kind on the wire.
    package var kind: String {
        switch self {
        case .agentNotice(_, let source): source
        case .notice(.posted): Kinds.posted
        case .notice(.dismissed): Kinds.dismissed
        case .noticeShown: Kinds.noticeShown
        case .awake: PowerCall.status.method
        case .flowsSynced: Kinds.synced
        case .flowProposed: Kinds.proposed
        case .flowProposalsTaken: Kinds.taken
        case .agentStarted: Kinds.started
        case .agentForgotten: Kinds.forgotten
        case .setupWaiting: Kinds.waiting
        case .setupSettled: Kinds.settled
        case .setupRunning: Kinds.setupRunning
        case .setupEnded: Kinds.setupEnded
        case .settingsSave: Kinds.settingsSave
        case .windowApply: Kinds.windowApply
        case .askAppeared: Kinds.appeared
        case .askClosed, .terminalClosed: Kinds.closed
        case .terminalChanged: Kinds.terminalChanged
        case .workspaceListed(let kind, _): kind.rawValue
        case .delete(.retiring): Kinds.deleteRetiring
        case .delete(.ended): Kinds.deleteEnded
        case .trashPurged: Kinds.trashPurged
        case .trashRestored: Kinds.trashRestored
        case .changed(_, let kind, _): kind
        case .connectionCall: Kinds.connectionCall
        case .connectionSignIn: Kinds.connectionSignIn
        case .connectionsChanged: Kinds.connectionsChanged
        case .connectionDeleted: Kinds.connectionDeleted
        case .connectionDeleteEnded: Kinds.connectionDeleteEnded
        case .devices, .servers, .limits, .openTabs: Kinds.state
        case .openPlace: Kinds.openPlace
        case .setup: Kinds.setup
        case .setupGone: Kinds.gone
        case .unknown(_, let kind, _): kind
        }
    }

    /// The event's payload on the wire.
    ///
    /// - Throws: `EncodingError` when the payload's value cannot be encoded.
    package func payload() throws -> JSONValue {
        if let value { return try JSONValue(encoding: value) }
        switch self {
        case .flowsSynced(let version): return .string(version)
        case .changed(_, _, let origin): return origin.map { .object(["origin": .string($0)]) } ?? .null
        case .unknown(_, _, let payload): return payload
        default: return .null
        }
    }

    /// The value the payload encodes, `nil` for a case whose payload is a plain string, an origin, as it came, or none.
    private var value: (any Encodable)? {
        switch self {
        case .agentNotice(let notice, _): notice
        case .notice(let change): change
        case .noticeShown(let shown): shown
        case .awake(let status): status
        case .flowProposed(let proposal): proposal
        case .flowProposalsTaken(let taken): taken
        case .agentStarted(let started): started
        case .setupWaiting(let wait): wait
        case .setupRunning(let running): running
        case .settingsSave(let save): save
        case .windowApply(let asked): asked
        case .askAppeared(let ask): ask
        case .askClosed(let end): end
        case .workspaceListed(_, let event): event
        case .delete(let news): news
        case .trashPurged(let purge): purge
        case .trashRestored(let restored): restored
        case .connectionCall(let news): news
        case .connectionSignIn(let state): state
        case .connectionsChanged(let change): change
        case .connectionDeleted(let deletion): deletion
        case .connectionDeleteEnded(let end): end
        case .devices(let state): state
        case .servers(let servers): servers
        case .terminalChanged(let state): state
        case .limits(let limits): limits
        case .openTabs(let tabs): tabs
        case .openPlace(let place): place
        case .setup(let setup): setup
        case .flowsSynced, .agentForgotten, .setupSettled, .setupEnded, .terminalClosed, .setupGone, .changed,
            .unknown:
            nil
        }
    }

    /// The topics whose events tell only that a call or the host changed what the key names.
    private static let changeTopics: Set<EventTopic> = [
        .backlog, .reviewNotes, .preferences, .git, .automations, .runs, .inbox, .automationRequests,
    ]

    private static func read(topic: EventTopic, kind: String, payload: JSONValue) -> Self? {
        switch (topic, kind) {
        case (.agents, _):
            return (try? payload.decode(AgentNotice.self)).map { .agentNotice($0, source: kind) }
        case (.notices, _):
            return notice(kind: kind, payload: payload)
        case (.machine, PowerCall.status.method):
            return (try? payload.decode(AwakeStatus.self)).map(Self.awake)
        case (.flows, _):
            return flows(kind: kind, payload: payload)
        case (.agentStarts, _):
            return agentStart(kind: kind, payload: payload)
        case (.pendingAsks, _):
            return pendingAsk(kind: kind, payload: payload)
        case (.connections, _), (.connectionSignIns, _), (.connectionBook, _):
            return connection(topic: topic, kind: kind, payload: payload)
        case (.workspaces, _):
            return workspaces(kind: kind, payload: payload)
        case _ where changeTopics.contains(topic):
            return change(topic, kind: kind, payload: payload)
        default:
            return state(of: topic, kind: kind, payload: payload)
        }
    }

    private static func state(of topic: EventTopic, kind: String, payload: JSONValue) -> Self? {
        switch (topic, kind) {
        case (.devices, Kinds.state): (try? payload.decode(DevicesState.self)).map(Self.devices)
        case (.servers, Kinds.state):
            (try? payload.decode([Lossy<ServerOfMac>].self)).map { .servers($0.compactMap(\.value)) }
        case (.terminals, Kinds.terminalChanged):
            (try? payload.decode(AgentTerminalState.self)).map(Self.terminalChanged)
        case (.terminals, Kinds.closed): .terminalClosed
        case (.limits, Kinds.state): .limits(AgentLimits.list(from: payload))
        case (.openTabs, _): openTabs(kind: kind, payload: payload)
        case (.setups, Kinds.setup): (try? payload.decode(SetupOfWorkspace.self)).map(Self.setup)
        case (.setups, Kinds.gone): .setupGone
        default: nil
        }
    }

    private static func notice(kind: String, payload: JSONValue) -> Self? {
        if kind == Kinds.noticeShown { return (try? payload.decode(NoticeShown.self)).map(Self.noticeShown) }
        return (try? payload.decode(NoticeChange.self)).map(Self.notice).flatMap { $0.kind == kind ? $0 : nil }
    }

    private static func openTabs(kind: String, payload: JSONValue) -> Self? {
        switch kind {
        case Kinds.state where payload == .null: .openTabs(nil)
        case Kinds.state: (try? payload.decode(OpenTabs.self)).map(Self.openTabs)
        case Kinds.openPlace: (try? payload.decode(OpenPlace.self)).map(Self.openPlace)
        default: nil
        }
    }

    private static func flows(kind: String, payload: JSONValue) -> Self? {
        switch kind {
        case Kinds.synced: payload.stringValue.map { .flowsSynced(version: $0) }
        case Kinds.proposed: (try? payload.decode(FlowProposal.self)).map(Self.flowProposed)
        case Kinds.taken: (try? payload.decode(FlowProposalsTakeParams.self)).map(Self.flowProposalsTaken)
        default: nil
        }
    }

    private static func agentStart(kind: String, payload: JSONValue) -> Self? {
        switch kind {
        case Kinds.started: (try? payload.decode(HostStartedAgent.self)).map(Self.agentStarted)
        case Kinds.forgotten: .agentForgotten
        case Kinds.waiting: (try? payload.decode(HostSetupWait.self)).map(Self.setupWaiting)
        case Kinds.settled: .setupSettled
        case Kinds.setupRunning: (try? payload.decode(HostRunningSetup.self)).map(Self.setupRunning)
        case Kinds.setupEnded: .setupEnded
        case Kinds.settingsSave: (try? payload.decode(AgentSettingsSave.self)).map(Self.settingsSave)
        case Kinds.windowApply: (try? payload.decode(WindowApply.self)).map(Self.windowApply)
        default: nil
        }
    }

    private static func pendingAsk(kind: String, payload: JSONValue) -> Self? {
        switch kind {
        case Kinds.appeared: (try? payload.decode(PendingAsk.self)).map(Self.askAppeared)
        case Kinds.closed: .askClosed(try? payload.decode(PendingAskEnd.self))
        default: nil
        }
    }

    private static func connection(topic: EventTopic, kind: String, payload: JSONValue) -> Self? {
        switch (topic, kind) {
        case (.connections, Kinds.connectionCall):
            (try? payload.decode(ConnectionCallNews.self)).map(Self.connectionCall)
        case (.connectionSignIns, Kinds.connectionSignIn):
            (try? payload.decode(ConnectionSignInState.self)).map(Self.connectionSignIn)
        case (.connectionBook, Kinds.connectionsChanged):
            (try? payload.decode(ConnectionBookChange.self)).map(Self.connectionsChanged)
        case (.connectionBook, Kinds.connectionDeleted):
            (try? payload.decode(ConnectionDeletion.self)).map(Self.connectionDeleted)
        case (.connectionBook, Kinds.connectionDeleteEnded):
            (try? payload.decode(ConnectionDeleteEnd.self)).map(Self.connectionDeleteEnded)
        default: nil
        }
    }

    private static func workspaces(kind: String, payload: JSONValue) -> Self? {
        if let listed = WorkspaceListEvent.Kind(rawValue: kind) {
            return (try? payload.decode(WorkspaceListEvent.self)).map { .workspaceListed(listed, $0) }
        }
        switch kind {
        case Kinds.deleteRetiring, Kinds.deleteEnded:
            return (try? payload.decode(DeleteNews.self)).map(Self.delete).flatMap { $0.kind == kind ? $0 : nil }
        case Kinds.trashPurged:
            return (try? payload.decode(TrashPurge.self)).map(Self.trashPurged)
        case Kinds.trashRestored:
            return (try? payload.decode(TrashRestored.self)).map(Self.trashRestored)
        default:
            return change(.workspaces, kind: kind, payload: payload)
        }
    }

    private static func change(_ topic: EventTopic, kind: String, payload: JSONValue) -> Self? {
        switch payload {
        case .null: .changed(topic, kind: kind, origin: nil)
        case .object: .changed(topic, kind: kind, origin: payload["origin"]?.stringValue)
        default: nil
        }
    }

    private enum Kinds {
        static let posted = "posted"
        static let dismissed = "dismissed"
        static let noticeShown = "shown"
        static let synced = "synced"
        static let proposed = "proposed"
        static let taken = "taken"
        static let started = "started"
        static let forgotten = "forgotten"
        static let waiting = "waiting"
        static let settled = "settled"
        static let setupRunning = "setupRunning"
        static let setupEnded = "setupEnded"
        static let settingsSave = "settingsSave"
        static let windowApply = "windowApply"
        static let appeared = "appeared"
        static let closed = "closed"
        static let terminalChanged = "changed"
        static let state = "state"
        static let openPlace = "place"
        static let setup = "setup"
        static let gone = "gone"
        static let deleteRetiring = "workspace.delete.retiring"
        static let deleteEnded = "workspace.delete.ended"
        static let trashPurged = "workspace.trash.purged"
        static let trashRestored = "workspace.trash.restored"
        static let connectionCall = "connection.call"
        static let connectionSignIn = "connection.signIn"
        static let connectionsChanged = "connection.changed"
        static let connectionDeleted = "connection.deleted"
        static let connectionDeleteEnded = "connection.delete.ended"
    }
}
