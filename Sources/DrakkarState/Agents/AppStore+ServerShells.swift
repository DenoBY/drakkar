import DrakkarCore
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
        guard let place = place(ofAgent: agentID) else { return false }
        let shells = shellsToProbe(of: place.pane)
        guard !shells.isEmpty else { return false }
        // The registry has not listed the agent's process yet.
        guard let pid = place.pane.processID else { return true }
        place.pane.subagents.noteProbed(shells.keys, at: .now)
        let activity = await services.serverProbe.activity(of: shells, under: pid)
        // Re-check after the probe: the agent may work again, its tab may have closed.
        guard let place = self.place(ofAgent: agentID) else { return true }
        let pane = place.pane
        let servers = pane.subagents.noteActivity(
            activity,
            among: shells.keys,
            at: .now,
            settle: serverSettle,
            busyShare: serverBusyShare
        )
        guard !servers.isEmpty else { return true }
        let before = pane.displayStatus
        let wasWaiting = pane.status.isWaiting
        pane.noteServers(servers)
        let turnFailed = wasWaiting && endTurn(of: pane)
        statusChanged(of: pane, in: place.tab, of: place.project, from: before)
        guard wasWaiting, pane.status == .done || turnFailed else { return true }
        // The turn is over, as at a Stop with nothing running.
        place.project.scheduleMergeChecks(after: [place.project.workspace(of: place.tab)])
        if pane.holdingWorkspaces == 0 {
            endDeferredDelete(of: pane, in: place.project, turnFailed: turnFailed)
        }
        return false
    }

    /// The background shells to check for servers, by id, of the agent in `pane`: none unless its turn is
    /// over and it waits.
    private func shellsToProbe(of pane: PaneModel) -> [String: String] {
        guard pane.kind == .claude, pane.exit == nil, pane.status.isWaiting else { return [:] }
        return pane.subagents.shellsToProbe(at: .now, within: serverBindWindow)
    }
}
