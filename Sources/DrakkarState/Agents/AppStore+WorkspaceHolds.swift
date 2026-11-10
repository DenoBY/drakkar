import DrakkarModel
import Foundation

// The workspaces an agent created hold it: this Mac's host counts them (`children`), as a server's counts its own, and
// the window takes each count (``AppStore/take(_:ofAgent:)``), ends the agents' turns as the host does and follows
// their sessions in the workspaces' markers.
extension AppStore {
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
    func endTurn(of pane: PaneModel) -> TurnOutcome {
        guard pane.displayStatus == .done else { return .goesOn }
        return pane.changeTurn { $0.endTurn(now: now()) }
    }

    /// Runs the Delete the agent in `pane` deferred to the end of its turn when `step` says the turn is over, or drops
    /// it when the turn ended otherwise, such as in error because a workspace it created failed: the agent's task is
    /// not finished, and the workspace it merged stays for the user.
    ///
    /// The drop happens at once, with the error it follows: no one sees the agent in error with its deletion still
    /// waiting.
    func follow(_ step: DeferredDeleteStep, ofDeferredDeleteOf pane: PaneModel, in project: ProjectStore) {
        guard let review = project.review, review.deferredDeletes[pane.agentID] != nil else { return }
        let agentID = pane.agentID
        switch step {
        case .waits: break
        case .runs: Task { await review.runDeferredDelete(afterTurnOf: agentID) }
        case .drops: review.dropDeferredDelete(of: agentID)
        }
    }

    /// Moves the workspaces the agent in `pane` created, and the backlog tasks it works on, onto its new session.
    ///
    /// `/clear`, `/resume` or a fork of a session that runs elsewhere started it in the pane instead of
    /// `old`: after a relaunch the pane has a new id, and only the session it resumes finds the agent its
    /// children hold. A workspace
    /// still being created follows once it is made (``ProjectStore/followRequesterSession(of:)``).
    ///
    /// A child already moved to this pane's id follows it whatever its session; one on `old` follows
    /// unless another agent is on `old` too, or its marker's pane is still open.
    func followSession(of pane: PaneModel, from old: String) {
        guard let session = pane.sessionID, session != old else { return }
        // It creates no workspaces and has no backlog: only its history follows.
        if pane === scratch.pane {
            scratch.followSession(of: pane)
            return
        }
        // It creates no workspaces and has no backlog either, and its item names the pane, not the session.
        if inboxPanes.item(of: pane) != nil { return }
        let agents = projects.flatMap(\.tabs).flatMap(\.orderedPanes).filter {
            $0.kind.isAgent && $0.retirement == nil
        }
        let sharesOld = agents.contains { $0 !== pane && $0.sessionID == old }
        for project in projects {
            project.recordWorkspaceEvent(.sessionMoved(pane: pane.id, from: sharesOld ? nil : old, to: session))
            for workspace in project.workspaces where workspace.createdBy == .agent {
                let named = workspace.requester
                let follows =
                    named.pane == pane.agentID
                    || (named.session == old && !sharesOld && !agents.contains { $0.agentID == named.pane })
                guard follows, named != AgentRequester(pane: pane.agentID, session: session) else { continue }
                project.setRequester(of: workspace, pane: pane.agentID, session: session)
            }
        }
    }
}

extension ProjectStore {
    /// Moves `workspace`, an agent's child just made, onto the session its agent is on now: its marker names
    /// the one the agent asked on, and `/clear` or a fork may have started another while it was created.
    func followRequesterSession(of workspace: WorkspaceModel) {
        let named = workspace.requester
        let agents = app?.projects.flatMap(\.tabs).flatMap(\.orderedPanes) ?? tabs.flatMap(\.orderedPanes)
        guard workspace.createdBy == .agent, let paneID = named.pane,
            let agent = agents.first(where: { $0.agentID == paneID && $0.kind.isAgent && $0.retirement == nil }),
            let session = agent.sessionID, session != named.session
        else { return }
        setRequester(of: workspace, pane: paneID, session: session)
    }

    /// Names the agent in pane `pane` on session `session` as the one that asked for `workspace`, in the
    /// model and in its marker; a marker that cannot be written costs only the wait after a relaunch, and
    /// is logged.
    func setRequester(of workspace: WorkspaceModel, pane: String, session: String) {
        // A git refresh that read the old marker would name the old session again.
        workspaceGeneration += 1
        workspace.requester = AgentRequester(pane: pane, session: session)
        Task {
            do {
                try await services.worktrees.setRequester(paneID: pane, sessionID: session, of: workspace.path)
            } catch {
                Self.log.error("Writing a marker's requester failed: \(String(describing: error), privacy: .private)")
            }
            // A list read during the write holds the old marker.
            workspaceGeneration += 1
        }
    }
}
