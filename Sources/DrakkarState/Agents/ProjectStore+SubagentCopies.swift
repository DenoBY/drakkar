import DrakkarModel
import DrakkarServices
import Foundation

/// What the hooks told about subagents and sessions this run.
///
/// A copy the `worktree-create` hook made may be removed only when its subagent cannot work in it
/// any more. The hook runs before the subagent's start reaches Drakkar, so a copy whose subagent Drakkar
/// has not heard of counts as working while the session that asked for it is alive, until a later
/// end of that session's turn shows it never started: a declined `Agent` call leaves a copy whose
/// subagent never starts.
///
/// A subagent's copy is named after its agent; a workflow agent's is not (``SubagentCopyNames``), so the
/// first subagent start whose folder is such a folder names its agent. Later ones there are that agent's
/// own subagents.
///
/// A copy a session made for itself has no subagent: its own session works in it. A cleared or resumed
/// conversation ends that session but not the agent process in the copy, so such an end does not count;
/// the sessions one pane ran end together when its agent process really ends.
struct SubagentActivity: Equatable {
    /// How the agents Drakkar runs name their subagents' copies (``AgentRegistry/subagentCopyNames``).
    let copyNames: [SubagentCopyNames]
    /// Subagents that started or reported and have not stopped, by subagent id.
    private(set) var running: Set<String> = []
    /// Subagents that stopped, by subagent id.
    private(set) var stopped: Set<String> = []
    /// Subagents that got a copy but had not started when the turn that asked for them ended, by
    /// `agent_id`.
    private(set) var unstarted: Set<String> = []
    /// Subagents whose `Agent` call returned at once (`async_launched`), by subagent id: queued in the
    /// background, they may start any time later.
    private(set) var launched: Set<String> = []
    /// Sessions whose agent process ended and have not started again.
    private(set) var endedSessions: Set<String> = []
    /// Panes whose agent process Drakkar saw end, by agent id, until an agent process starts there again: such a pane
    /// still shows its session until it closes or reports its exit, but runs it no more.
    private(set) var endedPanes: Set<String> = []
    /// Sessions each pane's agent process ran since it started, by the pane's agent id: clearing and
    /// `/resume` move it to a new session in the same process.
    private(set) var paneSessions: [String: Set<String>] = [:]
    /// When Drakkar started: a copy made before was made by an agent process of an earlier run.
    let launchedAt = Date()
    /// Copies made before Drakkar started, by normalized path: no agent process of this run made them, so an
    /// unheard-of agent there is over, even when its session was resumed.
    private(set) var earlierCopies: Set<String> = []
    /// Workflow agents by the normalized path of the copy they started in.
    private(set) var workflowAgents: [String: String] = [:]
    /// The agent process that runs each running subagent, by subagent id; dropped when that agent process ends.
    private(set) var runners: [String: SubagentRunner] = [:]
    /// The session of each subagent that started or reported, by subagent id.
    private(set) var agentSessions: [String: String] = [:]
    /// The pane whose agent process runs each subagent that started or reported, by subagent id: another agent process
    /// may run the same session (the session resumed in a shell).
    private(set) var agentPanes: [String: String] = [:]
    /// Subagents some list of background work named in flight, by id: a later list of their session
    /// without them means they are over.
    private(set) var listed: Set<String> = []

    /// Starts with nothing heard of, for the agents whose copies are named as `copyNames` says.
    init(copyNames: [SubagentCopyNames]) {
        self.copyNames = copyNames
    }

    /// Takes what one agent event says.
    mutating func record(_ event: AgentEvent) {
        switch event.kind {
        case .subagentStarted:
            if let id = event.subagentID {
                running.insert(id)
                stopped.remove(id)
                unstarted.remove(id)
                runners[id] = SubagentRunner(session: event.sessionID, pane: event.paneID)
                agentSessions[id] = event.sessionID
                agentPanes[id] = event.paneID
                claimWorkflowCopy(at: event.cwd, for: id)
            }
        case .subagentEnded(let work, _):
            listed.formUnion(work?.agents ?? [])
            // A subagent that waits for its own background subagent or shell stops and starts again once
            // that one is done; the list still has it or its task in flight meanwhile.
            if let id = event.subagentID, work?.agentsInFlight.contains(id) != true { stop(id) }
        case .sessionStarted, .sessionEnded:
            recordSession(event)
        case .helperLaunched(let launch) where launch.subagent != nil:
            recordAgentCall(event, launch)
        case .turnEnded where event.subagentID == nil, .turnFailed where event.subagentID == nil,
            .limitReached where event.subagentID == nil:
            endTurn(event)
        case .promptSubmitted where event.subagentID == nil:
            // Esc ended the main agent's turn and a new one starts: no subagent it waited on still runs.
            runners = runners.filter { $0.value.inBackground || $0.value.session != event.sessionID }
        default:
            noteActivity(event)
        }
    }

    /// Takes the end of the main agent's turn: no subagent it waited on still runs, and one of the
    /// session its list leaves out is over, though no subagent end said so (Esc, `/tasks`, a lost one).
    ///
    /// A workflow's agents may be missing from the list while they run, so while a workflow runs only
    /// subagents a list or a launch showed in the background count; a workflow agent never does.
    private mutating func endTurn(_ event: AgentEvent) {
        let inFlight = event.work?.agentsInFlight
        // One `SendMessage` brought back runs in the background too.
        for id in inFlight ?? [] { runners[id]?.inBackground = true }
        runners = runners.filter { $0.value.inBackground || $0.value.session != event.sessionID }
        guard let inFlight else { return }
        listed.formUnion(inFlight)
        let workflowRuns = event.work?.tasks.values.contains { $0.kind == .workflow } ?? true
        let workflow = Set(workflowAgents.values)
        let over = running.filter { id in
            agentSessions[id] == event.sessionID && !inFlight.contains(id) && !workflow.contains(id)
                && (!workflowRuns || listed.contains(id) || launched.contains(id))
        }
        over.forEach { stop($0) }
    }

    /// Takes an event a subagent fired as a sign that it runs.
    private mutating func noteActivity(_ event: AgentEvent) {
        // A late event of a stopped subagent must not bring it back.
        guard let id = event.subagentID, !stopped.contains(id) else { return }
        running.insert(id)
        unstarted.remove(id)
        if runners[id] == nil { runners[id] = SubagentRunner(session: event.sessionID, pane: event.paneID) }
        if agentSessions[id] == nil { agentSessions[id] = event.sessionID }
        if agentPanes[id] == nil { agentPanes[id] = event.paneID }
    }

    /// Takes the return of a call that ran a subagent.
    private mutating func recordAgentCall(_ event: AgentEvent, _ launch: HelperLaunch) {
        guard let id = launch.subagent else { return }
        if launch.run == .finished {
            // The call returned its subagent's answer: the subagent is done, even when its end got lost.
            stop(id)
            return
        }
        noteActivity(event)
        // The call returned at once: its subagent goes on while the pane waits for a prompt.
        if launch.run == .background {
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
    /// Only an end of turn that lists the session's background subagents tells: a foreground subagent starts
    /// and stops within its turn, and a queued or running background one is in the list or launched.
    /// When unsure the copy is kept: removing it under a subagent about to start loses its folder. A
    /// workflow agent's copy names no agent and is left to its session.
    func unstartedAgent(of marker: DrakkarWorktreeMarker, endingTurn event: AgentEvent) -> String? {
        guard event.endsTurn, event.subagentID == nil,
            let inFlight = event.work?.agents, marker.sessionID == event.sessionID,
            let id = copyNames.agentID(name: marker.agentName), !inFlight.contains(id), !launched.contains(id),
            !running.contains(id), !stopped.contains(id)
        else { return nil }
        return id
    }

    /// Notes subagents whose copies the turn that asked for them left without starting them.
    mutating func noteUnstarted(_ ids: some Sequence<String>) {
        unstarted.formUnion(ids)
    }

    /// Takes a session's start or end; a cleared or resumed conversation ends it but the same agent process goes
    /// on.
    private mutating func recordSession(_ event: AgentEvent) {
        let session = event.sessionID
        if event.startsSession {
            endedSessions.remove(session)
            if let pane = event.paneID { endedPanes.remove(pane) }
        } else if case .sessionEnded(let reason) = event.kind, !reason.agentGoesOn {
            // The agent process itself ended: so did every session it ran.
            var sessions: Set<String> = [session]
            if let pane = event.paneID {
                endedPanes.insert(pane)
                if let ran = paneSessions.removeValue(forKey: pane), ran.contains(session) { sessions.formUnion(ran) }
            }
            endedSessions.formUnion(sessions)
            stopAgents(ofPane: event.paneID, sessions: sessions)
            return
        }
        if let pane = event.paneID { paneSessions[pane, default: []].insert(session) }
    }

    /// Notes that the pane `pane` starts an agent process again, before its session start says so.
    ///
    /// The subagents of its earlier agent process stay stopped: they ended with it.
    mutating func agentStarts(inPane pane: String) {
        endedPanes.remove(pane)
    }

    /// Notes that the agent process of the pane `pane`, last in `session`, ended without a session end.
    ///
    /// The pane closed or its process died. Every session it ran is over, unless another pane's agent process
    /// runs it too.
    mutating func endPane(_ pane: String, session: String?) {
        endedPanes.insert(pane)
        var sessions = paneSessions.removeValue(forKey: pane) ?? []
        if let session { sessions.insert(session) }
        guard !sessions.isEmpty else { return }
        endedSessions.formUnion(sessions)
        stopAgents(ofPane: pane, sessions: sessions)
    }

    /// Stops the subagents that the agent process of the pane `pane` ran in `sessions`.
    ///
    /// They ended with it, though no subagent end says so. Another agent process in one of those sessions
    /// keeps its own.
    private mutating func stopAgents(ofPane pane: String?, sessions: Set<String>) {
        runners = runners.filter { !sessions.contains($0.value.session) || $0.value.pane != pane }
        let over = running.filter { id in
            guard let session = agentSessions[id], sessions.contains(session) else { return false }
            return agentPanes[id] == pane
        }
        over.forEach { stop($0) }
    }

    /// Ties a workflow agent's copy at `cwd` to the subagent `id` that started there, unless one did first.
    private mutating func claimWorkflowCopy(at cwd: URL?, for id: String) {
        guard let cwd, copyNames.isWorkflowName(cwd.lastPathComponent) else { return }
        let key = PathKey.normalized(cwd)
        guard workflowAgents[key] == nil else { return }
        workflowAgents[key] = id
        // A workflow runs its agents while its pane waits for a prompt.
        runners[id]?.inBackground = true
    }

    /// The subagent the copy at `path` with `marker` was made for, when known.
    func agentID(of marker: DrakkarWorktreeMarker, at path: URL) -> String? {
        if let id = copyNames.agentID(name: marker.agentName) { return id }
        guard copyNames.isWorkflowName(marker.agentName) else { return nil }
        return workflowAgents[PathKey.normalized(path)]
    }

    /// Notes the copies at `paths` as made before Drakkar started.
    mutating func noteEarlierCopies(_ paths: [URL]) {
        earlierCopies.formUnion(paths.map(PathKey.normalized))
    }

    /// Returns whether the agent that asked for the copy at `path` with `marker` may still work in it.
    ///
    /// A subagent's copy is free once its subagent stopped, never started in the turn that asked for it,
    /// or its session no pane runs; one made before Drakkar started, once this run has not heard of its
    /// agent, live session or not. A copy a session made for itself has only its session to go by, and a
    /// session can run before its start reaches the pane or go on after a cleared conversation under another
    /// id; such a copy made this run is free only once its session's agent process ended.
    ///
    /// - Parameters:
    ///   - marker: The copy's marker.
    ///   - path: The copy's folder.
    ///   - liveSessions: Sessions of the agent processes running in Drakkar's panes.
    /// - Returns: False only when its agent cannot work there any more.
    func mayWork(in marker: DrakkarWorktreeMarker, at path: URL, liveSessions: Set<String>) -> Bool {
        let agent = agentID(of: marker, at: path)
        if let agent {
            if running.contains(agent) { return true }
            if stopped.contains(agent) || unstarted.contains(agent) { return false }
        }
        guard let session = marker.sessionID else { return false }
        let ofAgent = agent != nil || copyNames.isWorkflowName(marker.agentName)
        let earlier = earlierCopies.contains(PathKey.normalized(path))
        // A resumed session does not bring back the agents of an earlier run; one it launches again
        // is heard of first.
        if ofAgent, earlier, !(agent.map { launched.contains($0) || listed.contains($0) } ?? false) { return false }
        if liveSessions.contains(session) { return true }
        if endedSessions.contains(session) { return false }
        return !ofAgent && !earlier
    }

    /// The agent process that runs the agent the copy at `path` with `marker` was made for, while that agent
    /// has not stopped and that agent process has not ended.
    ///
    /// Unlike ``mayWork(in:at:liveSessions:)``, an agent Drakkar has not heard of has none.
    func runner(in marker: DrakkarWorktreeMarker, at path: URL) -> SubagentRunner? {
        agentID(of: marker, at: path).flatMap(runner(of:))
    }

    /// The agent process that runs the workflow agent that started in the copy at `path`, while it runs it.
    func workflowRunner(at path: URL) -> SubagentRunner? {
        workflowAgents[PathKey.normalized(path)].flatMap(runner(of:))
    }

    private func runner(of id: String) -> SubagentRunner? {
        running.contains(id) ? runners[id] : nil
    }

    /// Returns whether a workflow agent started in the copy at `path` and has not stopped.
    ///
    /// Such a copy may have no marker: the agent made it before Drakkar's hook was set up.
    func runsWorkflowAgent(at path: URL) -> Bool {
        workflowAgents[PathKey.normalized(path)].map(running.contains) ?? false
    }
}

/// The agent process that runs a subagent, as its start told.
struct SubagentRunner: Hashable {
    var session: String
    /// The Drakkar pane of that agent process; `nil` for one Drakkar does not run.
    var pane: String?
    /// True for a background `Agent` call's subagent, a workflow agent and a subagent a `background_tasks`
    /// list shows in flight, such as one `SendMessage` brought back: they work while the pane waits for a
    /// prompt.
    var inBackground = false
}

/// The commits an agent's copy and its parent's branch were on when a refresh read the copy's work.
struct CopyCommits: Hashable {
    let head: String
    /// The commit of the parent's branch, or its name when the refs did not give one.
    let parentTip: String
}

extension AppStore {
    /// Returns whether the agent process of `runner` still runs the subagent in a pane of Drakkar's.
    ///
    /// Esc stops a subagent without a subagent end, and a pane that exited or closed sends no
    /// session end: so a subagent not in the background counts only while its pane works or waits.
    func isAlive(_ runner: SubagentRunner) -> Bool {
        guard let id = runner.pane, let pane = runningAgent(id)?.pane, pane.kind.isAgent, pane.exit == nil
        else { return false }
        return runner.inBackground || pane.displayStatus.isBusy
    }

    /// Sessions of the agent processes running in panes now, and of the other processes that carry a pane's
    /// id (``PaneModel/otherSessions``).
    ///
    /// A pane whose agent process Drakkar saw end runs none, though it shows its session until it closes or
    /// reports its exit; the other processes go on without it.
    var liveAgentSessions: Set<String> {
        var sessions = Set<String>()
        let ended = subagentActivity.endedPanes
        let panes = projects.flatMap(\.tabs).flatMap(\.orderedPanes) + panesOutsideTabs
        for pane in panes {
            sessions.formUnion(pane.otherSessions)
            guard pane.kind.isAgent, pane.exit == nil, !ended.contains(pane.agentID) else { continue }
            if let session = pane.sessionID { sessions.insert(session) }
        }
        return sessions
    }

    /// Follows subagents through one agent event and checks the copies it may have freed: those of the
    /// subagents it stopped, the one a returned call names, every one after the end of a session, those of
    /// subagents a later end of turn shows never started.
    ///
    /// A copy a returned call or a subagent's end in it names that no project lists yet is found by the
    /// refresh this asks for, whose counts check it.
    func followSubagentCopies(_ event: AgentEvent) {
        let before = subagentActivity
        subagentActivity.record(event)
        if subagentActivity != before { subagentRuns += 1 }
        freeUnstartedCopies(after: event)
        let activity = subagentActivity
        let ended = activity.stopped.subtracting(before.stopped)
        let matches: (WorkspaceModel, DrakkarWorktreeMarker) -> Bool
        // A copy the event names that no project lists yet is worth a refresh.
        var namesCopy = false
        switch event.kind {
        case .helperLaunched(let launch):
            guard let path = launch.copy else { return }
            let key = PathKey.normalized(path)
            matches = { copy, _ in PathKey.normalized(copy.path) == key }
            namesCopy = true
        case .sessionEnded:
            matches = { _, _ in true }
        default:
            guard !ended.isEmpty else { return }
            matches = { copy, marker in activity.agentID(of: marker, at: copy.path).map(ended.contains) ?? false }
            if case .subagentEnded(_, let maybeInCopy) = event.kind { namesCopy = maybeInCopy }
        }
        var found = false
        for project in allStores {
            let copies = project.subagentCopies().filter { matches($0.copy, $0.marker) }.map(\.copy)
            found = found || !copies.isEmpty
            project.scheduleSubagentCopyChecks(of: copies)
        }
        // Most subagents run without a copy: only a named one is worth a refresh. A wrong guess costs one.
        if !found, namesCopy, let agentID = event.paneID,
            let project = place(ofAgent: agentID)?.project
        {
            // A copy of a workspace of several repositories is one per project: their stores list them.
            for store in [project] + project.members { store.scheduleRefresh() }
        }
    }
}

extension AppStore {
    /// Ends the sessions of the agent processes in `panes`, which close or exit without a
    /// session end, and checks the copies they may have freed.
    ///
    /// The checks run even when a session end ended them already: its checks may have found the exiting
    /// agent process still in its copy.
    func endSubagentSessions(of panes: [PaneModel]) {
        let ending = panes.filter { $0.kind.isAgent }
        guard !ending.isEmpty else { return }
        let before = subagentActivity
        for pane in ending {
            subagentActivity.endPane(pane.agentID, session: pane.sessionID)
            if let session = pane.sessionID { services.hookServer.forget(session: session) }
        }
        if subagentActivity != before { subagentRuns += 1 }
        for project in allStores {
            project.scheduleSubagentCopyChecks(of: project.subagentCopies().map(\.copy))
        }
    }

    /// Notes that `pane` starts an agent process again before its session start says so: a check meanwhile
    /// must find the session it shows live.
    func agentStarts(in pane: PaneModel) {
        let before = subagentActivity
        subagentActivity.agentStarts(inPane: pane.agentID)
        if subagentActivity != before { subagentRuns += 1 }
    }

    /// Frees the copies of subagents a main agent's end of turn shows never started
    /// (``SubagentActivity/unstartedAgent(of:endingTurn:)``); an empty one goes.
    ///
    /// The user's next prompt is no such end: it may come mid-turn, or while a background call is queued.
    private func freeUnstartedCopies(after event: AgentEvent) {
        // Most events end no turn: no need to walk the copies.
        guard event.work != nil, event.subagentID == nil else { return }
        for project in allStores {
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

    /// True while subagents' copies wait for or go through the removal check: a copy kept meanwhile may
    /// still go.
    package var checksSubagentCopies: Bool {
        subagentCheckTask != nil || !pendingSubagentChecks.isEmpty
    }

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
    /// The same rule as the automatic removal's: a subagent its agent process still runs (Quit's
    /// ``AppStore/isAlive(_:)``) is always among these, so Clean up keeps every copy it kept before.
    package func runsAgent(_ copy: WorkspaceModel) -> Bool {
        guard let app else { return false }
        // Observed: the hooks' news reaches the rows through it.
        _ = app.subagentRuns
        let activity = app.subagentActivity
        guard let marker = subagentMarker(of: copy) else { return activity.runsWorkflowAgent(at: copy.path) }
        return activity.mayWork(in: marker, at: copy.path, liveSessions: app.liveAgentSessions)
    }

    /// The state of an agent's copy as its row shows it: `working` while its agent works there, whatever
    /// it holds; `nil` for any other worktree.
    package func copyState(of copy: WorkspaceModel) -> AgentCopyState? {
        // A subagent's copy of a workspace of several repositories is as its busiest project's copy.
        if let group = groupCopy(of: copy) {
            return AgentCopyState.rollup(group.parts.compactMap { $0.store.ownCopyState(of: $0.copy) })
        }
        return ownCopyState(of: copy)
    }

    /// The state of `copy` by itself, for one project's copy of a subagent's copy of several repositories too.
    func ownCopyState(of copy: WorkspaceModel) -> AgentCopyState? {
        guard let state = copy.copyState else { return nil }
        return runsAgent(copy) ? .working : state
    }

    /// True when another Drakkar's hook made the copy with `marker`: this one does not hear its agent.
    func isOtherDrakkars(_ marker: DrakkarWorktreeMarker) -> Bool {
        guard let instance = marker.instance, let own = services.supportFolder else { return false }
        return PathKey.normalized(URL(filePath: instance, directoryHint: .isDirectory)) != PathKey.normalized(own)
    }

    /// The marker of a subagent's copy as last read; `nil` for any other copy.
    func subagentMarker(of copy: WorkspaceModel) -> DrakkarWorktreeMarker? {
        guard case .agent = copy.kind, let entry = inventoryEntry(of: copy),
            let marker = entry.marker, marker.createdBy == .subagent
        else { return nil }
        return marker
    }

    private func isListed(_ path: URL) -> Bool {
        let key = PathKey.normalized(path)
        return inventory?.entries.contains { PathKey.normalized($0.worktree.path) == key } ?? false
    }

    /// When git made the copy's gitdir, as the last worktree list read it; `nil` when unknown.
    func madeAt(of copy: WorkspaceModel) -> Date? {
        let key = PathKey.normalized(copy.path)
        return inventory?.madeAt.first { PathKey.normalized($0.key) == key }?.value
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
    /// with `git worktree remove` without `--force`, and its branch with `-D`
    /// only while the parent's branch still holds it. A copy with work stays an `unmerged` row until its
    /// branch is merged, and one with agent-file edits until they are carried.
    func scheduleSubagentCopyChecks(of copies: [WorkspaceModel]) {
        guard let app, !isClosed else { return }
        let live = app.liveAgentSessions
        let keys = copies.compactMap { copy -> String? in
            guard !isBeingRemoved(copy) else {
                // Sent again by the next refresh, should the removal keep it.
                copy.removalCheckedAt = nil
                return nil
            }
            guard let marker = subagentMarker(of: copy), !isOtherDrakkars(marker),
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

    /// Sends a subagent's copy a refresh just read to the removal check when it has no uncommitted files
    /// or commits its parent lacks and it was not sent at these commits before: its parent's branch took
    /// its commits (a merge, a fast-forward, a squash or a cherry-pick, by whoever), or its own commit or
    /// tree moved.
    ///
    /// Once per such move, so a refresh that finds nothing moved asks git nothing more. A check that kept
    /// the copy for a moment's reason forgets the move, and the next refresh sends it again: a tab, a copy
    /// made inside it or its agent, found before git is asked, or git failing. Others send it by
    /// themselves: its agent stopping, its last tab closing, a copy made inside it leaving the list, its
    /// agent files being carried, and the processes of Drakkar's tabs the check found there exiting (the
    /// process watch follows them). A carry that left a conflict keeps it until the user settles it.
    ///
    /// - Parameters:
    ///   - copy: An agent's copy whose work was just read; any other is left alone.
    ///   - commits: The commits of the copy and of its parent's branch that work was read at.
    func scheduleRemovalCheck(of copy: WorkspaceModel, at commits: CopyCommits) {
        // A copy read before the hook wrote its marker is sent once a refresh reads the marker.
        guard subagentMarker(of: copy) != nil else { return }
        // Agent-file edits do not count: the check carries merged ones first.
        let holdsWork = copy.uncommittedCount != 0 || (copy.commitsAhead != 0 && !copy.changesInParent)
        guard !holdsWork else {
            // A copy that holds work is sent again once it holds none, at whatever commits.
            copy.removalCheckedAt = nil
            return
        }
        guard copy.removalCheckedAt != commits else { return }
        copy.removalCheckedAt = commits
        scheduleSubagentCopyChecks(of: [copy])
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
    /// agent checked out there may be the user's. A branch the agent renamed with `git branch -m` stays
    /// its own (``adoptRenamedBranch(of:marker:)``).
    ///
    /// What uses it is Drakkar's own: a live subagent, a Drakkar tab, a process of Drakkar's tabs inside.
    /// Clean up also counts every process of the user and the agents' live locks there; this check, run on
    /// the hooks' events and refreshes, does not walk them.
    ///
    /// A project's copy in a subagent's copy of a workspace of several repositories goes only with the
    /// copies of all the other projects (``AppStore/removeGroupCopyIfClean(containing:in:)``).
    private func removeIfClean(_ copy: WorkspaceModel) async {
        if let app, subagentMarker(of: copy)?.groupID != nil {
            await app.removeGroupCopyIfClean(containing: copy, in: self)
            return
        }
        guard let clean = await cleanForRemoval(copy) else { return }
        await remove(clean)
    }

    /// Checks a subagent's copy as ``removeIfClean(_:)`` does, without removing it.
    ///
    /// - Returns: What removing it needs, `nil` when it stays.
    func cleanForRemoval(_ copy: WorkspaceModel) async -> CleanCopy? {
        guard let app, copy.availability == .present, tabs(for: copy).isEmpty, !isBeingRemoved(copy),
            let marker = subagentMarker(of: copy), !isOtherDrakkars(marker),
            let entry = inventoryEntry(of: copy), !holdsCopies(copy),
            !app.subagentActivity.mayWork(in: marker, at: copy.path, liveSessions: app.liveAgentSessions)
        else {
            // Kept before git was asked: the next refresh tries again, as cheaply.
            copy.removalCheckedAt = nil
            return nil
        }
        guard copy.branch == marker.branch else {
            await adoptRenamedBranch(of: copy, marker: marker)
            return nil
        }
        let git = services.git
        // The copy it was made in may be gone: then it goes by the workspace it is shown under.
        let declared = marker.parent.map { URL(filePath: $0, directoryHint: .isDirectory) }
        let parent =
            declared.flatMap { isListed($0) ? $0 : nil }
            ?? agentWorktrees.first { $0.value.contains { $0 === copy } }?.key
        let parentRef = parent.map(countBase(of:)) ?? main.branch ?? "HEAD"
        let head: String
        do {
            let inside = inventory.map { nested(in: $0, of: copy.path) } ?? []
            let status = try await git.status(in: copy.path).excluding(nested: inside)
            guard let tip = status.head else { return nil }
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
            else { return nil }
            // Its merged agent files go to its parent first.
            await syncAgentFiles(of: copy)
            // No tab of the copy shows the processes its agent left there, so those of Drakkar's tabs count.
            let busy = await services.occupancy.busyReasons(of: [entry], own: .tabProcesses).values.joined()
            // Read last: edits still not carried keep it, as git holds none of them.
            let edits = await uncarriedAgentFiles(of: copy)
            copy.update(agentFileEdits: edits)
            guard !edits.keepsCopy else { return nil }
            // Re-check after await: the subagent, a tab or a process may have come back to the copy,
            // or it may be gone. `worktree remove` without `--force` still refuses new changes, and
            // `deleteBranch` keeps a branch that got new commits.
            guard !Task.isCancelled, agentWorktrees.values.joined().contains(where: { $0 === copy }) else {
                return nil
            }
            guard keepsClear(copy, busy: Array(busy)) else { return nil }
            guard tabs(for: copy).isEmpty, !holdsCopies(copy), subagentMarker(of: copy) == marker,
                copy.branch == marker.branch,
                status.branch == marker.branch,
                !app.subagentActivity.mayWork(in: marker, at: copy.path, liveSessions: app.liveAgentSessions)
            else {
                copy.removalCheckedAt = nil
                return nil
            }
        } catch {
            Self.log.error("Checking a subagent's copy failed", error: error)
            // Git may fail for a moment: the next refresh tries again.
            copy.removalCheckedAt = nil
            return nil
        }
        return CleanCopy(copy: copy, marker: marker, head: head, parentRef: parentRef)
    }

    /// True while the copy ``cleanForRemoval(_:)`` found clean still is, as far as Drakkar knows without
    /// asking git or the system: listed, its marker as read, no tab, copy made in it or busy process, and no
    /// subagent that may work there.
    func isStillClean(_ clean: CleanCopy) -> Bool {
        let copy = clean.copy
        guard let app, agentWorktrees.values.joined().contains(where: { $0 === copy }) else { return false }
        return tabs(for: copy).isEmpty && !isBeingRemoved(copy) && !holdsCopies(copy)
            && subagentMarker(of: copy) == clean.marker
            && copy.branch == clean.marker.branch && (copy.busyReasons ?? []).isEmpty
            && !app.subagentActivity.mayWork(in: clean.marker, at: copy.path, liveSessions: app.liveAgentSessions)
    }

    /// True while a Delete removes the copy's folder or one it lies in: the copy goes, or stays, with that Delete.
    private func isBeingRemoved(_ copy: WorkspaceModel) -> Bool {
        let key = PathKey.normalized(copy.path)
        return removingWorktrees.contains { PathKey.isWithin(key, $0) }
    }

    /// Removes a copy ``cleanForRemoval(_:)`` found clean while its HEAD is still the commit that check read:
    /// `worktree remove` without `--force`, which still refuses new changes, then its branch while the parent's
    /// branch still holds it.
    ///
    /// Its language servers stop first: the host removes their indexes with the copy, and a running server would
    /// write them again. The host reads the copy's HEAD in the call that removes it: `worktree remove` refuses
    /// only uncommitted changes, and a commit the agent made since its work was read would go with the copy.
    ///
    /// - Returns: False when the copy changed meanwhile or git refused the removal; the next refresh tries again.
    @discardableResult
    func remove(_ clean: CleanCopy) async -> Bool {
        let copy = clean.copy
        await files?.languages.stopLanguageServers(in: copy.path)?.value
        do {
            // Re-check after await: a tab or an agent may have come back to the copy while its servers stopped.
            guard isStillClean(clean) else {
                copy.removalCheckedAt = nil
                return false
            }
            try await services.git.removeWorktree(at: copy.path, ifHeadIs: clean.head, in: project.root)
        } catch GitError.headMoved {
            Self.log.info("Kept a subagent's copy: it got new commits", detail: copy.path.path(percentEncoded: false))
            copy.removalCheckedAt = nil
            return false
        } catch {
            Self.log.error("Removing a subagent's copy failed", error: error)
            // Git may fail for a moment: the next refresh tries again.
            copy.removalCheckedAt = nil
            return false
        }
        Self.log.info("Removed a subagent's clean copy", detail: copy.path.path(percentEncoded: false))
        noteWorkspaceRemoved()
        await deleteBranch(of: clean.marker, removedAt: clean.head, parentRef: clean.parentRef)
        scheduleRefresh()
        return true
    }

    /// Lets the next refresh send to the removal check the copies that copies gone from the list were made in.
    ///
    /// Whoever removed those (Drakkar, Delete, Clean up or git in a terminal), the copy they were made in
    /// may have waited only for them (``holdsCopies(_:)``).
    ///
    /// - Parameters:
    ///   - before: The worktree list before; `nil` on the first read.
    ///   - listed: The normalized paths the list holds now.
    func recheckCopiesHolding(goneFrom before: Inventory?, listed: Set<String>) {
        guard let before else { return }
        let parents = Set(
            before.entries.compactMap { entry -> String? in
                guard !listed.contains(PathKey.normalized(entry.worktree.path)), entry.marker?.createdBy == .subagent,
                    let parent = entry.marker?.parent
                else { return nil }
                return PathKey.normalized(URL(filePath: parent, directoryHint: .isDirectory))
            }
        )
        guard !parents.isEmpty else { return }
        for outer in agentWorktrees.values.joined() where parents.contains(PathKey.normalized(outer.path)) {
            outer.removalCheckedAt = nil
        }
    }

    /// Takes the branch `copy` is on as its own when the agent renamed the marker's branch to it
    /// (`git branch -m`): writes the new name into the marker and refreshes, and the refresh sends the
    /// copy to the removal check again.
    ///
    /// The branch's reflog tells, as it moves with the branch on a rename; without one the copy waits for
    /// Clean up. A branch the agent switched to or made with `checkout -b` is never its own. Nor is one
    /// renamed from the marker's name before this copy was made, or while a branch of that name is still
    /// there: an earlier copy of the same name left it, and the user kept it.
    private func adoptRenamedBranch(of copy: WorkspaceModel, marker: DrakkarWorktreeMarker) async {
        guard let branch = copy.branch, let madeAt = madeAt(of: copy) else { return }
        // Reflog times are whole seconds.
        let made = Date(timeIntervalSince1970: madeAt.timeIntervalSince1970.rounded(.down))
        do {
            let renames = try await services.git.renames(of: branch, in: copy.path)
            guard renames.contains(where: { $0.from == marker.branch && $0.at >= made }),
                try await services.git.revision("refs/heads/\(marker.branch)", in: copy.path) == nil
            else { return }
            // Re-check after await: the copy may be gone or on another branch, or its marker rewritten.
            guard agentWorktrees.values.joined().contains(where: { $0 === copy }), copy.branch == branch,
                subagentMarker(of: copy) == marker
            else { return }
            // A git refresh that listed worktrees before the write would put the old name back.
            workspaceGeneration += 1
            try await services.worktrees.renameMarkerBranch(marker.branch, to: branch, of: copy.path)
        } catch {
            Self.log.error("Taking a subagent copy's renamed branch failed", error: error)
            return
        }
        Self.log.info("A subagent's copy took its renamed branch as its own")
        workspaceGeneration += 1
        copy.removalCheckedAt = nil
        scheduleRefresh()
    }

    /// True while a copy made from `copy` is listed: a subagent's own subagent made it, and the subagent
    /// comes back to its copy once that one is done.
    private func holdsCopies(_ copy: WorkspaceModel) -> Bool {
        let key = PathKey.normalized(copy.path)
        return subagentCopies().contains { entry in
            entry.marker.parent.map { PathKey.normalized(URL(filePath: $0, directoryHint: .isDirectory)) } == key
        }
    }

    /// Deletes the branch the hook made for a removed copy while its parent's branch still holds it.
    ///
    /// `-D`, so a squashed or cherry-picked branch goes too, but only while the branch is still at the
    /// commit the copy had and ``hold(of:in:)`` still says so, or that commit is the base it was made
    /// from: it adds nothing, even after the parent switched to a branch without it. Otherwise it stays.
    /// No other branch is ever deleted.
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
            let held = try await tip == marker.base ? true : hold(of: tip, in: parentRef).holdsAll
            guard held else {
                Self.log.info("Kept the branch of a removed subagent's copy: its parent's branch lacks its commits")
                return
            }
            try await git.deleteBranch(marker.branch, at: tip, in: root)
        } catch {
            Self.log.info("Kept the branch of a removed subagent's copy", error: error)
        }
    }
}

extension ProjectStore {
    /// Notes what keeps an agent's copy busy; true when nothing does and its removal can go on.
    ///
    /// A copy whose machine was not asked waits for the next pass; one busy waits for the process watch, which checks
    /// it again once those processes are gone.
    fileprivate func keepsClear(_ copy: WorkspaceModel, busy: [BusyReason]) -> Bool {
        if busy.contains(.unchecked) {
            copy.removalCheckedAt = nil
            return false
        }
        // What ``isStillClean(_:)`` goes by until the removal.
        copy.update(busy: busy)
        guard busy.isEmpty else {
            watchBusyProcesses()
            return false
        }
        return true
    }
}
