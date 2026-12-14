import DrakkarModel

/// What an event of a host's journal tells: the typed form of its `kind` and `payload`, by topic.
///
/// A kind this build does not know, or a payload it cannot read, is ``unknown(kind:payload:)``: it keeps them as they
/// came, so an event passes through unchanged.
package enum HostEventBody: Hashable, Sendable {
    /// `agents`: what a hook or the status line told, or a fact of a turn; `source` is the kind, the hook's route
    /// (`/hook`, `/statusline`) or `agent.turn`.
    case agentNotice(AgentNotice, source: String)
    /// `notices`: the host's journal of notices changed.
    case notice(NoticeChange)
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
    /// `workspaces`, key the workspace's path: a workspace of a project came, changed or went.
    case workspaceListed(WorkspaceListEvent.Kind, WorkspaceListEvent)
    /// `workspaces`, key the workspace's path: a Delete the host runs is about to remove the folders, or ended.
    case delete(DeleteNews)
    /// `workspaces`, key the purged batches: a purge the host's keeper of the trash started itself.
    case trashPurged(TrashPurge)
    /// What `key` names changed, on `backlog`, `reviewNotes`, `preferences`, `git`, the topics of automations and
    /// another kind of `workspaces`.
    ///
    /// `kind` is the method of the call that changed it, or the host's own word (``folderChanged``); `origin` is the
    /// connection of the client that made the change, when the event names it.
    case changed(kind: String, origin: String?)
    /// `connections`, key the connection: a call of it ended.
    case connectionCall(ConnectionCallNews)
    /// `connectionSignIns`, key the connection: where the machine stands with its sign-in.
    case connectionSignIn(ConnectionSignInState)
    /// A kind this build does not know, or a payload it cannot read, as it came.
    case unknown(kind: String, payload: JSONValue)

    /// A folder of an automations topic changed on the host's disk, whoever changed it.
    package static let folderChanged = HostEventBody.changed(kind: "changed", origin: nil)

    /// Reads the event of `topic` the wire tells by `kind` and `payload`.
    package init(topic: EventTopic, kind: String, payload: JSONValue) {
        self = Self.read(topic: topic, kind: kind, payload: payload) ?? .unknown(kind: kind, payload: payload)
    }

    /// The event's kind on the wire.
    package var kind: String {
        switch self {
        case .agentNotice(_, let source): source
        case .notice(.posted): Kinds.posted
        case .notice(.dismissed): Kinds.dismissed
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
        case .workspaceListed(let kind, _): kind.rawValue
        case .delete(.retiring): Kinds.deleteRetiring
        case .delete(.ended): Kinds.deleteEnded
        case .trashPurged: Kinds.trashPurged
        case .changed(let kind, _): kind
        case .connectionCall: Kinds.connectionCall
        case .connectionSignIn: Kinds.connectionSignIn
        case .unknown(let kind, _): kind
        }
    }

    /// The event's payload on the wire.
    ///
    /// - Throws: `EncodingError` when the payload's value cannot be encoded.
    package func payload() throws -> JSONValue {
        switch self {
        case .agentNotice(let notice, _): try JSONValue(encoding: notice)
        case .notice(let change): try JSONValue(encoding: change)
        case .awake(let status): try JSONValue(encoding: status)
        case .flowsSynced(let version): .string(version)
        case .flowProposed(let proposal): try JSONValue(encoding: proposal)
        case .flowProposalsTaken(let taken): try JSONValue(encoding: taken)
        case .agentStarted(let started): try JSONValue(encoding: started)
        case .setupWaiting(let wait): try JSONValue(encoding: wait)
        case .setupRunning(let running): try JSONValue(encoding: running)
        case .settingsSave(let save): try JSONValue(encoding: save)
        case .agentForgotten, .setupSettled, .setupEnded: .null
        case .workspaceListed(_, let event): try JSONValue(encoding: event)
        case .delete(let news): try JSONValue(encoding: news)
        case .trashPurged(let purge): try JSONValue(encoding: purge)
        case .changed(_, let origin): origin.map { .object(["origin": .string($0)]) } ?? .null
        case .connectionCall(let news): try JSONValue(encoding: news)
        case .connectionSignIn(let state): try JSONValue(encoding: state)
        case .unknown(_, let payload): payload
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
            return (try? payload.decode(NoticeChange.self)).map(Self.notice).flatMap { $0.kind == kind ? $0 : nil }
        case (.machine, PowerCall.status.method):
            return (try? payload.decode(AwakeStatus.self)).map(Self.awake)
        case (.flows, _):
            return flows(kind: kind, payload: payload)
        case (.agentStarts, _):
            return agentStart(kind: kind, payload: payload)
        case (.connections, Kinds.connectionCall):
            return (try? payload.decode(ConnectionCallNews.self)).map(Self.connectionCall)
        case (.connectionSignIns, Kinds.connectionSignIn):
            return (try? payload.decode(ConnectionSignInState.self)).map(Self.connectionSignIn)
        case (.workspaces, _):
            return workspaces(kind: kind, payload: payload)
        case _ where changeTopics.contains(topic):
            return change(kind: kind, payload: payload)
        default:
            return nil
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
        default:
            return change(kind: kind, payload: payload)
        }
    }

    private static func change(kind: String, payload: JSONValue) -> Self? {
        switch payload {
        case .null: .changed(kind: kind, origin: nil)
        case .object: .changed(kind: kind, origin: payload["origin"]?.stringValue)
        default: nil
        }
    }

    private enum Kinds {
        static let posted = "posted"
        static let dismissed = "dismissed"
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
        static let deleteRetiring = "workspace.delete.retiring"
        static let deleteEnded = "workspace.delete.ended"
        static let trashPurged = "workspace.trash.purged"
        static let connectionCall = "connection.call"
        static let connectionSignIn = "connection.signIn"
    }
}
