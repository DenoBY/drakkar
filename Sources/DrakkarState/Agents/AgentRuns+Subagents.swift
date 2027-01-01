import DrakkarModel
import DrakkarServices
import Foundation

extension AgentRuns {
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
        let panes = appWindows.projects.flatMap(\.tabs).flatMap(\.orderedPanes) + panesOutsideTabs
        for pane in panes {
            sessions.formUnion(pane.otherSessions)
            guard pane.kind.isAgent, pane.exit == nil, !ended.contains(pane.agentID) else { continue }
            if let session = pane.sessionID { sessions.insert(session) }
        }
        return sessions
    }

    func workFolders(on host: HostID) -> Set<String> {
        appWindows.projects.flatMap { [$0] + $0.places.stores }.filter { $0.place.hostId == host }
            .flatMap(\.tabs).flatMap(\.orderedPanes).reduce(into: []) { $0.formUnion($1.workFolders) }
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
        for project in appWindows.allStores {
            let copies = project.agentCopies.subagentCopies().filter { matches($0.copy, $0.marker) }.map(\.copy)
            found = found || !copies.isEmpty
            project.agentCopies.scheduleSubagentCopyChecks(of: copies)
        }
        // Most subagents run without a copy: only a named one is worth a refresh. A wrong guess costs one.
        if !found, namesCopy, let agentID = event.paneID,
            let project = delegate?.place(ofAgent: agentID)?.project
        {
            // A copy of a workspace of several repositories is one per project: their stores list them.
            for store in [project] + project.members { store.watch.scheduleRefresh() }
        }
    }
}

extension AgentRuns {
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
        for project in appWindows.allStores {
            project.agentCopies.scheduleSubagentCopyChecks(of: project.agentCopies.subagentCopies().map(\.copy))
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
        for project in appWindows.allStores {
            let unstarted = project.agentCopies.subagentCopies().compactMap { copy, marker in
                subagentActivity.unstartedAgent(of: marker, endingTurn: event).map { (copy: copy, agent: $0) }
            }
            guard !unstarted.isEmpty else { continue }
            subagentActivity.noteUnstarted(unstarted.map(\.agent))
            subagentRuns += 1
            project.agentCopies.scheduleSubagentCopyChecks(of: unstarted.map(\.copy))
        }
    }
}
