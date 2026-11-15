import AppKit
import DrakkarModel
import DrakkarState

/// The servers in the Workspaces sidebar: a workspace's machine label, its link to the agent there, the problems
/// of the machines above the list, Move to › in its menu.
extension WorkspacesSidebar {
    /// The banners of the machines whose workspaces the list shows, once each, above YOUR BRANCH.
    func appendBanners(_ project: ProjectStore, into order: inout [Slot]) {
        // Every machine of the project's tab: its places' main checkouts and workspaces.
        let things = project.placeGroup.flatMap { store in
            [MarkedThing.branch(store.project.root.path)] + store.workspaces.map { .workspace($0.path.path) }
        }
        let wanted = hooks.machines?.banners(for: things) ?? []
        if banners.map(\.banner) != wanted {
            banners.forEach { $0.removeFromSuperview() }
            banners = wanted.map { banner in
                let view = MachineBannerView()
                view.show(banner)
                view.onAction = { [weak self] in self?.hooks.machines?.machines.perform(banner.request) }
                return view
            }
        }
        // A card, not a row: the first keeps the panel's padding above it, not the tab strip's line.
        let firstMargin = max(0, Metrics.sidebarPadding - Metrics.panelContentTop)
        for (index, banner) in banners.enumerated() {
            order.append(Slot(banner, 0, index == 0 ? firstMargin : MachineMetrics.bannerGap))
        }
    }

    /// The machine of `workspace` of `store` on its row, YOUR BRANCH's too: the label after the name, the link in
    /// place of the note, the grey of a machine that does not answer, the move under way.
    func markMachine(of workspace: WorkspaceModel, in store: ProjectStore, content: inout WorkspaceRowContent) {
        guard let marks = hooks.machines else { return }
        let path = workspace.path.path
        let root = store.project.root.path
        content.machine = workspace.isMain ? placeMachine(of: store) : marks.machine(of: .workspace(path))
        // A move under way says so, from whichever machine it leaves.
        if let move = marks.moves[path] {
            content.note = move.note
            content.noteColor = Theme.Color.textMuted
            content.status = .working
            return
        }
        guard content.machine != nil else { return }
        if let link = marks.link(ofCopy: path, place: root, onServer: store.isServerPlace) {
            content.note = link.rowNote(after: content.note)
            switch link {
            case .lost, .signInExpired:
                content.status = .error
                content.noteColor = Theme.Color.statusError
            case .detached:
                content.status = .quiet
                content.isFaint = true
            case .reconnecting, .updating:
                break
            }
        } else if marks.isOffline(workspace.isMain ? .branch(root) : .workspace(path)) {
            content.note = "was \(content.note)"
            content.status = .quiet
            content.isFaint = true
        }
    }

    /// Add to <machine>… of every server without the project, and Remove from <machine>… on a server's main checkout;
    /// none while there are no servers.
    func placeItems(for place: ProjectStore) -> [MenuEntry] {
        guard let marks = hooks.machines else { return [] }
        let here = marks.machine(of: .branch(place.project.root.path))?.name
        return marks.machines.placeEntries(
            forProjectAt: place.tabStore.project.root,
            removable: here.map { [$0] } ?? []
        )
    }

    /// Move to › with the project's other machines, after Push branch; none while the project lives on
    /// one machine.
    func moveItems(for workspace: WorkspaceModel, in project: ProjectStore) -> [MenuEntry] {
        guard let sheets = hooks.machineSheets else { return [] }
        let targets = sheets.moveTargets(project, workspace)
        guard !targets.isEmpty else { return [] }
        var item = MenuItem("Move to", icon: .server)
        item.showsMore = true
        item.submenu = { [weak self, weak project, weak workspace] in
            let entries: [MenuEntry] = targets.map { target in
                var row = MenuItem(target.machine.name, icon: target.machine.icon) {
                    guard let self, let project, let workspace else { return }
                    self.showMove(workspace, to: target.machine.name, in: project)
                }
                row.iconColor = Theme.Color.textMuted
                row.note = target.note
                row.isEnabled = target.isEnabled
                return .item(row)
            }
            return PopupMenu(entries, width: MachineMetrics.moveMenuWidth)
        }
        return [.item(item)]
    }

    /// The Move sheet of `workspace` to `machine` over the window.
    private func showMove(_ workspace: WorkspaceModel, to machine: String, in project: ProjectStore) {
        guard let window, let model = hooks.machineSheets?.move(project, workspace, machine) else { return }
        MachineSheets.present(model, over: window)
    }

    /// The row menu of a workspace or main checkout on a machine that does not answer: only what leaves the machine
    /// alone, the reason under it.
    func offlineEntries(_ entries: [MenuEntry], for thing: MarkedThing) -> [MenuEntry] {
        hooks.machines?.offlineEntries(entries, for: thing, keeping: ["Copy path"]) ?? entries
    }
}

extension MachineMarks {
    /// The menu of `thing` on a machine that does not answer: every item greyed but those titled in `kept`, the
    /// reason under them; the menu as it is while the machine answers.
    func offlineEntries(_ entries: [MenuEntry], for thing: MarkedThing, keeping kept: Set<String> = []) -> [MenuEntry] {
        guard isOffline(thing), let machine = machine(of: thing) else { return entries }
        var greyed: [MenuEntry] = entries.map { entry in
            guard case .item(var item) = entry, !kept.contains(item.title) else { return entry }
            item.isEnabled = false
            item.submenu = nil
            item.showsMore = false
            return .item(item)
        }
        var reason = MenuItem("\(machine.name) is \(machine.health.word)")
        reason.isEnabled = false
        reason.disabledColor = Theme.Color.textMuted
        // A menu whose list came back empty, as the branch menu's without its machine, ends on a divider already.
        while case .divider? = greyed.last { greyed.removeLast() }
        return greyed + [.divider, .item(reason)]
    }
}
