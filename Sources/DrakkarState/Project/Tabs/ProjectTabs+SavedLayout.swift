import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension ProjectTabs {
    /// The terminal tabs to restore on the next launch, by copy: those still to place too.
    func workspaceLayouts() -> [WorkspaceLayout] {
        // Agents' copies and external worktrees too: a tab the user opened there comes back as well.
        var workspaceLayouts: [WorkspaceLayout] = ([model.main] + model.copies).compactMap { workspace in
            let workspaceTabs = model.orderedTabs.filter { $0.workspacePath == workspace.path && $0.content == .panes }
            let tabLayouts: [(UUID, TabLayout)] = workspaceTabs.compactMap { tab in
                tab.savedLayout.map { (tab.id, $0) }
            }
            guard !tabLayouts.isEmpty else { return nil }
            return WorkspaceLayout(
                path: workspace.path,
                tabs: tabLayouts.map(\.1),
                selectedTab: tabLayouts.firstIndex { $0.0 == model.activeTabID }
            )
        }
        let placed = Set(workspaceLayouts.map { PathKey.normalized($0.path) })
        workspaceLayouts += unplacedLayouts.filter { !placed.contains(PathKey.normalized($0.path)) }
        return workspaceLayouts
    }

    /// Opens the saved tabs again, agents resuming their sessions; the tab shown last comes forward.
    ///
    /// - Parameters:
    ///   - layout: The saved tabs.
    ///   - startingPanes: Whether the panes start now; a place whose server does not answer shows its tabs, and its
    ///     panes start once the server answers (``startWaitingPanes()``).
    func restoreTabs(_ layout: ProjectLayout, startingPanes: Bool) {
        var activeCandidate: TabModel?
        for workspaceLayout in layout.workspaces {
            guard let path = delegate?.workspace(at: workspaceLayout.path)?.path else {
                unplacedLayouts.append(workspaceLayout)
                continue
            }
            let restored = reopenTabs(of: workspaceLayout, in: path, startingPanes: startingPanes)
            if workspaceLayout.path == layout.selectedWorkspace, let selected = workspaceLayout.selectedTab,
                restored.indices.contains(selected)
            {
                activeCandidate = restored[selected]
            }
        }
        let commitFile = reopenCommitFiles(layout.commitDiffs ?? [], selected: layout.selectedCommitDiff)
        if let tab = commitFile ?? activeCandidate ?? model.openTabs.first { activate(tab) }
    }

    /// Opens the saved tabs of copies that git lists again; drops those of copies it no longer
    /// lists at all, as their tabs would be for a copy removed while Drakkar was running.
    func placeUnplacedLayouts(listed: Set<String>) {
        let waiting = unplacedLayouts
        guard !waiting.isEmpty else { return }
        unplacedLayouts = []
        for workspaceLayout in waiting {
            if let path = delegate?.workspace(at: workspaceLayout.path)?.path {
                _ = reopenTabs(of: workspaceLayout, in: path)
            } else if listed.contains(PathKey.normalized(workspaceLayout.path)) {
                unplacedLayouts.append(workspaceLayout)
            }
        }
        if unplacedLayouts.count != waiting.count { app?.scheduleSave() }
    }

    /// Opens the tabs of one saved workspace, agents resuming their sessions, or waiting for their server to answer
    /// unless `startingPanes`.
    ///
    /// - Returns: The tabs, in the saved order.
    private func reopenTabs(
        of workspaceLayout: WorkspaceLayout,
        in path: URL,
        startingPanes: Bool = true
    ) -> [TabModel] {
        var restored: [TabModel] = []
        for tabLayout in workspaceLayout.tabs {
            let tab = TabModel(workspacePath: path)
            var panes: [(PaneModel, PaneState)] = []
            tab.tree = PaneTree.restore(tabLayout.content) { state in
                // The agent of a server's session reports with the id of the pane that started it.
                let id = model.isServerPlace ? state.agentID.flatMap(UUID.init(uuidString:)) : nil
                let pane = PaneModel(id: id ?? UUID(), kind: state.kind, directory: state.directory)
                pane.lastActivity = state.lastActivity
                pane.names.saved = state.sessionName
                tab.panes[pane.id] = pane
                panes.append((pane, state))
                return pane.id
            }
            tab.focusedPaneID = tab.tree?.firstLeaf
            tab.rename(tabLayout.title)
            if tabLayout.inBackground == true { tab.setOpen(false) }
            model.tabs.append(tab)
            for (pane, state) in panes {
                pane.isQuietAfterRestore = pane.kind.isAgent
                if startingPanes {
                    programs.startRestored(pane, as: state)
                } else {
                    pane.launch.waiting = state
                }
            }
            restored.append(tab)
        }
        return restored
    }

    /// Starts the panes brought back while the place's server did not answer, as they were saved.
    func startWaitingPanes() {
        for pane in model.tabs.flatMap(\.orderedPanes) {
            guard let state = pane.launch.waiting else { continue }
            pane.launch.waiting = nil
            programs.startRestored(pane, as: state)
        }
    }
}
