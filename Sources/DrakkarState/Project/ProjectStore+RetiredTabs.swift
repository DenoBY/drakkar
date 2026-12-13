import DrakkarModel
import DrakkarServices
import Foundation

/// A tab of agents a removal of its copy closed, as the removal's Undo, or its stop, opens it again.
struct RetiredTab {
    /// The tab's copy, as its path was spelled then.
    var workspacePath: URL
    /// Its agents' panes as they were placed; the tab's other panes are left out.
    var tree: PaneTree
    var customTitle: String?
    var inBackground: Bool
    var panes: [RetiredPane]
    /// When the removal closed it: its agents stopped then.
    var date: Date
}

/// An agent's pane in a ``RetiredTab``.
struct RetiredPane {
    /// The pane's id, which the agent's workspaces and the host's holds name it by.
    var id: UUID
    var kind: AgentKind
    var directory: URL
    var sessionID: String?
    var sessionName: String?
    var hasTranscript: Bool
    var unlaunchedStart: AgentStart?
    var lastActivity: Date?
    /// The pane's process count: Restart starts past it, never in the hung-up terminal kept for the old pane.
    var generation: Int

    init(_ pane: PaneModel) {
        id = pane.id
        kind = pane.kind
        directory = pane.directory
        sessionID = pane.sessionID
        sessionName = pane.sessionName
        hasTranscript = pane.hasTranscript
        unlaunchedStart = pane.unlaunchedStart
        lastActivity = pane.lastActivity
        generation = pane.generation
    }

    /// The pane again, its agent stopped at `date`: Restart goes on with its session, or runs the start that never ran.
    func restored(stoppedAt date: Date) -> PaneModel {
        let pane = PaneModel(id: id, kind: kind, directory: directory)
        pane.sessionID = sessionID
        pane.savedName = sessionName
        pane.hasTranscript = hasTranscript
        pane.unlaunchedStart = unlaunchedStart
        pane.lastActivity = lastActivity
        pane.generation = generation
        pane.status = .stopped
        pane.exit = PaneExit(code: 0, date: date)
        return pane
    }
}

extension ProjectStore {
    // MARK: - Retired tabs

    /// How long Resume waits for a retired agent's old process to end: it was hung up, and its terminal
    /// kills it 5 s later.
    static let retiredExitWait: Duration = .seconds(8)

    /// Closes the tabs in the folders `keys` before a removal of those folders, their agents ended; the agents' panes
    /// are kept under `batch` (``retiredTabs``), so its Undo or its stop opens them again.
    ///
    /// - Parameters:
    ///   - keys: Normalized paths of the folders that go.
    ///   - mergedInto: Where the removed copy was merged first; `nil` for a Delete without a merge.
    ///   - batch: The trash batch of the removal, whose Undo gives the agents back.
    func retireTabs(at keys: Set<String>, mergedInto: MergeTarget?, batch: UUID) {
        let date = Date()
        for tab in tabs where keys.contains(PathKey.normalized(tab.workspacePath)) {
            let panes = tab.content == .panes ? tab.orderedPanes : []
            let agents = panes.filter(\.kind.isAgent)
            let others = panes.filter { !$0.kind.isAgent }
            if !agents.isEmpty, let tree = others.reduce(tab.tree, { $0?.removing($1.id) }) {
                let retired = RetiredTab(
                    workspacePath: tab.workspacePath,
                    tree: tree,
                    customTitle: tab.customTitle,
                    inBackground: !tab.isOpen,
                    panes: agents.map(RetiredPane.init),
                    date: date
                )
                retiredTabs[batch, default: []].append(retired)
            }
            // While the tab is open: the host finds the agent by its tab, and its terminal is still in the pool.
            for pane in agents {
                app?.tellTurn(.retired, of: pane)
                app?.reviews?.endAgent?(self, pane)
            }
            removeTab(tab)
        }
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

    /// Opens again, at the end of the strip, the tabs the removal `batch` closed in the folders `keys`, whose folders
    /// stayed or came back with Undo: their agents are stopped, and Restart brings them back.
    func restoreRetiredTabs(batch: UUID, at keys: Set<String>) {
        let retired = retiredTabs[batch] ?? []
        let back = retired.filter { Self.isInside($0.workspacePath, anyOf: keys) }
        guard !back.isEmpty else { return }
        let left = retired.filter { !Self.isInside($0.workspacePath, anyOf: keys) }
        retiredTabs[batch] = left.isEmpty ? nil : left
        for retired in back { tabs.append(reopen(retired)) }
        app?.inbox.noteAgentStatusChanged()
        app?.scheduleSave()
    }

    /// True when the removal `batch` closed tabs of agents in `folder` or inside it.
    func hasRetiredTabs(of batch: UUID, in folder: URL) -> Bool {
        let key = PathKey.normalized(folder)
        return retiredTabs[batch]?.contains { Self.isInside($0.workspacePath, anyOf: [key]) } == true
    }

    private func reopen(_ retired: RetiredTab) -> TabModel {
        // The copy may come back under another spelling of its path, which the tab must match to be its.
        let key = PathKey.normalized(retired.workspacePath)
        let path = copies.first { PathKey.normalized($0.path) == key }?.path ?? retired.workspacePath
        let tab = TabModel(workspacePath: path)
        for pane in retired.panes { tab.panes[pane.id] = pane.restored(stoppedAt: retired.date) }
        tab.tree = retired.tree
        tab.focusedPaneID = retired.tree.firstLeaf
        tab.rename(retired.customTitle)
        if retired.inBackground { tab.setOpen(false) }
        return tab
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
        pane.retirement = nil
        pane.directory = folder
        tab.workspacePath = folder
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

    /// Opens again the tabs the removal `batch` closed in those of `folders` that are on disk: the removal stopped
    /// before them, or Undo brought them back.
    func restoreRetiredTabs(batch: UUID, in folders: [URL]) async {
        for store in retiredTabStores {
            var present: Set<String> = []
            // Each store asks its own machine: a server's place has its folders there.
            for folder in folders where store.hasRetiredTabs(of: batch, in: folder) {
                if await store.services.files.isFolder(folder) == true { present.insert(PathKey.normalized(folder)) }
            }
            // Re-check after await: another restore may have opened them meanwhile, which took them.
            store.restoreRetiredTabs(batch: batch, at: present)
        }
    }

    /// Forgets the tabs the removal `batch` closed: its Undo is over.
    func forgetRetiredTabs(of batch: UUID) {
        for store in retiredTabStores { store.retiredTabs[batch] = nil }
    }

    /// The stores whose tabs a removal closes, each once: those of this Mac's projects and of the servers' places.
    private var retiredTabStores: [ProjectStore] {
        var seen: Set<ObjectIdentifier> = []
        return (allStores + placeStores).filter { seen.insert(ObjectIdentifier($0)).inserted }
    }
}
