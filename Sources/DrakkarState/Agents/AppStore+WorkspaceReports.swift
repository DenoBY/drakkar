import DrakkarCore
import DrakkarServices
import Foundation

/// The last report of a workspace an agent created, kept in memory until its next one.
struct WorkspaceReportEntry {
    var report: WorkspaceReport
    let workspace: WorkspaceModel
    /// When its work ended or paused.
    let date: Date
    var delivery = Delivery.pending

    /// Whether the agent that created the workspace got the report.
    enum Delivery: Equatable {
        case pending
        /// On its way to the agent's end of turn in the answer `id`; pending again if it never goes out.
        case sending(id: UUID)
        /// Woken with it, told at the start of a session, or shown it by `workspace_status` or `list_workspaces`.
        case delivered
    }

    /// True once the agent that created the workspace got it.
    var delivered: Bool { delivery == .delivered }
}

/// A workspace an agent created whose work goes on.
struct BusyChild {
    /// When its work began.
    let since: Date
    /// The end of its agent's last turn that was reported while its background work went on.
    var reported: Date?
    /// True once its agent worked in it, past its start: going idle without a turn then means the user
    /// interrupted it.
    var worked = false

    /// The end of a turn in `agents` not reported yet: the latest, `nil` when there is none.
    func newTurnEnd(of agents: [PaneModel]) -> TurnEnd? {
        let ends = agents.compactMap(\.lastTurnEnd).filter { end in
            end.date >= since && reported.map { end.date > $0 } ?? true
        }
        return ends.max { $0.date < $1.date }
    }
}

/// The end of turn of an agent waiting for reports of the workspaces it created.
struct ReportWait {
    let id: UUID
    let continuation: CheckedContinuation<WorkspaceReportAnswer?, Never>
}

extension AppStore {
    /// Makes the report of each child whose work just ended, then answers the waits that it decides.
    ///
    /// Its work ended when it held its agent, or would if that agent's pane were open, and holds no more; a
    /// child that waits for the user still holds. A child whose agent ended its turn but waits for its
    /// background work reports that turn and still holds: the work wakes its agent, and the agent waits for
    /// the report of the next turn. Only its first such pause in one work wakes the agent.
    ///
    /// - Parameters:
    ///   - children: Every child an agent created.
    ///   - holds: Each agent's children by its pane's id, as just counted.
    /// - Returns: The keys of the children whose agent just ended its work in failure, an exit included.
    @discardableResult
    func takeReports(of children: [WorkspaceHolds.ChildState], holds: [UUID: WorkspaceHolds.Agent]) -> Set<String> {
        var present: Set<String> = []
        var failed: Set<String> = []
        for child in children {
            present.insert(child.key)
            if child.isBusy {
                var busy = busyChildren[child.key] ?? BusyChild(since: Date())
                if child.agents.contains(where: { !$0.isStarting && $0.ownDisplayStatus.isBusy }) { busy.worked = true }
                let paused = busy.reported != nil
                if let workspace = child.workspace, let report = interimReport(of: child, busy: &busy) {
                    var entry = WorkspaceReportEntry(report: report, workspace: workspace, date: Date())
                    // One pause of this work wakes its agent: the next ones, such as each result of its background
                    // work handed back, only update its `result`. One not given yet, or on its way, goes out with
                    // the latest text, and is pending again if it never does.
                    if paused, let delivery = workspaceReports[child.key]?.delivery { entry.delivery = delivery }
                    workspaceReports[child.key] = entry
                }
                busyChildren[child.key] = busy
                continue
            }
            guard let busy = busyChildren.removeValue(forKey: child.key), let workspace = child.workspace else {
                continue
            }
            guard let report = report(of: child, busy: busy) else {
                // Its agent went idle without a turn: its end of turn may still come, after the registry said idle.
                if !child.agents.isEmpty { busyChildren[child.key] = busy }
                continue
            }
            workspaceReports[child.key] = WorkspaceReportEntry(report: report, workspace: workspace, date: Date())
            if report.outcome == .error, !child.agents.isEmpty { failed.insert(child.key) }
        }
        busyChildren = busyChildren.filter { present.contains($0.key) }
        workspaceReports = keptReports(present: present)
        serveReportWaits(holds: holds)
        return failed
    }

    /// The reports of the children in `present`, and those not given yet of children gone since, such as one
    /// that merged itself and was deleted: under a key of their own, which a new workspace in the same
    /// folder does not take.
    private func keptReports(present: Set<String>) -> [String: WorkspaceReportEntry] {
        var kept: [String: WorkspaceReportEntry] = [:]
        for (key, entry) in workspaceReports {
            if present.contains(key) {
                kept[key] = entry
            } else if !entry.delivered {
                kept[key.hasPrefix(Self.goneKeyPrefix) ? key : Self.goneKeyPrefix + UUID().uuidString] = entry
            }
        }
        return kept
    }

    /// The start of the key of a report whose workspace is gone.
    private static let goneKeyPrefix = "gone:"

    /// The report of `child`, still busy, whose agent ended a turn not reported yet and waits for its
    /// background work, which then counts as reported; `nil` otherwise.
    private func interimReport(of child: WorkspaceHolds.ChildState, busy: inout BusyChild) -> WorkspaceReport? {
        let statuses = child.agents.map(\.ownDisplayStatus)
        // Waiting for nothing listed, its agent is woken within a moment: no pause to report.
        guard !child.isPreparing, statuses.contains(where: { $0.isWaiting && $0 != .waiting(agents: 0) }),
            statuses.allSatisfy({ $0.isWaiting || !$0.isBusy }), let end = busy.newTurnEnd(of: child.agents)
        else { return nil }
        busy.reported = end.date
        return WorkspaceReport(workspace: child.name, outcome: .waiting, text: end.message)
    }

    /// The report of `child`, whose work `busy` just ended; `nil` when its agent went idle without ending a
    /// turn or working, such as a restored one.
    private func report(of child: WorkspaceHolds.ChildState, busy: BusyChild) -> WorkspaceReport? {
        if child.setupFailed, let path = child.workspace?.path,
            case .failed(let failure) = child.project.setupStatus(at: path)
        {
            return WorkspaceReport(
                workspace: child.name,
                outcome: .setupFailed,
                text: AgentWorkspaceBroker.lastLines(of: failure.output)
            )
        }
        // Its tabs were closed with their agent stopped.
        guard !child.agents.isEmpty else {
            return WorkspaceReport(workspace: child.name, outcome: .error, text: Self.stoppedNote)
        }
        // The end of this work only, not reported yet: an agent that quit without ending its turn has an older one.
        let end = busy.newTurnEnd(of: child.agents)
        // An exit during the work ends it unfinished, though code 0 shows an idle dot.
        let failed = child.failed || child.agents.contains { $0.ownDisplayStatus.isFailure || $0.exit != nil }
        // Esc: idle mid-work with no turn's end. Continued, it holds its agent again and reports anew.
        if end == nil, !failed, busy.worked, child.agents.allSatisfy({ $0.ownDisplayStatus == .idle }) {
            return WorkspaceReport(workspace: child.name, outcome: .interrupted, text: nil)
        }
        // A paused child promised another report: its work ended without a turn, such as when its shell serves.
        guard end != nil || failed || busy.reported != nil else { return nil }
        let text = [end?.message, end?.failure.map { "Error: \($0)" }].compactMap(\.self).joined(separator: "\n\n")
        // The usage limit is no failure: continued once it starts over, the work goes on.
        if !failed, let limit = UsageLimit.latest(child.agents.compactMap { UsageLimit(of: $0) }) {
            return WorkspaceReport(workspace: child.name, outcome: .limit, text: text, resetsAt: limit.resetsAt)
        }
        return WorkspaceReport(workspace: child.name, outcome: failed ? .error : .done, text: text)
    }

    /// The report of a child whose agent was stopped before it finished.
    static let stoppedNote = "Its agent was stopped before it finished."

    /// Waits for reports of the workspaces the agent in the pane `agentID` created, for its end of turn.
    ///
    /// Answers at once with the reports not given to it yet, or with nothing when it has no workspace; else
    /// once a report is in, its last workspace is gone, its next turn starts or its pane closes, up to the
    /// hook's time limit. A workspace that holds it no more stays awaited: the user may continue it. A new
    /// wait of the same agent ends the one before with nothing, so they never pile up.
    ///
    /// - Returns: The answer that wakes the agent; `nil` for none.
    func waitForReports(ofAgent agentID: String) async -> WorkspaceReportAnswer? {
        guard let pane = place(ofAgent: agentID)?.pane, pane.kind.isAgent else { return nil }
        endReportWait(of: pane.id)
        if let answer = answerReports(for: pane) { return answer }
        // A workspace the user continues later holds the agent again: its report still wakes it.
        guard WorkspaceHolds.read(in: projects).agents[pane.id] != nil else {
            pane.reportWakeOpen = false
            return nil
        }
        let paneID = pane.id
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                reportWaits[paneID] = ReportWait(id: id, continuation: continuation)
                pane.reportWakeOpen = true
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.endReportWait(of: paneID, id: id) }
        }
    }

    /// True while the end of turn of the agent in `pane` waits for reports of the workspaces it created.
    package func waitsForReports(_ pane: PaneModel) -> Bool {
        reportWaits[pane.id] != nil
    }

    /// Ends the wait of the agent in the pane `paneID` with nothing; with `id`, only that wait.
    func endReportWait(of paneID: UUID, id: UUID? = nil) {
        guard let wait = reportWaits[paneID], id == nil || wait.id == id else { return }
        reportWaits[paneID] = nil
        if let pane = openAgents.first(where: { $0.id == paneID }) {
            // Its workspaces still hold it, as when the hook's time is up: it waits until they let it go, and
            // that release ends its turn.
            if pane.holdingWorkspaces > 0 { pane.reportWakeLapsed = true }
            pane.reportWakeOpen = false
        }
        wait.continuation.resume(returning: nil)
    }

    /// Answers each wait whose agent has reports, and ends those whose agent has no workspace left or whose
    /// pane is gone.
    private func serveReportWaits(holds: [UUID: WorkspaceHolds.Agent]) {
        guard !reportWaits.isEmpty else { return }
        let agents = openAgents
        for (paneID, wait) in reportWaits {
            guard let pane = agents.first(where: { $0.id == paneID }) else {
                endReportWait(of: paneID)
                continue
            }
            if let answer = answerReports(for: pane, among: agents) {
                reportWaits[paneID] = nil
                wait.continuation.resume(returning: answer)
            } else if holds[paneID] == nil {
                endReportWait(of: paneID)
            }
        }
    }

    /// Finds the reports still pending for the agent in `pane`, of the workspaces it created.
    ///
    /// - Parameters:
    ///   - pane: The agent.
    ///   - session: The session `pane` starts on, which its model may not show yet.
    ///   - agents: The open agent panes, when the caller has them.
    ///   - waking: True for the reports that wake the agent at its end of turn: a usage limit's waits for the
    ///     user's next prompt to it, as the woken agent would run into the same limit of the account.
    /// - Returns: Their keys, oldest first.
    private func pendingReports(
        for pane: PaneModel,
        startingOn session: String? = nil,
        among agents: [PaneModel]?,
        waking: Bool = false
    ) -> [String] {
        let agents = agents ?? openAgents
        let starting = session.map { (pane: pane, session: $0) }
        return workspaceReports.filter { _, entry in
            entry.delivery == .pending
                && (!waking || entry.report.outcome != .limit || pane.userPromptedAt.map { $0 > entry.date } == true)
                && WorkspaceHolds.pane(of: entry.workspace.requester, among: agents, starting: starting) === pane
        }.sorted { $0.value.date < $1.value.date }.map(\.key)
    }

    /// Takes the reports still pending for the agent in `pane`; they count as given at once.
    ///
    /// - Returns: The text for the agent, `nil` when there are none.
    func takeReports(for pane: PaneModel, startingOn session: String? = nil) -> String? {
        let keys = pendingReports(for: pane, startingOn: session, among: nil)
        for key in keys { workspaceReports[key]?.delivery = .delivered }
        return WorkspaceReport.message(keys.compactMap { workspaceReports[$0]?.report })
    }

    /// Hands the reports still pending for the agent in `pane` to its end of turn, which wakes it with them.
    ///
    /// They count as given once the answer is written (``settleReports(_:sent:of:)``). Until the wake turns the
    /// agent working, its workspaces' release does not make it done (``PaneModel/awaitedReportWake``).
    ///
    /// - Returns: The answer, `nil` when there are none.
    private func answerReports(for pane: PaneModel, among agents: [PaneModel]? = nil) -> WorkspaceReportAnswer? {
        let keys = pendingReports(for: pane, among: agents, waking: true)
        guard let text = WorkspaceReport.message(keys.compactMap { workspaceReports[$0]?.report }) else { return nil }
        let id = UUID()
        for key in keys { workspaceReports[key]?.delivery = .sending(id: id) }
        pane.awaitedReportWake = id
        // The answer ends the wait: the wake, or the next end of turn, opens another.
        pane.reportWakeOpen = false
        let paneID = pane.id
        return WorkspaceReportAnswer(text: text) { [weak self] sent in
            Task { @MainActor in self?.settleReports(id, sent: sent, of: paneID) }
        }
    }

    /// Settles the answer `id` to the agent in the pane `paneID`: its reports are given once it went out,
    /// and pending again when it did not, for the agent's next end of turn or session start.
    ///
    /// The agent sent its reports waits for the wake for its ``wakeGrace(of:)``; one it never got, or a wake that
    /// does not come, leaves it to its workspaces' release.
    func settleReports(_ id: UUID, sent: Bool, of paneID: UUID) {
        for (key, entry) in workspaceReports where entry.delivery == .sending(id: id) {
            workspaceReports[key]?.delivery = sent ? .delivered : .pending
        }
        guard sent else {
            endAwaitedWake(id, of: paneID)
            return
        }
        let kind = openAgents.first { $0.id == paneID }?.kind ?? .defaultAgent
        let grace = wakeGrace(of: kind)
        Task { [weak self] in
            try? await Task.sleep(for: grace)
            self?.endAwaitedWake(id, of: paneID)
        }
    }

    /// Stops waiting for the wake `id` of the agent in the pane `paneID`, unless a later answer replaced it.
    private func endAwaitedWake(_ id: UUID, of paneID: UUID) {
        guard let pane = openAgents.first(where: { $0.id == paneID }), pane.awaitedReportWake == id else { return }
        pane.reportWakeLapsed = true
        pane.awaitedReportWake = nil
    }

    /// The last report of `workspace` in `project`, `nil` before its work first ended or paused; shown to `caller`,
    /// it counts as given when `caller` is the agent that created the workspace.
    func readReport(of workspace: WorkspaceModel, in project: ProjectStore, by caller: PaneModel) -> WorkspaceReport? {
        let key = WorkspaceHolds.key(root: PathKey.normalized(project.project.root), folder: workspace.folderName)
        guard let entry = workspaceReports[key], entry.workspace === workspace else { return nil }
        if entry.delivery == .pending, WorkspaceHolds.pane(of: workspace.requester, among: openAgents) === caller {
            workspaceReports[key]?.delivery = .delivered
        }
        return entry.report
    }

    /// The report text for a session starting in `pane` on `session` for `reason`: the reports it missed
    /// while it was not waiting, such as after a crash, a `/clear` or a compaction; `nil` for none.
    func missedReports(for pane: PaneModel, session: String, reason: SessionStartReason?) -> String? {
        guard let reason, [.resume, .clear, .compact].contains(reason) else { return nil }
        return takeReports(for: pane, startingOn: session)
    }

    /// The agent panes of all open projects that are not retired.
    private var openAgents: [PaneModel] {
        projects.flatMap(\.tabs).flatMap(\.orderedPanes).filter { $0.kind.isAgent && $0.retirement == nil }
    }
}
