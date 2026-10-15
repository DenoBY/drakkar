import AppKit
import DrakkarCore
import DrakkarState

/// The menu under a row without tabs, from the block "row menu without tabs" of `Main.dc.html`.
private enum RowMenuMetrics {
    /// `width: 300px`.
    static let width: CGFloat = 300
    /// `left: 24px` from the row's left edge.
    static let inset: CGFloat = 24
    /// `top: 46px` under a 44-point row.
    static let gap: CGFloat = 2
}

extension WorkspacesSidebar {
    /// A single click on the row of `workspace`: its last tab, or for a row without tabs the menu
    /// under it.
    func clickRow(_ workspace: WorkspaceModel, project: ProjectStore) {
        rowClicks += 1
        let click = rowClicks
        Task { [weak self, weak project, weak workspace] in
            guard let project, let workspace, let menu = await project.clickRow(workspace) else { return }
            // A later click, another mode or project wins over this one's menu.
            guard let self, click == self.rowClicks, self.project === project, project.mode == .workspaces else {
                return
            }
            self.showRowMenu(menu, for: workspace, project: project)
        }
    }

    /// Opens the menu of a row without tabs as a click on it would; for the harness.
    package func showRowMenu(forWorkspace folderName: String?) {
        guard let project else { return }
        let workspace = folderName.map { name in project.workspaces.first { $0.folderName == name } } ?? project.main
        guard let workspace else { return }
        clickRow(workspace, project: project)
    }

    private func showRowMenu(_ menu: RowMenu, for workspace: WorkspaceModel, project: ProjectStore) {
        guard let window, let row = workspace.isMain ? mainRow : rows[workspace.path], !row.isHiddenOrHasHiddenAncestor
        else { return }
        let menuView = PopupMenu(
            Self.rowMenuEntries(menu, workspace: workspace, project: project),
            width: RowMenuMetrics.width,
            highlightsFirst: true
        )
        let frame = row.convert(row.bounds, to: nil)
        let point = NSPoint(x: frame.minX + RowMenuMetrics.inset, y: frame.minY - RowMenuMetrics.gap)
        row.isMenuOpen = true
        menuView.show(in: window, anchor: nil, placement: .at(point)) { [weak row] in row?.isMenuOpen = false }
    }

    /// CONTINUE with the folder's sessions and All N sessions…, then the two New items; without
    /// sessions only the New items.
    private static func rowMenuEntries(_ menu: RowMenu, workspace: WorkspaceModel, project: ProjectStore)
        -> [MenuEntry]
    {
        var entries: [MenuEntry] = []
        if !menu.sessions.isEmpty {
            entries.append(.header("CONTINUE"))
            for session in menu.sessions {
                let resume: () -> Void = { [weak project] in project?.continueSession(session) }
                var item = MenuItem(session.title, glyph: "↻", hint: "claude --resume in a new tab", action: resume)
                item.iconColor = Theme.Color.textMuted
                item.note = session.note
                entries.append(.item(item))
            }
            let noun = menu.total == 1 ? "session" : "sessions"
            let showAll: () -> Void = { [weak project] in project?.showSessions(of: menu) }
            let allHint = "The Sessions mode, filtered to this branch"
            var all = MenuItem("All \(menu.total) \(noun)…", key: "⌘2", hint: allHint, action: showAll)
            // An empty glyph keeps the icon column, so the title lines up with the sessions'.
            all.glyph = ""
            all.titleColor = Theme.Color.textBody
            all.commandKey = "2"
            entries += [.item(all), .divider]
        }
        var claude = MenuItem("New claude tab", glyph: "✻", key: "1") { [weak project, weak workspace] in
            guard let workspace else { return }
            project?.openNewTab(.claude, in: workspace)
        }
        claude.iconColor = Theme.Color.accent
        claude.accessKey = "1"
        var shell = MenuItem("New shell tab", glyph: "❯", key: "2") { [weak project, weak workspace] in
            guard let workspace else { return }
            project?.openNewTab(.shell, in: workspace)
        }
        shell.iconColor = Theme.Color.textMuted
        shell.accessKey = "2"
        return entries + [.item(claude), .item(shell)]
    }
}
