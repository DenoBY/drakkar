import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package enum DeviceRights {
    package static let calls = Set(
        connection + agents + terminals + data + conversations + changed + automations
    )

    package static let changes: Set<String> = [
        RPCMethod.agentAnswerAsk.name, RPCMethod.agentReturnAsk.name, RPCMethod.agentSay.name,
        RPCMethod.agentBegin.name, RPCMethod.agentFileUpload.name, RPCMethod.agentInterrupt.name,
        RPCMethod.agentClose.name, RPCMethod.agentQueueSend.name,
        RPCMethod.terminalSignal.name,
        RPCMethod.terminalPasteUpload.name,
        BacklogCall.change(project: "", changes: BacklogChanges(tasks: [], nextNumber: 0)).method,
        ReviewNotesCall.change(project: "", changes: ReviewNotesChanges(from: [:], to: [:])).method,
        InboxCall.delete(id: anyID).method, InboxCall.restore(id: anyID, trashed: "").method,
        InboxCall.archive(id: anyID, isArchived: true).method, InboxCall.markSeen(id: anyID).method,
        InboxCall.takePoint(id: anyID, point: 0, by: .agent(at: .agent(""))).method,
        InboxCall.freePoint(id: anyID, point: 0, backlogTask: 0).method,
        NoticesCall.dismiss(ids: []).method, AutomationCall.request(.stopAll).method,
        ConversationsCall.rename(.agent(""), title: "").method,
        ProjectsCall.deleteWorkspace(.agent(""), agreed: WorkspaceDeleteAgreement(key: "")).method,
        ProjectsCall.undoDelete(id: anyID).method, ProjectsCall.renameWorkspace(.agent(""), name: "").method,
        ProjectsCall.actOnSetup(.agent(""), .stop).method,
        RPCMethod.pushSettings.name,
    ]

    package static let topics: Set<EventTopic> = [
        .workspaces, .agents, .pendingAsks, .inbox, .notices, .automations, .runs, .backlog, .reviewNotes, .git,
        .machine, .servers, .terminals, .limits, .openTabs, .setups,
    ]

    /// The most bytes of a request that did not fit a frame: all a device writes is text the user typed or pasted.
    package static let largestRequest = 1 << 20

    /// The app of a device lists every project of a machine at once as it connects, a call each.
    package static let mostWork = 128

    package static let mostTerminals = 4
    package static let mostFilesOnTheirWay = 2
    package static let mostFirstFiles = 20

    /// A device shows one conversation; the others are of screens it has not let go yet.
    package static let mostConversations = 4

    package static let mostChangeReads = 4
    package static let mostBeginnings = 8
    package static let mostOpenBeginnings = 32
    package static let mostMessages = 16

    /// Linux takes no argument of a program past 128 KiB, and an agent gets its first prompt as one.
    package static let longestText = 100_000
    package static let longestName = 1000
    /// Far below what a backlog holds: the numbers after it still go to the user's own tasks.
    package static let highestTaskNumber = 1_000_000_000

    package static let mostKeptChanges = 2 * mostWork
    /// More than the relay lets through in one burst: only a device that floods the host gets here.
    package static let mostUnreadMessages = 2048
    /// Of the answers a device has not taken yet: an answer may have megabytes, and it may ask for ``mostWork``.
    package static let mostUnreadBytes = 64 << 20

    package static let uploadPatience: Duration = .seconds(30)

    private static let connection = [
        RPCMethod.initialize.name, RPCMethod.eventsSubscribe.name, RPCMethod.eventsUnsubscribe.name,
        RPCMethod.pushSettings.name,
    ]

    private static let agents = [
        RPCMethod.agentPendingAsk.name, RPCMethod.agentAnswerAsk.name, RPCMethod.agentReturnAsk.name,
        RPCMethod.agentBegin.name, RPCMethod.agentFileUpload.name, RPCMethod.agentFileRead.name,
        RPCMethod.agentSay.name,
        RPCMethod.agentInterrupt.name, RPCMethod.agentClose.name,
        RPCMethod.agentModels.name, RPCMethod.agentQueueSend.name,
        AgentSetupCall.authStatus.method,
    ]

    private static let terminals = [
        RPCMethod.terminalList.name, RPCMethod.terminalAttach.name, RPCMethod.terminalDetach.name,
        RPCMethod.terminalControlTake.name, RPCMethod.terminalResize.name, RPCMethod.terminalSnapshot.name,
        RPCMethod.terminalSignal.name, RPCMethod.terminalPasteUpload.name,
    ]

    private static let data = [
        WorkspaceCall.list(project: URL(filePath: "/")).method,
        PlaceCall.list.method,
        ProjectsCall.list.method,
        ProjectsCall.workspaces(project: ProjectID()).method,
        ProjectsCall.agentWorktrees(under: .agent("")).method,
        ProjectsCall.deleteFacts(.agent("")).method,
        ProjectsCall.deleteWorkspace(.agent(""), agreed: WorkspaceDeleteAgreement(key: "")).method,
        ProjectsCall.undoDelete(id: anyID).method,
        ProjectsCall.renameWorkspace(.agent(""), name: "").method,
        ProjectsCall.actOnSetup(.agent(""), .stop).method,
        BacklogCall.load(project: "").method,
        BacklogCall.change(project: "", changes: BacklogChanges(tasks: [], nextNumber: 0)).method,
        ReviewNotesCall.load(project: "").method,
        ReviewNotesCall.change(project: "", changes: ReviewNotesChanges(from: [:], to: [:])).method,
        InboxCall.list.method,
        InboxCall.get(id: anyID).method,
        InboxCall.delete(id: anyID).method,
        InboxCall.restore(id: anyID, trashed: "").method,
        InboxCall.archive(id: anyID, isArchived: true).method,
        InboxCall.markSeen(id: anyID).method,
        InboxCall.rows(list: .inbox, after: nil).method,
        InboxCall.takePoint(id: anyID, point: 0, by: .agent(at: .agent(""))).method,
        InboxCall.freePoint(id: anyID, point: 0, backlogTask: 0).method,
        NoticesCall.list(after: nil).method,
        NoticesCall.dismiss(ids: []).method,
        PowerCall.status.method,
    ]

    private static let conversations = [
        ConversationsCall.list(.running), .follow(.agent(""), id: anyID), .earlier(id: anyID),
        .item(id: anyID, revision: 0, number: 0), .stop(id: anyID), .rename(.agent(""), title: ""),
    ].map(\.method)

    private static let changed = [
        ChangesCall.summary(address: .agent("")), .list(address: .agent("")), .diff(address: .agent(""), path: ""),
        .content(address: .agent(""), path: ""),
    ].map(\.method)

    private static let automations = [
        AutomationCall.list, .read(slug: "", path: ""), .runs(id: anyID), .running, .find(run: anyID),
        .output(run: anyRun), .result(run: anyRun), .follow(run: anyRun, id: anyID), .stopFollowing(id: anyID),
        .request(.stopAll),
    ].map(\.method)

    private static let anyID = UUID()
    private static let anyRun = AutomationRun(id: anyID, automationID: anyID, status: .done, startedAt: .distantPast)

    package static func mayAsk(_ action: AutomationRequest.Action) -> Bool {
        switch action {
        case .runNow, .stop, .stopAll, .answer: true
        case .startTask, .showItem, .adoptSchedule: false
        }
    }

    package static func changed(_ event: HostEvent, telling body: HostEventBody) -> HostEvent? {
        guard case .agentNotice(.event(var agentEvent), let source) = body, agentEvent.workFolders != nil else {
            return nil
        }
        agentEvent.workFolders = nil
        let told = HostEventBody.agentNotice(.event(agentEvent), source: source)
        return try? HostEvent(
            hostId: event.hostId,
            seq: event.seq,
            key: event.key,
            body: told,
            at: event.at,
            runId: event.runId
        )
    }

    package static func mayHear(_ body: HostEventBody) -> Bool {
        switch body {
        case .agentNotice, .notice, .awake, .askAppeared, .askClosed, .workspaceListed, .changed, .servers,
            .terminalChanged, .terminalClosed, .limits, .openTabs, .openPlace, .setup, .setupGone:
            true
        // They carry the teardown's command, environment and output.
        case .delete, .trashPurged, .trashRestored: false
        case .flowsSynced, .flowProposed, .flowProposalsTaken, .agentStarted, .agentForgotten, .setupWaiting,
            .setupSettled, .setupRunning, .setupEnded, .settingsSave, .windowApply, .connectionCall, .connectionSignIn,
            .connectionsChanged, .connectionDeleted, .connectionDeleteEnded, .devices, .noticeShown,
            .unknown:
            false
        }
    }
}

extension HostError.RefusalReason {
    package static let tooMuchAtOnce = HostError.RefusalReason(rawValue: "tooMuchAtOnce")
    package static let noRoom = HostError.RefusalReason(rawValue: "noRoom")
    package static let uploadStalled = HostError.RefusalReason(rawValue: "uploadStalled")
}
