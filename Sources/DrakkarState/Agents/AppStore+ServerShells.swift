import Foundation

extension AppStore {
    /// Checks the background shells of the agent in `pane` for servers while its turn is over and it
    /// waits for them; a shell found to serve is not waited for any more (``PaneModel/noteServers(_:)``).
    ///
    /// A server binds its port a few seconds after it starts, often after the agent's `Stop`, so the check
    /// repeats every ``serverProbeInterval`` until the agent works again, no shell is left to check (each
    /// is checked for ``serverBindWindow``, and while it listens), or its tab closes. A shell serves once it
    /// has listened for ``serverSettle`` with its processes using less than ``serverBusyShare``: a check whose
    /// tests serve for a while works all along.
    func watchServerShells(of pane: PaneModel) {
        guard !shellsToProbe(of: pane).isEmpty, serverProbedPanes.insert(pane.id).inserted else { return }
        let agentID = pane.agentID
        let paneID = pane.id
        Task { [weak self] in
            while await self?.probeServerShells(ofAgent: agentID) == true {
                guard let interval = self?.serverProbeInterval else { break }
                try? await Task.sleep(for: interval)
            }
            self?.serverProbedPanes.remove(paneID)
        }
    }

    /// Checks the shells of agent `agentID` once.
    ///
    /// - Returns: True while there is more to check.
    private func probeServerShells(ofAgent agentID: String) async -> Bool {
        guard let agent = runningAgent(agentID) else { return false }
        let shells = shellsToProbe(of: agent.pane)
        guard !shells.isEmpty else { return false }
        // The registry has not listed the agent's process yet.
        guard let pid = agent.pane.processID else { return true }
        agent.pane.subagents.noteProbed(shells.keys, at: serverProbeNow())
        let activity = await services.serverProbe.activity(of: shells, under: pid)
        // Re-check after the probe: the agent may work again, its tab may have closed.
        guard let agent = runningAgent(agentID) else { return true }
        let pane = agent.pane
        let servers = pane.subagents.noteActivity(
            activity,
            among: shells.keys,
            at: serverProbeNow(),
            settle: serverSettle,
            busyShare: serverBusyShare
        )
        guard !servers.isEmpty else { return true }
        let before = pane.displayStatus
        let wasWaiting = pane.status.isWaiting
        pane.noteServers(servers)
        let outcome = wasWaiting ? endTurn(of: pane) : .goesOn
        statusChanged(of: agent, from: before)
        // At the usage limit or in error, the turn is over though the agent is not done.
        guard wasWaiting, pane.status == .done || outcome != .goesOn else { return true }
        // The turn is over, as at a Stop with nothing running.
        if let place = agent.place {
            place.project.scheduleMergeChecks(after: [place.project.workspace(of: place.tab)])
            if pane.holdingWorkspaces == 0 {
                endDeferredDelete(of: pane, in: place.project, turnFailed: outcome == .error)
            }
        }
        return false
    }

    /// The background shells to check for servers, by id, of the agent in `pane`: none unless its turn is
    /// over and it waits.
    private func shellsToProbe(of pane: PaneModel) -> [String: String] {
        guard pane.kind.isAgent, pane.exit == nil, pane.status.isWaiting else { return [:] }
        return pane.subagents.shellsToProbe(at: serverProbeNow(), within: serverBindWindow)
    }
}
