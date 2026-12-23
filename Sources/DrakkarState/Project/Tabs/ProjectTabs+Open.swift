import DrakkarModel
import DrakkarServices
import Foundation

extension ProjectTabs {
    // MARK: - Opening tabs

    /// The terminal tab of a workspace that was shown last, or its first one.
    ///
    /// A workspace has one tab until a pane moves out of it into a tab of its own.
    package func tab(for workspace: WorkspaceModel) -> TabModel? {
        let own = model.tabs(for: workspace)
        return own.first { $0.id == lastTabID(of: workspace.path) } ?? own.first
    }

    package var copyForNewTab: WorkspaceModel {
        guard let copy = model.activeTab.map(workspace(of:)), copy.isWorkspace, copy.availability == .present else {
            return model.main
        }
        return copy
    }

    /// Opens a shell or agent tab in the main checkout, as ``newTab(_:in:)`` places it.
    @discardableResult
    package func newTab(_ kind: AgentKind) -> TabModel {
        insertTab(
            in: model.main.path,
            kind: kind,
            start: kind.isAgent ? .new(sessionID: UUID()) : nil,
            at: indexOfNewTab(in: model.main.path)
        )
    }

    /// Opens a shell or agent tab in the folder of `copy`: right after the tab in front when that one is a terminal
    /// tab of the same copy, else after the copy's last one.
    ///
    /// - Returns: The tab; `nil` when the copy went meanwhile.
    @discardableResult
    package func newTab(_ kind: AgentKind, in copy: WorkspaceModel) -> TabModel? {
        guard delegate?.workspace(at: copy.path) === copy else { return nil }
        return insertTab(
            in: copy.path,
            kind: kind,
            start: kind.isAgent ? .new(sessionID: UUID()) : nil,
            at: indexOfNewTab(in: copy.path)
        )
    }

    private func indexOfNewTab(in path: URL) -> Int {
        guard let active = model.tabs.firstIndex(where: { $0.id == model.activeTabID }),
            model.tabs[active].content == .panes, model.tabs[active].workspacePath == path
        else { return model.tabs.endIndex }
        return active + 1
    }

    /// Switches to a tab; a tab running in the background comes back to the strip.
    package func activate(_ tab: TabModel) {
        guard model.tabs.contains(where: { $0 === tab }) else { return }
        if !tab.isOpen { tab.setOpen(true) }
        model.activeTabID = tab.id
        noteShown(tab)
        viewState.mode = .workspaces
        app?.visibilityChanged()
        app?.scheduleSave()
    }

    /// Opens the main checkout's last tab (Open tab in the row's menu), or a shell when there is none.
    ///
    /// A click on the row goes through ``clickRow(_:)``, which starts nothing by itself.
    package func openMain() {
        if let last = lastTabID(of: model.main.path).flatMap(model.tab(id:)) ?? model.mainTabs.last {
            activate(last)
        } else {
            newTab(.shell)
        }
    }

    /// Opens a workspace's tab: the running one, or its agent started again.
    ///
    /// For links, notices and Open tab; a click on the row goes through ``clickRow(_:)``.
    package func open(_ workspace: WorkspaceModel) {
        if workspace.isMain {
            openMain()
            return
        }
        if let tab = tab(for: workspace) {
            activate(tab)
            return
        }
        // swiftlint:disable:next default_agent_fallback - no agent ran in it yet
        let agent = workspace.lastAgent ?? workspace.stoppedAgent ?? .defaultAgent
        workspace.markStopped(nil)
        guard agent.isAgent else {
            addTab(in: workspace.path, kind: .shell, start: nil)
            return
        }
        if let session = workspace.lastSessionID {
            addTab(in: workspace.path, kind: agent, start: .resume(sessionID: session))
            return
        }
        let tab = addTab(in: workspace.path, kind: agent, start: nil)
        Task { [weak self] in
            guard let self, let pane = tab.orderedPanes.first else { return }
            let start = await self.sessionToResume(in: workspace).map(AgentStart.resume) ?? .new(sessionID: UUID())
            self.programs.launch(pane, start: start)
        }
    }

    /// Opens a tab drawn by another part of the app, or switches to it when it is open.
    @discardableResult
    package func openCustomTab(_ content: CustomTabContent, in workspace: WorkspaceModel? = nil) -> TabModel {
        if let open = model.tabs.first(where: {
            if case .custom(let existing) = $0.content {
                return existing.kind == content.kind && existing.key == content.key
            }
            return false
        }) {
            activate(open)
            return open
        }
        let tab = TabModel(workspacePath: (workspace ?? model.main).path, content: .custom(content))
        model.tabs.append(tab)
        activate(tab)
        return tab
    }

    /// Puts the tab of a file opened in the editor into the strip, its id the document's: at the end, or right after
    /// the tab `after` when it is open.
    func addFileTab(id: UUID, copy: URL, title: String, after: UUID? = nil) {
        guard model.tab(id: id) == nil else { return }
        let content = CustomTabContent(kind: CustomTabContent.fileKind, key: id.uuidString, title: title)
        let tab = TabModel(id: id, workspacePath: copy, content: .custom(content))
        if let after, let index = model.tabs.firstIndex(where: { $0.id == after }) {
            model.tabs.insert(tab, at: index + 1)
        } else {
            model.tabs.append(tab)
        }
    }

    /// Takes the tab of a file the editor closed out of the strip.
    func removeFileTab(id: UUID) {
        if let tab = model.tab(id: id), tab.isFile { removeTab(tab) }
    }

    @discardableResult
    func addTab(in path: URL, kind: AgentKind, start: AgentStart?, activating: Bool = true) -> TabModel {
        insertTab(in: path, kind: kind, start: start, at: model.tabs.endIndex, activating: activating)
    }

    private func insertTab(
        in path: URL,
        kind: AgentKind,
        start: AgentStart?,
        at index: Int,
        activating: Bool = true
    ) -> TabModel {
        let tab = TabModel(workspacePath: path)
        let pane = PaneModel(kind: kind, directory: path)
        tab.add(pane, beside: nil, axis: .sideBySide)
        model.tabs.insert(tab, at: index)
        if kind.isAgent { pane.isStarting = true }
        if kind == .shell || start != nil { programs.launch(pane, start: start) }
        if let workspace = delegate?.workspace(at: path), !workspace.isMain {
            let isShellBesideOtherTabs = !kind.isAgent && model.tabs(for: workspace).count > 1
            if !isShellBesideOtherTabs {
                workspace.lastAgent = kind
                workspace.markStopped(nil)
            }
        }
        if activating {
            activate(tab)
        } else {
            // In the strip, running, but the user stays where he is.
            app?.scheduleSave()
        }
        return tab
    }

    /// Opens a shell tab in a copy's folder: Open terminal here on an agent's copy or external worktree.
    package func openShell(in copy: WorkspaceModel) {
        addTab(in: copy.path, kind: .shell, start: nil)
    }

    // MARK: - Splits

    /// Adds a shell or agent pane next to the focused pane of the active tab, in the same copy.
    @discardableResult
    package func split(_ axis: SplitAxis, kind: AgentKind, in tab: TabModel? = nil) -> PaneModel? {
        guard let tab = tab ?? model.activeTab, tab.content == .panes else { return nil }
        let pane = PaneModel(kind: kind, directory: tab.workspacePath)
        tab.add(pane, beside: tab.focusedPane?.id, axis: axis)
        programs.launch(pane, start: kind.isAgent ? .new(sessionID: UUID()) : nil)
        return pane
    }

    /// Opens a shell for a command the user runs himself, as Install in terminal does: the
    /// Workspaces mode, the active tab split right with the shell in its folder, or a new shell tab
    /// when no tab holds panes.
    ///
    /// - Returns: The new shell pane.
    package func openShellOnTheRight() -> PaneModel? {
        if let tab = model.activeTab, tab.content == .panes {
            let pane = PaneModel(kind: .shell, directory: tab.workspacePath)
            tab.addRight(pane)
            programs.launch(pane, start: nil)
            activate(tab)
            return pane
        }
        return newTab(.shell).orderedPanes.first
    }

    // MARK: - Focus

    /// Records that a pane got keyboard focus: its tab's focused pane, and the order of focus that
    /// Review follows to send notes to the agent of your branch used last.
    package func paneFocused(_ pane: PaneModel) {
        guard let tab = model.tab(of: pane) else { return }
        tab.focusedPaneID = pane.id
        pane.focusOrder = nextFocusOrder()
    }

    /// The terminal asks to close the pane: a shell exited, or a key was pressed after the agent exited.
    package func paneRequestedClose(_ pane: PaneModel) {
        guard let tab = model.tabs.first(where: { $0.panes[pane.id] === pane }) else { return }
        if pane.kind.isAgent, !pane.isInShell {
            // ↵ under the exit strip means Restart, as the strip says.
            if pane.exit != nil { programs.restart(pane) }
            return
        }
        removePane(pane, from: tab)
    }

    // MARK: - Rename

    /// Renames a workspace in the list and on its tab; the branch and folder keep their names.
    package func rename(_ workspace: WorkspaceModel, to name: String) {
        viewState.renaming = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !workspace.isMain else { return }
        workspace.rename(trimmed == workspace.folderName ? nil : trimmed)
        guard let app else { return }
        var entry = app.preferencesApp.preferences(for: model.project.root)
        entry.workspaceNames[PathKey.normalized(workspace.path)] = workspace.displayName
        app.preferencesApp.remember(entry)
    }

    /// Remembers where the user dragged a tab's dividers, so the splits keep their sizes after a restart.
    ///
    /// - Parameters:
    ///   - ratios: Share of each split's first half, in ``PaneTree/ratios`` order.
    ///   - tab: The tab whose splits were resized.
    package func setSplitRatios(_ ratios: [Double], in tab: TabModel) {
        guard let tree = tab.tree else { return }
        let resized = tree.withRatios(ratios)
        guard resized != tree else { return }
        tab.tree = resized
        app?.scheduleSave()
    }

    /// Renames only the tab's title; the workspace and the agent's session keep their names.
    ///
    /// An empty title gives the tab back its automatic one.
    package func rename(_ tab: TabModel, to title: String) {
        viewState.renaming = nil
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        tab.rename(trimmed.isEmpty ? nil : trimmed)
        app?.scheduleSave()
    }

    // MARK: - Order

    /// The strip positions a tab can be dragged to: those of the tabs in its group.
    ///
    /// The strip groups the main checkout's tabs, then each workspace's in sidebar order, then the
    /// rest (``ProjectModel/orderedTabs``), and the saved layout keeps the order only within a copy, so a tab
    /// moves among its own group. `nil` when the tab is not in the strip.
    package func stripSpan(of tab: TabModel) -> ClosedRange<Int>? {
        let open = model.openTabs
        guard open.contains(where: { $0 === tab }) else { return nil }
        let group = stripGroup(of: tab)
        let members = open.indices.filter { stripGroup(of: open[$0]) == group }
        guard let first = members.first, let last = members.last else { return nil }
        return first...last
    }

    /// Moves a tab to `index` of ``ProjectModel/openTabs``, kept within its group (``stripSpan(of:)``).
    ///
    /// Tabs in the background keep their place among the others; the order is saved with the layout.
    package func moveTab(_ tab: TabModel, to index: Int) {
        let open = model.openTabs
        guard let from = open.firstIndex(where: { $0 === tab }), let span = stripSpan(of: tab) else { return }
        let target = min(max(index, span.lowerBound), span.upperBound)
        guard target != from else { return }
        let neighbor = open[target]
        var reordered = model.tabs
        reordered.removeAll { $0 === tab }
        guard let at = reordered.firstIndex(where: { $0 === neighbor }) else { return }
        reordered.insert(tab, at: target > from ? at + 1 : at)
        model.tabs = reordered
        app?.scheduleSave()
    }

    /// The copy whose terminal tabs `tab` is grouped with in the strip; `nil` for the group at the
    /// end (custom tabs, agents' and external copies).
    private func stripGroup(of tab: TabModel) -> URL? {
        guard tab.content == .panes else { return nil }
        let path = tab.workspacePath
        return path == model.main.path || model.workspaces.contains(where: { $0.path == path }) ? path : nil
    }

    /// Opens a new tab of the default agent in the main checkout that starts with `prompt` already sent.
    ///
    /// - Returns: The pane of the new tab.
    @discardableResult
    package func startSetupAssistant(prompt: String) -> PaneModel {
        viewState.mode = .workspaces
        let tab = addTab(in: model.main.path, kind: .defaultAgent, start: .request(sessionID: UUID(), prompt: prompt))
        tab.rename("workspace setup")
        // `addTab` always puts one pane in the new tab.
        return tab.orderedPanes[0]
    }
}
