import DrakkarCore
import DrakkarServices
import Foundation

/// What the hooks told about subagents and sessions this run.
///
/// A copy the `worktree-create` hook made may be removed only when its subagent cannot work in it
/// any more. The hook runs before `SubagentStart` reaches Drakkar, so a copy whose subagent Drakkar
/// has not heard of counts as working while the session that asked for it is alive, until a later
/// end of that session's turn shows it never started: a declined `Agent` call leaves a copy whose
/// subagent never starts.
///
/// A subagent's copy is named after its agent (`agent-<id>`); a workflow agent's (`wf_<run>-<n>`) is
/// not, so the first `SubagentStart` whose `cwd` is such a folder names its agent. Later ones there
/// are that agent's own subagents.
///
/// A `claude -w` or EnterWorktree copy has no subagent: its own session works in it. `/clear` and
/// `/resume` end that session but not the `claude` in the copy, so such an end does not count; the
/// sessions one pane ran end together when its `claude` really ends.
struct SubagentActivity: Equatable {
    /// Subagents that started or reported and have not stopped, by `agent_id`.
    private(set) var running: Set<String> = []
    /// Subagents that stopped, by `agent_id`.
    private(set) var stopped: Set<String> = []
    /// Subagents that got a copy but had not started when the turn that asked for them ended, by
    /// `agent_id`.
    private(set) var unstarted: Set<String> = []
    /// Subagents whose `Agent` call returned at once (`async_launched`), by `agent_id`: queued in the
    /// background, they may start any time later.
    private(set) var launched: Set<String> = []
    /// Sessions whose `claude` ended and have not started again.
    private(set) var endedSessions: Set<String> = []
    /// Sessions each pane's `claude` ran since it started, by the pane's agent id: `/clear` and
    /// `/resume` move it to a new session in the same process.
    private(set) var paneSessions: [String: Set<String>] = [:]
    /// Copies already there when their project opened, by normalized path: no `claude` of this run
    /// made them, so an unheard-of session there is over.
    private(set) var earlierCopies: Set<String> = []
    /// Workflow agents by the normalized path of the copy they started in.
    private(set) var workflowAgents: [String: String] = [:]
    /// The `claude` that runs each running subagent, by `agent_id`; dropped when that `claude` ends.
    private(set) var runners: [String: SubagentRunner] = [:]

    /// Takes what one hook event says.
    mutating func record(_ event: HookEvent) {
        switch event.name {
        case .subagentStart:
            if let id = event.subagentID {
                running.insert(id)
                stopped.remove(id)
                unstarted.remove(id)
                runners[id] = SubagentRunner(session: event.sessionID, pane: event.agentID)
                claimWorkflowCopy(at: event.cwd, for: id)
            }
        case .subagentStop:
            if let id = event.subagentID { stop(id) }
        case .sessionStart, .sessionEnd:
            recordSession(event)
        case .postToolUse where event.toolAgentID != nil:
            recordAgentCall(event)
        case .stop where event.subagentID == nil, .userPromptSubmit where event.subagentID == nil:
            // The main agent's turn is over, or Esc ended it and a new one starts: no subagent it waited
            // on still runs.
            runners = runners.filter { $0.value.inBackground || $0.value.session != event.sessionID }
        default:
            noteActivity(event)
        }
    }

    /// Takes an event a subagent fired as a sign that it runs.
    private mutating func noteActivity(_ event: HookEvent) {
        // A late event of a stopped subagent must not bring it back.
        guard let id = event.subagentID, !stopped.contains(id) else { return }
        running.insert(id)
        unstarted.remove(id)
        if runners[id] == nil { runners[id] = SubagentRunner(session: event.sessionID, pane: event.agentID) }
    }

    /// Takes the `PostToolUse` of an `Agent` call.
    private mutating func recordAgentCall(_ event: HookEvent) {
        guard let id = event.toolAgentID else { return }
        if event.toolStatus == "completed" {
            // The call returned its subagent's answer: the subagent is done, even when its
            // `SubagentStop` got lost.
            stop(id)
            return
        }
        noteActivity(event)
        // The call returned at once: its subagent goes on while the pane waits for a prompt.
        if event.toolStatus == "async_launched" {
            launched.insert(id)
            runners[id]?.inBackground = true
        }
    }

    private mutating func stop(_ id: String) {
        running.remove(id)
        stopped.insert(id)
        unstarted.remove(id)
        runners[id] = nil
    }

    /// Returns the subagent of the copy with `marker` when the main agent's turn that `event` ends
    /// shows it never started: the call was declined, so it never will.
    ///
    /// Only a Stop that lists the session's background subagents tells: a foreground subagent starts
    /// and stops within its turn, and a queued or running background one is in the list or launched.
    /// When unsure the copy is kept: removing it under a subagent about to start loses its folder. A
    /// workflow agent's copy names no agent and is left to its session.
    func unstartedAgent(of marker: DrakkarWorktreeMarker, endingTurn event: HookEvent) -> String? {
        guard event.name == .stop || event.name == .stopFailure, event.subagentID == nil,
            let inFlight = event.backgroundAgents, marker.sessionID == event.sessionID,
            let id = SubagentCopy.agentID(name: marker.agentName), !inFlight.contains(id), !launched.contains(id),
            !running.contains(id), !stopped.contains(id)
        else { return nil }
        return id
    }

    /// Notes subagents whose copies the turn that asked for them left without starting them.
    mutating func noteUnstarted(_ ids: some Sequence<String>) {
        unstarted.formUnion(ids)
    }

    /// Takes a session's start or end; `/clear` and `/resume` end it but the same claude goes on.
    private mutating func recordSession(_ event: HookEvent) {
        let session = event.sessionID
        if event.name == .sessionStart {
            endedSessions.remove(session)
        } else if event.reason != "clear", event.reason != "resume" {
            endedSessions.insert(session)
            // The claude itself ended: so did every session it ran.
            if let pane = event.agentID, let sessions = paneSessions.removeValue(forKey: pane),
                sessions.contains(session)
            {
                endedSessions.formUnion(sessions)
            }
            // Its subagents ended with it, though no `SubagentStop` says so.
            runners = runners.filter { !endedSessions.contains($0.value.session) }
            return
        }
        if let pane = event.agentID { paneSessions[pane, default: []].insert(session) }
    }

    /// Ties a workflow agent's copy at `cwd` to the subagent `id` that started there, unless one did first.
    private mutating func claimWorkflowCopy(at cwd: URL?, for id: String) {
        guard let cwd, SubagentCopy.isWorkflowName(cwd.lastPathComponent) else { return }
        let key = PathKey.normalized(cwd)
        guard workflowAgents[key] == nil else { return }
        workflowAgents[key] = id
        // A workflow runs its agents while its pane waits for a prompt.
        runners[id]?.inBackground = true
    }

    /// The subagent the copy at `path` with `marker` was made for, when known.
    func agentID(of marker: DrakkarWorktreeMarker, at path: URL) -> String? {
        if let id = SubagentCopy.agentID(name: marker.agentName) { return id }
        guard SubagentCopy.isWorkflowName(marker.agentName) else { return nil }
        return workflowAgents[PathKey.normalized(path)]
    }

    /// Notes the copies at `paths` as made before their project opened.
    mutating func noteEarlierCopies(_ paths: [URL]) {
        earlierCopies.formUnion(paths.map(PathKey.normalized))
    }

    /// Returns whether the agent that asked for the copy at `path` with `marker` may still work in it.
    ///
    /// A subagent's copy is free once its subagent stopped, never started in the turn that asked for it,
    /// or its session no pane runs. A `claude -w`
    /// or EnterWorktree copy has only its session to go by, and a session can run before its
    /// `SessionStart` reaches the pane or go on after `/clear` under another id; such a copy made this
    /// run is free only once its session's `claude` ended.
    ///
    /// - Parameters:
    ///   - marker: The copy's marker.
    ///   - path: The copy's folder.
    ///   - liveSessions: Sessions of the `claude` processes running in Drakkar's panes.
    /// - Returns: False only when its agent cannot work there any more.
    func mayWork(in marker: DrakkarWorktreeMarker, at path: URL, liveSessions: Set<String>) -> Bool {
        let agent = agentID(of: marker, at: path)
        if let agent {
            if running.contains(agent) { return true }
            if stopped.contains(agent) || unstarted.contains(agent) { return false }
        }
        guard let session = marker.sessionID else { return false }
        if liveSessions.contains(session) { return true }
        if endedSessions.contains(session) { return false }
        if agent != nil || SubagentCopy.isWorkflowName(marker.agentName) { return false }
        return !earlierCopies.contains(PathKey.normalized(path))
    }

    /// The `claude` that runs the agent the copy at `path` with `marker` was made for, while that agent
    /// has not stopped and that `claude` has not ended.
    ///
    /// Unlike ``mayWork(in:at:liveSessions:)``, an agent Drakkar has not heard of has none.
    func runner(in marker: DrakkarWorktreeMarker, at path: URL) -> SubagentRunner? {
        agentID(of: marker, at: path).flatMap(runner(of:))
    }

    /// The `claude` that runs the workflow agent that started in the copy at `path`, while it runs it.
    func workflowRunner(at path: URL) -> SubagentRunner? {
        workflowAgents[PathKey.normalized(path)].flatMap(runner(of:))
    }

    private func runner(of id: String) -> SubagentRunner? {
        running.contains(id) ? runners[id] : nil
    }

    /// Returns whether a workflow agent started in the copy at `path` and has not stopped.
    ///
    /// Such a copy may have no marker: Claude Code made it before Drakkar's hook was set up.
    func runsWorkflowAgent(at path: URL) -> Bool {
        workflowAgents[PathKey.normalized(path)].map(running.contains) ?? false
    }
}

/// The `claude` that runs a subagent, as its `SubagentStart` told.
struct SubagentRunner: Hashable {
    var session: String
    /// The Drakkar pane of that `claude`; `nil` for one Drakkar does not run.
    var pane: String?
    /// True for a background `Agent` call's subagent and a workflow agent: they work while the pane
    /// waits for a prompt.
    var inBackground = false
}

extension AppStore {
    /// Returns whether the `claude` of `runner` still runs the subagent in a pane of Drakkar's.
    ///
    /// Esc stops a subagent without `SubagentStop`, and a pane that exited or closed sends no
    /// `SessionEnd`: so a subagent not in the background counts only while its pane works or waits.
    func isAlive(_ runner: SubagentRunner) -> Bool {
        guard let id = runner.pane, let pane = place(ofAgent: id)?.pane, pane.kind == .claude, pane.exit == nil
        else { return false }
        return runner.inBackground || pane.displayStatus.isBusy
    }

    /// Sessions of the `claude` processes running in panes now.
    var liveClaudeSessions: Set<String> {
        var sessions = Set<String>()
        for project in projects {
            for pane in project.tabs.flatMap(\.orderedPanes) where pane.kind == .claude && pane.exit == nil {
                if let session = pane.sessionID { sessions.insert(session) }
            }
        }
        return sessions
    }

    /// Follows subagents through one hook event and checks the copies it may have freed: the
    /// subagent's own after `SubagentStop`, the one an `Agent` call names in its `PostToolUse`, every
    /// one after `SessionEnd`, those of subagents a later Stop shows never started.
    ///
    /// A copy an `Agent` call or a `SubagentStop` in it names that no project lists yet is found by the
    /// refresh this asks for, whose counts check it.
    func followSubagentCopies(_ event: HookEvent) {
        let before = subagentActivity
        subagentActivity.record(event)
        if subagentActivity != before { subagentRuns += 1 }
        freeUnstartedCopies(after: event)
        let matches: (WorkspaceModel, DrakkarWorktreeMarker) -> Bool
        switch event.name {
        case .subagentStop:
            guard let id = event.subagentID else { return }
            let activity = subagentActivity
            matches = { copy, marker in activity.agentID(of: marker, at: copy.path) == id }
        case .postToolUse where event.toolName == "Agent" || event.toolName == "Task":
            guard let path = event.toolWorktreePath else { return }
            let key = PathKey.normalized(path)
            matches = { copy, _ in PathKey.normalized(copy.path) == key }
        case .sessionEnd:
            matches = { _, _ in true }
        default:
            return
        }
        // A returned `Agent` call is its subagent's finish; one launched in the background goes on.
        let finished =
            event.name == .subagentStop || (event.name == .postToolUse && event.toolStatus != "async_launched")
        var found = false
        for project in projects {
            let copies = project.subagentCopies().filter { matches($0.copy, $0.marker) }.map(\.copy)
            found = found || !copies.isEmpty
            if finished { noteFinishedSubagents(in: copies, of: project) }
            project.scheduleSubagentCopyChecks(of: copies)
        }
        // Most subagents run without a copy: only a named one is worth a refresh. A background `Agent`
        // call's `PostToolUse` names none (Claude Code 2.1.302), but its subagent's `SubagentStop` runs in it,
        // or in a folder inside it. A wrong guess costs one refresh.
        let stoppedInCopy =
            event.name == .subagentStop && event.subagentID.map { SubagentCopy.mayBeCopy(event.cwd, of: $0) } == true
        if !found, event.toolWorktreePath != nil || stoppedInCopy, let agentID = event.agentID {
            place(ofAgent: agentID)?.project.scheduleRefresh()
        }
    }
}

extension AppStore {
    /// Frees the copies of subagents a main agent's Stop shows never started
    /// (``SubagentActivity/unstartedAgent(of:endingTurn:)``); an empty one goes.
    ///
    /// The user's next prompt is no such end: it may come mid-turn, or while a background call is queued.
    private func freeUnstartedCopies(after event: HookEvent) {
        // Most events end no turn: no need to walk the copies.
        guard event.backgroundAgents != nil, event.subagentID == nil else { return }
        for project in projects {
            let unstarted = project.subagentCopies().compactMap { copy, marker in
                subagentActivity.unstartedAgent(of: marker, endingTurn: event).map { (copy: copy, agent: $0) }
            }
            guard !unstarted.isEmpty else { continue }
            subagentActivity.noteUnstarted(unstarted.map(\.agent))
            subagentRuns += 1
            project.scheduleSubagentCopyChecks(of: unstarted.map(\.copy))
        }
    }
}

extension ProjectStore {
    // MARK: - Subagents' copies

    /// The agents' copies the `worktree-create` hook made, with their markers.
    func subagentCopies() -> [(copy: WorkspaceModel, marker: DrakkarWorktreeMarker)] {
        agentWorktrees.values.joined().compactMap { copy in
            subagentMarker(of: copy).map { (copy, $0) }
        }
    }

    /// True while a subagent or workflow agent Drakkar's hooks follow may still work in `copy`: it
    /// started and has not stopped, or its session may still ask for it
    /// (``SubagentActivity/mayWork(in:at:liveSessions:)``); its row says `working` and Clean up leaves it.
    ///
    /// The same rule as the automatic removal's: a subagent its `claude` still runs (Quit's
    /// ``AppStore/isAlive(_:)``) is always among these, so Clean up keeps every copy it kept before.
    package func runsAgent(_ copy: WorkspaceModel) -> Bool {
        guard let app else { return false }
        // Observed: the hooks' news reaches the rows through it.
        _ = app.subagentRuns
        let activity = app.subagentActivity
        guard let marker = subagentMarker(of: copy) else { return activity.runsWorkflowAgent(at: copy.path) }
        return activity.mayWork(in: marker, at: copy.path, liveSessions: app.liveClaudeSessions)
    }

    /// The state of an agent's copy as its row shows it: `working` while its agent works there, whatever
    /// it holds; `nil` for any other worktree.
    package func copyState(of copy: WorkspaceModel) -> AgentCopyState? {
        guard let state = copy.copyState else { return nil }
        return runsAgent(copy) ? .working : state
    }

    /// The marker of a subagent's copy as last read; `nil` for any other copy.
    func subagentMarker(of copy: WorkspaceModel) -> DrakkarWorktreeMarker? {
        guard case .agent = copy.kind, let entry = inventoryEntry(of: copy),
            let marker = entry.marker, marker.createdBy == .subagent
        else { return nil }
        return marker
    }

    private func inventoryEntry(of copy: WorkspaceModel) -> ClassifiedWorktree? {
        let key = PathKey.normalized(copy.path)
        return inventory?.entries.first { PathKey.normalized($0.worktree.path) == key }
    }

    /// Checks soon whether `copies` hold anything, and removes those that do not and whose agent
    /// cannot work in them any more.
    ///
    /// A clean copy whose commits are all in its parent's branch, or whose changes are there after a
    /// squash or a cherry-pick (``hold(of:in:)``), loses nothing: it goes without the trash and Undo,
    /// with `git worktree remove` without `--force` (SEC-5's exception to GIT-3), and its branch with `-D`
    /// only while the parent's branch still holds it. A copy with work stays an `unmerged` row until its
    /// branch is merged, and one with agent-file edits until they are carried.
    func scheduleSubagentCopyChecks(of copies: [WorkspaceModel]) {
        guard let app else { return }
        let live = app.liveClaudeSessions
        let keys = copies.compactMap { copy -> String? in
            guard let marker = subagentMarker(of: copy),
                !app.subagentActivity.mayWork(in: marker, at: copy.path, liveSessions: live)
            else { return nil }
            return PathKey.normalized(copy.path)
        }
        guard !keys.isEmpty else { return }
        pendingSubagentChecks.formUnion(keys)
        guard subagentCheckTask == nil else { return }
        // Holds the store only while one copy is checked; closing the project cancels it.
        subagentCheckTask = Task { [weak self] in
            while !Task.isCancelled, let copy = self?.nextSubagentCheck() {
                await self?.removeIfClean(copy)
            }
            if !Task.isCancelled { self?.subagentCheckTask = nil }
        }
    }

    /// Takes the next pending copy that is still listed; `nil` when none is left.
    private func nextSubagentCheck() -> WorkspaceModel? {
        while let key = pendingSubagentChecks.popFirst() {
            // Re-check after await: an earlier check may have removed it.
            if let copy = agentWorktrees.values.joined().first(where: { PathKey.normalized($0.path) == key }) {
                return copy
            }
        }
        return nil
    }

    /// Removes a subagent's copy that holds nothing its parent lacks, when nothing uses it.
    ///
    /// Only a copy on its own branch, the marker's, goes, and only that branch is deleted: one the
    /// agent checked out there may be the user's.
    private func removeIfClean(_ copy: WorkspaceModel) async {
        guard let app, copy.availability == .present, tabs(for: copy).isEmpty, let marker = subagentMarker(of: copy),
            copy.branch == marker.branch, let entry = inventoryEntry(of: copy),
            !app.subagentActivity.mayWork(in: marker, at: copy.path, liveSessions: app.liveClaudeSessions)
        else { return }
        let git = services.git
        let parent = marker.parent.map { URL(filePath: $0, directoryHint: .isDirectory) }
        let parentRef = parent.map(countBase(of:)) ?? main.branch ?? "HEAD"
        let head: String
        do {
            let inside = inventory.map { nested(in: $0, of: copy.path) } ?? []
            let status = try await git.status(in: copy.path).excluding(nested: inside)
            guard let tip = status.head else { return }
            head = tip
            var beyond: Int?
            if head != marker.base {
                let hold = try await hold(of: head, in: parentRef)
                beyond = hold.holdsAll ? 0 : hold.missing
            }
            guard
                SubagentCopy.isRemovable(
                    uncommitted: status.changes.count,
                    head: head,
                    base: marker.base,
                    commitsBeyondParent: beyond
                )
            else { return }
            // Its merged agent files go to its parent first.
            await syncAgentFiles(of: copy)
            // No tab of the copy shows the processes its agent left there, so those of Drakkar's tabs count.
            let busy = await services.occupancy.busyReasons(of: [entry], own: .tabProcesses).values.joined()
            // Read last: edits still not carried keep it, as git holds none of them.
            let edits = await uncarriedAgentFiles(of: copy)
            copy.update(agentFileEdits: edits)
            guard !edits.keepsCopy else { return }
            // Re-check after await: the subagent, a tab or a process may have come back to the copy,
            // or it may be gone. `worktree remove` without `--force` still refuses new changes, and
            // `deleteBranch` keeps a branch that got new commits.
            guard !Task.isCancelled, busy.isEmpty, agentWorktrees.values.joined().contains(where: { $0 === copy }),
                tabs(for: copy).isEmpty, subagentMarker(of: copy) == marker, copy.branch == marker.branch,
                status.branch == marker.branch,
                !app.subagentActivity.mayWork(in: marker, at: copy.path, liveSessions: app.liveClaudeSessions)
            else { return }
            try await git.removeWorktree(at: copy.path, force: .none, in: project.root)
        } catch {
            Self.log.error("Removing a subagent's copy failed: \(String(describing: error), privacy: .private)")
            return
        }
        Self.log.info("Removed a subagent's clean copy \(copy.path.path(percentEncoded: false), privacy: .private)")
        noteWorkspaceRemoved()
        await deleteBranch(of: marker, removedAt: head, parentRef: parentRef)
        scheduleRefresh()
    }

    /// Deletes the branch the hook made for a removed copy while its parent's branch still holds it.
    ///
    /// `-D`, so a squashed or cherry-picked branch goes too, but only while the branch is still at the
    /// commit the copy had and ``hold(of:in:)`` still says so; otherwise it stays. No other branch is
    /// ever deleted.
    private func deleteBranch(of marker: DrakkarWorktreeMarker, removedAt head: String, parentRef: String) async {
        let git = services.git
        let root = project.root
        do {
            // Re-check after await: the branch may have moved, or the parent dropped the change, since.
            let tip = try await git.refs(in: root).first { $0.kind == .local && $0.name == marker.branch }?.target
            guard let tip else { return }
            guard tip == head else {
                Self.log.info("Kept the branch of a removed subagent's copy: it got new commits")
                return
            }
            guard try await hold(of: tip, in: parentRef).holdsAll else {
                Self.log.info("Kept the branch of a removed subagent's copy: its parent's branch lacks its commits")
                return
            }
            try await git.deleteBranch(marker.branch, force: true, in: root)
        } catch {
            Self.log.info(
                "Kept the branch of a removed subagent's copy: \(String(describing: error), privacy: .private)"
            )
        }
    }
}
