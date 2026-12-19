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
    /// Closes the tabs in the folders `keys` before a removal of those folders, their agents ended; the agents' panes
    /// are kept under `batch` (``retiredTabs``), so its Undo or its stop opens them again.
    ///
    /// - Parameters:
    ///   - keys: Normalized paths of the folders that go.
    ///   - batch: The trash batch of the removal, whose Undo gives the agents back.
    func retireTabs(at keys: Set<String>, batch: UUID) {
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
                app?.reviews?.delegate?.endAgent(in: pane, of: self)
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
            let inside = keys.contains(copy) || nested && keys.contains { PathKey.isStrictlyInside(copy, $0) }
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

    /// Forgets the tabs the removal `batch` closed in the folders `keys` that are gone, unless `undone` says Undo of
    /// the batch brings back the tab's folder.
    func forgetLostRetiredTabs(of batch: UUID, in keys: Set<String>, undone: (URL) -> Bool) {
        guard let retired = retiredTabs[batch], !keys.isEmpty else { return }
        let left = retired.filter { !Self.isInside($0.workspacePath, anyOf: keys) || undone($0.workspacePath) }
        retiredTabs[batch] = left.isEmpty ? nil : left
    }

    /// True when the removal `batch` closed tabs of agents in `folder` or inside it.
    func hasRetiredTabs(of batch: UUID, in folder: URL) -> Bool {
        let key = PathKey.normalized(folder)
        return retiredTabs[batch]?.contains { Self.isInside($0.workspacePath, anyOf: [key]) } == true
    }

    /// True when a removal closed the tab of the pane `id`, and its Undo or its stop may open it again.
    func keepsRetiredPane(_ id: UUID) -> Bool {
        retiredTabs.values.contains { $0.contains { $0.panes.contains { $0.id == id } } }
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
        return keys.contains { PathKey.isWithin(path, $0) }
    }
}

extension AppStore {
    /// How many files open in the editor in the copies at the normalized paths `keys` have edits not on disk, beyond
    /// the `agreed` ones a removal's dialog listed: a removal would lose them.
    func unsavedCount(at keys: Set<String>, agreed: Set<UUID>) -> Int {
        allStores.flatMap { $0.unsavedFiles(at: keys) }.filter { !agreed.contains($0.id) }.count
    }

    /// Opens again the tabs the removal `batch` closed in those of `folders` that are on disk.
    ///
    /// The removal stopped before them, or Undo brought them back. Those of the others go, unless the batch's Undo
    /// brings them back.
    func restoreRetiredTabs(batch: UUID, in folders: [URL]) async {
        for store in retiredTabStores {
            var asked: Set<String> = []
            var present: Set<String> = []
            // Each store asks its own machine: a server's place has its folders there.
            for folder in folders where store.hasRetiredTabs(of: batch, in: folder) {
                asked.insert(PathKey.normalized(folder))
                if await store.services.files.isFolder(folder) == true { present.insert(PathKey.normalized(folder)) }
            }
            // Re-check after await: another restore may have opened them meanwhile, which took them, or the project
            // may have closed.
            guard !store.isClosed else { continue }
            store.restoreRetiredTabs(batch: batch, at: present)
            store.forgetLostRetiredTabs(of: batch, in: asked.subtracting(present)) { trash.bringsBack($0, of: batch) }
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
