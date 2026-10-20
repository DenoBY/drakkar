import DrakkarCore
import DrakkarServices
import Foundation

extension ProjectStore {
    // MARK: - Retired tabs

    /// Takes the tabs in the folders `keys` from a removal of those folders: a tab with an agent keeps
    /// every agent pane with its last screen under a retirement that names the tab's own copy, its other
    /// panes close; any other tab closes.
    ///
    /// The agents end, as their folders are about to go. A tab retired before, which a later copy at the
    /// same path does not own, stays as it is.
    ///
    /// - Parameters:
    ///   - keys: Normalized paths of the folders that go.
    ///   - mergedInto: Where the removed copy was merged first; `nil` for a Delete without a merge.
    /// - Returns: The panes retired.
    @discardableResult
    func retireTabs(at keys: Set<String>, mergedInto: MergeTarget?) -> [PaneModel] {
        let date = Date()
        var retired: [PaneModel] = []
        for tab in tabs where keys.contains(PathKey.normalized(tab.workspacePath)) && tab.retirement == nil {
            let agents = tab.content == .panes ? tab.orderedPanes.filter { $0.kind == .claude } : []
            guard !agents.isEmpty else {
                removeTab(tab)
                continue
            }
            let key = PathKey.normalized(tab.workspacePath)
            let name = copies.first { PathKey.normalized($0.path) == key }?.name ?? tab.workspacePath.lastPathComponent
            retire(agents, in: tab, as: PaneRetirement(workspace: name, mergedInto: mergedInto, date: date))
            retired += agents
        }
        return retired
    }

    /// Keeps `agents` in `tab` under `retirement` with their last screens; the tab's other panes close
    /// with the folder.
    ///
    /// Nothing runs in the folder again: no Restart, no shell, and the tab is not saved for the next
    /// launch. Resume carries a conversation on in another folder.
    private func retire(_ agents: [PaneModel], in tab: TabModel, as retirement: PaneRetirement) {
        for other in tab.orderedPanes where !agents.contains(where: { $0 === other }) {
            dropQuestions(aboutPane: other.id)
            app?.agentsStopped([other])
            review?.dropDeferredDelete(of: other.agentID, tells: false)
            _ = tab.remove(other.id)
        }
        app?.agentsStopped(agents)
        for pane in agents {
            review?.dropDeferredDelete(of: pane.agentID, tells: false)
            pane.retirement = retirement
            pane.claudeStatus = nil
            app?.reviews?.endAgent?(self, pane)
        }
        if !agents.contains(where: { $0.id == tab.focusedPaneID }) { tab.focusedPaneID = agents.first?.id }
        if lastTabIDs[tab.workspacePath] == tab.id { lastTabIDs[tab.workspacePath] = nil }
        app?.scheduleSave()
    }

    /// Gives the retired tabs in the folders `keys` back to their copy, whose folder stayed or came back
    /// with Undo: each agent is a stopped claude there, which Restart brings back.
    func restoreRetiredTabs(at keys: Set<String>) {
        for tab in tabs where keys.contains(PathKey.normalized(tab.workspacePath)) {
            // The copy may come back under another spelling of its path, which the tab must match to be its.
            let key = PathKey.normalized(tab.workspacePath)
            if let copy = copies.first(where: { PathKey.normalized($0.path) == key }), copy.path != tab.workspacePath {
                tab.workspacePath = copy.path
            }
            for pane in tab.orderedPanes {
                guard let retirement = pane.retirement else { continue }
                pane.retirement = nil
                pane.isStarting = false
                pane.status = .stopped
                // Its process may not have reported its end yet; the strip shows when it was stopped.
                if pane.exit == nil { pane.exit = PaneExit(code: 0, date: retirement.date) }
            }
        }
        app?.scheduleSave()
    }

    // MARK: - Resume

    /// Resumes a retired agent's conversation in its own pane and tab: the same session in the folder its
    /// copy merged into, or the main checkout when that one is gone or there was no merge.
    ///
    /// The session's transcript moves to the agent's place for that folder first. When it is not found
    /// or `claude` is not, the pane stays retired and a notice says why. Afterwards the tab belongs to
    /// that folder.
    package func resumeRetired(_ pane: PaneModel) async {
        guard let retirement = pane.retirement, let tab = tab(of: pane) else { return }
        let folder = resumeFolder(of: tab, after: retirement)
        if case .notFound = await services.claudeLocator.locate(configuredPath: app?.settings.claudePath) {
            notice = .failure(title: "Not resumed", detail: "claude was not found.")
            return
        }
        guard let session = pane.sessionID else {
            notice = .failure(title: "Not resumed", detail: SessionStoreError.transcriptNotFound.message)
            return
        }
        do {
            try await services.sessions.moveTranscript(of: session, from: pane.directory, to: folder)
        } catch {
            notice = .failure(title: "Not resumed", detail: error.message)
            return
        }
        // Re-check after await: the tab may have closed, or this pane resumed already.
        guard pane.retirement == retirement, self.tab(of: pane) === tab else { return }
        let title = title(of: tab)
        pane.retirement = nil
        pane.directory = folder
        tab.workspacePath = folder
        // The tab keeps its name in its new folder.
        if tab.customTitle == nil, self.title(of: tab) != title { tab.rename(title) }
        pane.kind = .claude
        launch(pane, start: .resume(sessionID: session))
        app?.scheduleSave()
    }

    /// The folder a retired agent of `tab` resumes in: the one another agent of the tab resumed in, the
    /// parent workspace its copy merged into while that is listed, else the main checkout.
    private func resumeFolder(of tab: TabModel, after retirement: PaneRetirement) -> URL {
        if tab.orderedPanes.contains(where: { $0.retirement == nil }), let resumed = workspace(at: tab.workspacePath) {
            return resumed.path
        }
        guard let target = retirement.mergedInto, target.isParent else { return main.path }
        let key = PathKey.normalized(target.folder)
        return workspaces.first { PathKey.normalized($0.path) == key && $0.availability == .present }?.path ?? main.path
    }
}

extension AppStore {
    /// Gives back the retired tabs of `folders` that are on disk: a removal stopped before them, or Undo
    /// brought them back.
    func restoreRetiredTabs(in folders: [URL]) {
        let present = Set(folders.filter { services.files.kind(of: $0) == .folder }.map(PathKey.normalized))
        guard !present.isEmpty else { return }
        for project in projects {
            project.restoreRetiredTabs(at: present)
        }
    }
}
