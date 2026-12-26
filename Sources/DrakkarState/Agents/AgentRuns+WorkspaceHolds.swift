import DrakkarModel
import Foundation

// The workspaces an agent created hold it: this Mac's host counts them (`children`), as a server's counts its own, and
// the window takes each count (``AgentRuns/take(_:ofAgent:)``), ends the agents' turns as the host does and follows
// their sessions in the workspaces' markers.
extension AgentRuns {
    /// Takes off the done ring of the agent in `pane`, held again just now, if it wrote nothing since `tab` was seen.
    ///
    /// Only the end of a wait rang then, such as a workspace done for a moment while its background work handed
    /// back a result. A ring over an answer stays.
    ///
    /// `wakes` is whether reports could wake the agent before this count, which may have ended a wake that lapsed.
    func dropFalseDone(of pane: PaneModel, in tab: TabModel, of project: ProjectStore, wakes: Bool) {
        guard !pane.answeredSinceSeen, wakes, project.unseenEvent(of: tab) == .done else { return }
        project.forgetUnseen(of: tab, from: pane)
    }

    /// Ends the turn of the agent in `pane`, done just now (``AgentTurn/endTurn(now:)``).
    ///
    /// In error instead when a workspace that held it in this turn failed, else at the usage limit when one ran into it
    /// and the limit is not over, whose end this Mac's host watches (`limitEnded`). The host ends its own turn of the
    /// agent the same.
    ///
    /// Every end of a turn asks: the last workspace's release, the agent's Stop after it took up its
    /// background work, the end of that work while it did not.
    ///
    /// - Returns: How the turn ended; ``TurnOutcome/goesOn`` when the agent is not done.
    @discardableResult
    func endTurn(of pane: PaneModel) -> TurnOutcome {
        guard pane.displayStatus == .done else { return .goesOn }
        return pane.changeTurn { $0.endTurn(now: now()) }
    }

    /// Moves the workspaces the agent in `pane` created, and the backlog tasks it works on, onto its new session.
    ///
    /// A workspace still being created follows once it is made (``ProjectStore/followRequesterSession(of:)``).
    func followSession(of pane: PaneModel, from old: String) {
        guard let session = pane.sessionID, session != old else { return }
        // It creates no workspaces and has no backlog: only its history follows.
        if scratch.tab(of: pane) != nil {
            scratch.followSession(of: pane)
            return
        }
        // It creates no workspaces and has no backlog either, and its item names the pane, not the session.
        if inboxPanes.item(of: pane) != nil { return }
        let agents = appWindows.projects.flatMap(\.tabs).flatMap(\.orderedPanes).filter(\.kind.isAgent)
        let sharesOld = agents.contains { $0 !== pane && $0.sessionID == old }
        let open = agents.map(\.openAgent)
        for project in appWindows.projects {
            project.recordWorkspaceEvent(.sessionMoved(pane: pane.id, from: sharesOld ? nil : old, to: session))
            project.agentCopies.followSession(ofPane: pane.agentID, from: old, to: session, among: open)
            for workspace in project.workspaces where workspace.record.createdBy == .agent {
                project.follow(pane.agentID, from: old, to: session, in: workspace, among: open)
            }
        }
    }
}

extension AgentRuns {
    func tellFirstSession(of pane: PaneModel) {
        guard let session = pane.sessionID else { return }
        if scratch.tab(of: pane) != nil {
            scratch.followSession(of: pane)
            return
        }
        guard inboxPanes.item(of: pane) == nil else { return }
        for project in appWindows.projects {
            project.recordWorkspaceEvent(.sessionMoved(pane: pane.id, from: nil, to: session))
        }
        inbox.noteAgentStatusChanged()
    }
}

extension ProjectStore {
    func followRequesterSession(of workspace: WorkspaceModel) {
        let named = workspace.record.requester
        let tabs = app?.windowsApp.projects.flatMap(\.tabs) ?? tabs
        let agents = tabs.flatMap(\.orderedPanes).filter(\.kind.isAgent)
        guard workspace.record.createdBy == .agent, let asked = named.session,
            let agent = agents.first(where: { $0.agentID == named.pane }), let session = agent.sessionID
        else { return }
        follow(agent.agentID, from: asked, to: session, in: workspace, among: agents.map(\.openAgent))
    }

    func follow(
        _ pane: String,
        from old: String,
        to session: String,
        in workspace: WorkspaceModel,
        among open: [OpenAgent]
    ) {
        let named = workspace.record.requester
        let moved = named.following(pane: pane, from: old, to: session, among: open)
        guard moved != named else { return }
        // A git refresh that read the old marker would name the old stand-in again.
        watch.noteWorkspacesChanged()
        workspace.record.requester = moved
        // The folder of a workspace of several repositories is no worktree: its projects' markers name the agent.
        let marked = groups.workspaceGroup(of: workspace)?.members.map(\.worktree) ?? [workspace.path]
        Task {
            for worktree in marked {
                do {
                    try await services.worktrees.setStandIn(moved.standIn, of: worktree)
                } catch {
                    Self.log.error("Writing a marker's stand-in failed", error: error)
                }
            }
            // A list read during the write holds the old marker.
            watch.noteWorkspacesChanged()
        }
    }
}
