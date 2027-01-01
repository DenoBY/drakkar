import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the menu under a row without tabs.
private enum RowMenuMetrics {
    /// `width: 300px`.
    static let width = Scale.length(300)
    /// `left: 24px` from the row's left edge.
    static let inset: CGFloat = DesignTokens.Space.s24
    /// `top: 46px` under a 44-point row.
    static let gap: CGFloat = DesignTokens.Space.s2
}

extension WorkspacesSidebar {
    /// A single click on the row of `workspace` of `project`, this sidebar's place or another one listed here: its
    /// last tab, or for a row without tabs the menu under it, over this place.
    func clickRow(_ workspace: WorkspaceModel, project: ProjectStore) {
        // A row moving to another machine opens the move's sheet again.
        if hooks.machines?.moves[workspace.path.path] != nil, let window,
            let move = hooks.machineSheets?.runningMove(workspace.path)
        {
            rowClicks.cancel()
            MachineSheets.present(move, over: window)
            return
        }
        rowClicks.click(workspace, of: project) { [weak self, weak project] session in
            guard let project else { return }
            self?.showRowMenu(for: workspace, project: project, resuming: session)
        }
        if project.shownCopy === workspace { project.review?.returnToShownCopy() }
    }

    /// Opens the menu of a row without tabs as a click on it would; for the harness.
    package func showRowMenu(forWorkspace folderName: String?) {
        guard let project else { return }
        let workspace = folderName.map { name in project.workspaces.first { $0.folderName == name } } ?? project.main
        guard let workspace else { return }
        clickRow(workspace, project: project)
    }

    private func showRowMenu(for workspace: WorkspaceModel, project: ProjectStore, resuming session: AgentSession?) {
        guard let window, let row = row(of: workspace, in: project), !row.isHiddenOrHasHiddenAncestor else { return }
        let menuView = PopupMenu(
            Self.rowMenuEntries(workspace: workspace, project: project, resuming: session),
            width: RowMenuMetrics.width
        )
        let frame = row.convert(row.bounds, to: nil)
        let point = NSPoint(x: frame.minX + RowMenuMetrics.inset, y: frame.minY - RowMenuMetrics.gap)
        row.isMenuOpen = true
        menuView.show(in: window, anchor: nil, placement: .at(point)) { [weak row] in row?.isMenuOpen = false }
    }

    /// Resume of the past session when there is one, then the New items: a tab of each agent, the main one first, then
    /// a shell.
    private static func rowMenuEntries(
        workspace: WorkspaceModel,
        project: ProjectStore,
        resuming session: AgentSession?
    ) -> [MenuEntry] {
        var items: [MenuItem] = []
        func add(_ title: String, _ kind: AgentKind, action: @escaping () -> Void) {
            let key = Character(String(items.count + 1))
            var item = MenuItem(title, glyph: kind.mark, key: String(key), action: action)
            item.iconColor = kind.markColor
            item.accessKey = key
            items.append(item)
        }
        if let session {
            add("Resume \(session.agent.displayName)", session.agent) { [weak project, weak workspace] in
                guard let workspace else { return }
                project?.tabState.resume(session, in: workspace)
            }
        }
        for kind in project.agentChoices + [.shell] {
            add("New \(kind.displayName) tab", kind) { [weak project, weak workspace] in
                guard let workspace else { return }
                project?.tabState.openNewTab(kind, in: workspace)
            }
        }
        return items.map(MenuEntry.item)
    }
}
