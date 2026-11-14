import AppKit
import DrakkarModel
import DrakkarState

/// Sizes of the menu under a row without tabs.
private enum RowMenuMetrics {
    /// `width: 300px`.
    static let width = Scale.length(300)
    /// `left: 24px` from the row's left edge.
    static let inset = Scale.length(24)
    /// `top: 46px` under a 44-point row.
    static let gap = Scale.length(2)
}

extension WorkspacesSidebar {
    /// A single click on the row of `workspace` of `project`, this sidebar's place or another one listed here: its
    /// last tab, or for a row without tabs the menu under it, over this place.
    func clickRow(_ workspace: WorkspaceModel, project: ProjectStore) {
        // A row moving to another machine opens the move's sheet again.
        if hooks.machines?.moves[workspace.path.path] != nil, let window,
            let move = hooks.machineSheets?.runningMove(workspace.path)
        {
            MachineSheets.present(move, over: window)
            return
        }
        rowClicks += 1
        let click = rowClicks
        Task { [weak self, weak project, weak workspace] in
            guard let project, let workspace, let menu = await project.clickRow(workspace) else { return }
            // A later click or another mode wins over this one's menu; another place shown hides the row.
            guard let self, click == self.rowClicks, self.project?.mode == .workspaces else { return }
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
        guard let window, let row = row(of: workspace, in: project), !row.isHiddenOrHasHiddenAncestor else { return }
        let menuView = PopupMenu(
            Self.rowMenuEntries(menu, workspace: workspace, project: project),
            width: RowMenuMetrics.width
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
                let resume: () -> Void = { [weak project] in Task { await project?.continueSession(session) } }
                var item = MenuItem(session.title, glyph: "↻", action: resume)
                item.iconColor = Theme.Color.textMuted
                item.note = session.note
                entries.append(.item(item))
            }
            let noun = menu.total == 1 ? "session" : "sessions"
            let showAll: () -> Void = { [weak project] in project?.showSessions(of: menu) }
            // The Sessions key picks the row while the menu is open: the sessions of this workspace.
            let sessionsKey = Keymap.shortcut(ofCommand: "sessions", in: project.app?.settings.keymap ?? [:])
            var all = MenuItem("All \(menu.total) \(noun)…", key: sessionsKey?.text, action: showAll)
            // An empty glyph keeps the icon column, so the title lines up with the sessions'.
            all.glyph = ""
            all.titleColor = Theme.Color.textBody
            all.commandKey = sessionsKey
            entries += [.item(all), .divider]
        }
        let kinds: [MenuEntry] = (AgentKind.agents + [.shell]).enumerated().map { index, kind in
            let key = Character(String(index + 1))
            let open = { [weak project, weak workspace] in
                guard let workspace else { return }
                project?.openNewTab(kind, in: workspace)
            }
            var item = MenuItem("New \(kind.name) tab", glyph: kind.mark, key: String(key), action: open)
            item.iconColor = kind.markColor
            item.accessKey = key
            return .item(item)
        }
        return entries + kinds
    }
}
