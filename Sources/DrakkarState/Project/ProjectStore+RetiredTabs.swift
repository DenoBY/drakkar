import DrakkarModel
import DrakkarServices
import Foundation

extension ProjectStore {
    // MARK: - Retired tabs

    /// How long Resume waits for a retired agent's old process to end: it was hung up, and its terminal
    /// kills it 5 s later.
    static let retiredExitWait: Duration = .seconds(8)

    /// Takes the tabs in the folders `keys` from a removal of those folders: every agent there that runs
    /// keeps its last screen under a retirement that names the tab's own copy, the tab's other panes
    /// close; a tab without an agent closes.
    ///
    /// The agents end, as their folders are about to go. An agent retired by an earlier removal keeps
    /// its retirement, and a tab retired before, which a later copy at the same path does not own, stays
    /// as it is.
    ///
    /// - Parameters:
    ///   - keys: Normalized paths of the folders that go.
    ///   - mergedInto: Where the removed copy was merged first; `nil` for a Delete without a merge.
    ///   - batch: The trash batch of the removal, whose Undo gives the agents back.
    /// - Returns: The panes retired.
    @discardableResult
    func retireTabs(at keys: Set<String>, mergedInto: MergeTarget?, batch: UUID) -> [PaneModel] {
        let date = Date()
        var retired: [PaneModel] = []
        for tab in tabs where keys.contains(PathKey.normalized(tab.workspacePath)) && tab.retirement == nil {
            let panes = tab.content == .panes ? tab.orderedPanes : []
            guard panes.contains(where: { $0.kind.isAgent }) else {
                removeTab(tab)
                continue
            }
            let key = PathKey.normalized(tab.workspacePath)
            let name = copies.first { PathKey.normalized($0.path) == key }?.name ?? tab.workspacePath.lastPathComponent
            let agents = panes.filter { $0.kind.isAgent && $0.retirement == nil }
            let retirement = PaneRetirement(workspace: name, mergedInto: mergedInto, date: date, batch: batch)
            retire(agents, in: tab, as: retirement)
            retired += agents
        }
        return retired
    }

    /// The files open in the editor with edits not on disk in the copies at the normalized paths `keys`: their tabs
    /// close with those copies, edits and all.
    ///
    /// - Parameters:
    ///   - keys: Normalized paths of the copies.
    ///   - nested: True to take the copies inside them too.
    /// - Returns: The files, in the order of their tabs.
    func unsavedFiles(at keys: Set<String>, nested: Bool = false) -> [UnsavedFile] {
        guard let files else { return [] }
        return files.unsavedTabs.compactMap { document in
            let copy = PathKey.normalized(document.copy)
            let inside = keys.contains(copy) || nested && keys.contains { copy.hasPrefix($0 + "/") }
            return inside ? UnsavedFile(id: document.id, copy: document.copy, path: document.path) : nil
        }
    }

    /// Keeps `agents` in `tab` under `retirement` with their last screens; the tab's panes that are not
    /// agents close with the folder.
    ///
    /// Nothing runs in the folder again: no Restart, no shell, and the tab is not saved for the next
    /// launch. Resume carries a conversation on in another folder.
    private func retire(_ agents: [PaneModel], in tab: TabModel, as retirement: PaneRetirement) {
        for other in tab.orderedPanes where !other.kind.isAgent {
            dropQuestions(aboutPane: other.id)
            app?.agentsStopped([other])
            review?.forgetDeferredDelete(of: other.agentID)
            _ = tab.remove(other.id)
        }
        app?.agentsStopped(agents)
        for pane in agents {
            review?.forgetDeferredDelete(of: pane.agentID)
            pane.retirement = retirement
            app?.tellTurn(.retired, of: pane)
            pane.usage = nil
            app?.reviews?.endAgent?(self, pane)
        }
        if tab.focusedPaneID.flatMap({ tab.panes[$0] }) == nil { tab.focusedPaneID = tab.orderedPanes.first?.id }
        // The strip says what happened; a ring there would point at no row of the sidebar, and neither
        // would the Dock badge or a notice.
        markSeen(tab)
        app?.forgetNotifications(of: tab)
        if lastTabIDs[tab.workspacePath] == tab.id { lastTabIDs[tab.workspacePath] = nil }
        app?.scheduleSave()
    }

    /// Gives back the agents the removal `batch` retired in the folders `keys`, whose folders stayed or
    /// came back with Undo: each is a stopped agent there, which Restart brings back.
    func restoreRetiredTabs(batch: UUID, at keys: Set<String>) {
        for tab in tabs {
            let restored = tab.orderedPanes.filter { pane in
                pane.retirement?.batch == batch && Self.isInside(pane.directory, anyOf: keys)
            }
            guard !restored.isEmpty else { continue }
            // The copy may come back under another spelling of its path, which the tab must match to be its.
            let key = PathKey.normalized(tab.workspacePath)
            if let copy = copies.first(where: { PathKey.normalized($0.path) == key }), copy.path != tab.workspacePath {
                tab.workspacePath = copy.path
            }
            for pane in restored {
                guard let retirement = pane.retirement else { continue }
                pane.retirement = nil
                pane.isStarting = false
                pane.status = .stopped
                // Its process may not have reported its end yet; the strip shows when it was stopped.
                if pane.exit == nil { pane.exit = PaneExit(code: 0, date: retirement.date) }
            }
        }
        app?.inbox.noteAgentStatusChanged()
        app?.scheduleSave()
    }

    /// True when `folder` is one of the folders `keys` or inside one.
    private static func isInside(_ folder: URL, anyOf keys: Set<String>) -> Bool {
        let path = PathKey.normalized(folder)
        return keys.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    // MARK: - Resume

    /// Resumes a retired agent's conversation in its own pane and tab.
    ///
    /// The same session goes on (resumed) in the folder its copy merged into, or the main
    /// checkout when that one is gone or there was no merge. The agent's sessions are found from any
    /// folder, so the transcript stays where it is.
    ///
    /// The old process ends first: two processes must not write one transcript. When the transcript is not
    /// found, the agent's program is not, the old one does not end or the folder went meanwhile, the pane stays
    /// retired and a notice says why. Afterwards the tab belongs to that folder.
    package func resumeRetired(_ pane: PaneModel) async {
        guard let retirement = pane.retirement, tab(of: pane) != nil else { return }
        var found: Bool? = false
        if let session = pane.sessionID { found = await services.sessions.hasTranscript(ofSession: session) }
        guard found == true, let session = pane.sessionID else {
            let detail =
                found == nil
                ? "Not connected — couldn't find this conversation's transcript. Try again."
                : "The transcript of this conversation was not found."
            notice = .failure(title: "Not resumed", detail: detail)
            return
        }
        let locator = services.adapters[pane.kind]?.locator
        guard case .found = await locator?.locate(configuredPath: app?.settings.agentPaths[pane.kind]) else {
            notice = .failure(title: "Not resumed", detail: "\(pane.kind.name) was not found.")
            return
        }
        guard await oldAgentEnded(pane) else {
            notice = .failure(title: "Not resumed", detail: "Its \(pane.kind.name) has not ended yet. Try again.")
            return
        }
        // Re-check after await: the tab may have closed, this pane resumed already, or the folder gone.
        guard pane.retirement == retirement, let tab = tab(of: pane) else { return }
        let folder = resumeFolder(of: tab, after: retirement)
        if let problem = await problem(ofResumeFolder: folder) {
            notice = .failure(title: "Not resumed", detail: problem)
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
        if !pane.kind.isAgent { pane.kind = .defaultAgent }
        launch(pane, start: .resume(sessionID: session))
        app?.scheduleSave()
    }

    /// Waits, at most ``retiredExitWait``, until the pane's old agent has ended; true when it has or
    /// never ran.
    private func oldAgentEnded(_ pane: PaneModel) async -> Bool {
        let deadline = ContinuousClock.now + Self.retiredExitWait
        // The terminal reports the end through `paneExited`; nothing else announces it.
        while pane.command != nil, pane.exit == nil {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// Why the agent cannot resume in `folder`: it is gone, or its machine cannot tell; `nil` when it is there.
    private func problem(ofResumeFolder folder: URL) async -> String? {
        switch await services.files.isFolder(folder) {
        case true?: nil
        case false?: "The folder to resume in is gone."
        case nil: "Not connected — couldn't find the folder to resume in. Try again."
        }
    }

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
    /// Why a removal of the copies at the normalized paths `keys` keeps them: files open in the editor there have edits
    /// not on disk, beyond the `agreed` ones its dialog listed; `nil` when it loses none.
    func unsavedRefusal(at keys: Set<String>, agreed: Set<UUID> = []) -> String? {
        let count = allStores.flatMap { $0.unsavedFiles(at: keys) }.filter { !agreed.contains($0.id) }.count
        guard count > 0 else { return nil }
        return "It has " + ReviewNaming.plural(count, "unsaved file", "unsaved files") + "."
    }

    /// Gives back the agents the removal `batch` retired in those of `folders` that are on disk: the
    /// removal stopped before them, or Undo brought them back.
    func restoreRetiredTabs(batch: UUID, in folders: [URL]) async {
        var present: Set<String> = []
        for folder in folders where await services.files.isFolder(folder) == true {
            present.insert(PathKey.normalized(folder))
        }
        guard !present.isEmpty else { return }
        // Re-check after await: the projects are taken as they are now.
        for project in projects {
            project.restoreRetiredTabs(batch: batch, at: present)
        }
    }
}
