import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

extension ProjectStore {
    /// The tabs and panes to restore on the next launch.
    func layout() -> ProjectLayout {
        if let layoutToRestore { return layoutToRestore }
        // Agents' copies and external worktrees too: a tab the user opened there comes back as well.
        var workspaceLayouts: [WorkspaceLayout] = ([main] + copies).compactMap { workspace in
            let workspaceTabs = orderedTabs.filter { $0.workspacePath == workspace.path && $0.content == .panes }
            let tabLayouts: [(UUID, TabLayout)] = workspaceTabs.compactMap { tab in
                tab.savedLayout.map { (tab.id, $0) }
            }
            guard !tabLayouts.isEmpty else { return nil }
            return WorkspaceLayout(
                path: workspace.path,
                tabs: tabLayouts.map(\.1),
                selectedTab: tabLayouts.firstIndex { $0.0 == activeTabID }
            )
        }
        let placed = Set(workspaceLayouts.map { PathKey.normalized($0.path) })
        workspaceLayouts += unplacedLayouts.filter { !placed.contains(PathKey.normalized($0.path)) }
        let commitFiles = commitFileLayouts
        return ProjectLayout(
            root: project.root,
            workspaces: workspaceLayouts,
            selectedWorkspace: activeTab.map(\.workspacePath),
            mode: mode.rawValue,
            review: reviewPosition,
            backlogCardWidth: backlogCardWidth,
            places: placeLayouts(),
            // A server's place on show, or the one still waiting to be shown again.
            shownPlace: home == nil ? (shownPlace?.place.hostId ?? placeToShow)?.rawValue : nil,
            commitDiffs: commitFiles.tabs.isEmpty ? nil : commitFiles.tabs,
            selectedCommitDiff: commitFiles.selected
        )
    }

    /// The tabs of the project's places on servers: those of their stores, and those still waiting for theirs.
    private func placeLayouts() -> [PlaceLayout]? {
        guard home == nil else { return nil }
        let open = placeStores.map { store in
            let layout = store.layout()
            return PlaceLayout(
                hostId: store.place.hostId.rawValue,
                root: store.project.root,
                workspaces: layout.workspaces,
                commitDiffs: layout.commitDiffs,
                selectedCommitDiff: layout.selectedCommitDiff
            )
        }
        let made = Set(open.map { PathKey.normalized($0.root) + "@" + $0.hostId })
        let waiting = pendingPlaceLayouts.filter { !made.contains(PathKey.normalized($0.root) + "@" + $0.hostId) }
        let layouts = (open + waiting).filter { !$0.workspaces.isEmpty || $0.commitDiffs?.isEmpty == false }
        return layouts.isEmpty ? nil : layouts
    }

    /// Takes the saved tabs of the place on `host` at `root`, for its store to open once it reads the place.
    func takePlaceLayout(on host: HostID, at root: URL) -> ProjectLayout? {
        let key = PathKey.normalized(root)
        guard
            let index = pendingPlaceLayouts.firstIndex(where: {
                $0.hostId == host.rawValue && PathKey.normalized($0.root) == key
            })
        else { return nil }
        let saved = pendingPlaceLayouts.remove(at: index)
        return ProjectLayout(
            root: root,
            workspaces: saved.workspaces,
            commitDiffs: saved.commitDiffs,
            selectedCommitDiff: saved.selectedCommitDiff
        )
    }

    /// Opens the saved tabs again, agents resuming their sessions, and the saved mode; a project
    /// left without tabs shows the empty state, where the user picks a shell or an agent himself.
    ///
    /// Only terminal tabs were ever saved, so a Review tab of an older Drakkar never comes back:
    /// Review is a mode now, restored from `mode` and `review`.
    ///
    /// - Parameters:
    ///   - layout: The saved tabs and mode.
    ///   - startingPanes: Whether the panes start now; a place whose server does not answer shows its tabs, and its
    ///     panes start once the server answers (``startWaitingPanes()``).
    func restore(_ layout: ProjectLayout, startingPanes: Bool = true) {
        layoutToRestore = nil
        // Unless a server answered while the project loaded, and its place took its tabs already.
        if home == nil, placeStores.isEmpty { pendingPlaceLayouts = layout.places ?? [] }
        if home == nil, shownPlace == nil, let shown = layout.shownPlace { placeToShow = HostID(rawValue: shown) }
        restoreTabs(layout, startingPanes: startingPanes)
        reviewPosition = layout.review
        backlogCardWidth = layout.backlogCardWidth
        // After the tabs: activating one switches to Workspaces.
        show(layout.mode.flatMap(WorkMode.init(rawValue:)) ?? .workspaces)
        // In that mode: the place takes the mode of the one on show.
        app?.showWaitingPlace(of: self)
    }

    private func restoreTabs(_ layout: ProjectLayout, startingPanes: Bool) {
        var activeCandidate: TabModel?
        for workspaceLayout in layout.workspaces {
            guard let path = workspace(at: workspaceLayout.path)?.path else {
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
        if let tab = commitFile ?? activeCandidate ?? openTabs.first { activate(tab) }
    }

    /// Opens the saved tabs of copies that git lists again; drops those of copies it no longer
    /// lists at all, as their tabs would be for a copy removed while Drakkar was running.
    func placeUnplacedLayouts(listed: Set<String>) {
        let waiting = unplacedLayouts
        guard !waiting.isEmpty else { return }
        unplacedLayouts = []
        for workspaceLayout in waiting {
            if let path = workspace(at: workspaceLayout.path)?.path {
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
                let id = isServerPlace ? state.agentID.flatMap(UUID.init(uuidString:)) : nil
                let pane = PaneModel(id: id ?? UUID(), kind: state.kind, directory: state.directory)
                pane.lastActivity = state.lastActivity
                pane.savedName = state.sessionName
                tab.panes[pane.id] = pane
                panes.append((pane, state))
                return pane.id
            }
            tab.focusedPaneID = tab.tree?.firstLeaf
            tab.rename(tabLayout.title)
            if tabLayout.inBackground == true { tab.setOpen(false) }
            tabs.append(tab)
            for (pane, state) in panes {
                pane.isQuietAfterRestore = pane.kind.isAgent
                if startingPanes {
                    startRestored(pane, as: state)
                } else {
                    pane.waitingStart = state
                }
            }
            restored.append(tab)
        }
        return restored
    }

    /// Starts the panes brought back while the place's server did not answer, as they were saved.
    func startWaitingPanes() {
        for pane in tabs.flatMap(\.orderedPanes) {
            guard let state = pane.waitingStart else { continue }
            pane.waitingStart = nil
            startRestored(pane, as: state)
        }
    }

    /// Starts `pane` as it was saved: an agent of a server's session attaches to it again, any other resumes its
    /// session or starts anew.
    private func startRestored(_ pane: PaneModel, as state: PaneState) {
        let resume = pane.kind.isAgent ? state.sessionID.map { AgentStart.resume(sessionID: $0) } : nil
        if isServerPlace, pane.kind.isAgent, let session = state.serverSession, let app {
            app.reattachServerAgent(in: pane, to: TerminalSessionID(rawValue: session), or: resume, of: self)
        } else {
            launch(pane, start: resume)
        }
    }
}
