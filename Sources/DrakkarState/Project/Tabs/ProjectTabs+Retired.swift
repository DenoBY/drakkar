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
        sessionName = pane.names.shown
        hasTranscript = pane.hasTranscript
        unlaunchedStart = pane.launch.unlaunched
        lastActivity = pane.lastActivity
        generation = pane.generation
    }

    /// The pane again, its agent stopped at `date`: Restart goes on with its session, or runs the start that never ran.
    func restored(stoppedAt date: Date) -> PaneModel {
        let pane = PaneModel(id: id, kind: kind, directory: directory)
        pane.sessionID = sessionID
        pane.names.saved = sessionName
        pane.hasTranscript = hasTranscript
        pane.launch.unlaunched = unlaunchedStart
        pane.lastActivity = lastActivity
        pane.generation = generation
        pane.status = .stopped
        pane.exit = PaneExit(code: 0, date: date)
        return pane
    }
}

extension ProjectTabs {
    /// Closes the tabs in the folders `keys` before a removal of those folders, their agents ended; the agents' panes
    /// are kept under `batch` (``ProjectTabs/retired``), so its Undo or its stop opens them again.
    ///
    /// - Parameters:
    ///   - keys: Normalized paths of the folders that go.
    ///   - batch: The trash batch of the removal, whose Undo gives the agents back.
    func retireTabs(at keys: Set<String>, batch: UUID) {
        let date = Date()
        closeDiffs(ofCopies: keys)
        for tab in model.tabs where keys.contains(PathKey.normalized(tab.workspacePath)) {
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
                retire(retired, batch: batch)
            }
            // While the tab is open: the host finds the agent by its tab, and its terminal is still in the pool.
            for pane in agents {
                app?.agentRunsApp.tellTurn(.retired, of: pane)
                delegate?.endAgent(in: pane)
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
        guard let files = delegate?.files else { return [] }
        return files.unsavedTabs.compactMap { document in
            let copy = PathKey.normalized(document.copy)
            let inside = keys.contains(copy) || nested && keys.contains { PathKey.isStrictlyInside(copy, $0) }
            return inside ? UnsavedFile(id: document.id, copy: document.copy, path: document.path) : nil
        }
    }

    /// Opens again, at the end of the strip, the tabs the removal `batch` closed in the folders `keys`, whose folders
    /// stayed or came back with Undo: their agents are stopped, and Restart brings them back.
    func restoreRetiredTabs(batch: UUID, at keys: Set<String>) {
        let back = takeRetired(batch: batch, at: keys)
        guard !back.isEmpty else { return }
        for retired in back { model.tabs.append(reopen(retired)) }
        app?.inbox.noteAgentStatusChanged()
        app?.scheduleSave()
    }

    private func reopen(_ retired: RetiredTab) -> TabModel {
        // The copy may come back under another spelling of its path, which the tab must match to be its.
        let key = PathKey.normalized(retired.workspacePath)
        let path = model.copies.first { PathKey.normalized($0.path) == key }?.path ?? retired.workspacePath
        let tab = TabModel(workspacePath: path)
        for pane in retired.panes { tab.panes[pane.id] = pane.restored(stoppedAt: retired.date) }
        tab.tree = retired.tree
        tab.focusedPaneID = retired.tree.firstLeaf
        tab.rename(retired.customTitle)
        if retired.inBackground { tab.setOpen(false) }
        return tab
    }
}
