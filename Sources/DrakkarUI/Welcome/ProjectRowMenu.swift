import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The menu of a project's row on its right click, the same in the project menu under "+" and on Welcome: Open or
/// Close project, Reveal in Finder, Copy path; Move to group, Rename, Workspace settings; the servers' Add to and
/// Remove from; Remove from list, and Move to Trash… or Delete on <server>….
@MainActor
final class ProjectRowMenu {
    static let width = Scale.length(230)

    private let welcome: WelcomeStore
    private let app: any ProjectRowApp
    private let machines: MachinesModel?
    /// The window the menu and its dialogs show in.
    private weak var window: NSWindow?
    /// Where the notices of its changes show.
    private let noticeWindow: NoticeWindow
    /// Opens the project of a row, as a click on it does.
    var onOpen: ((URL) -> Void)?
    /// Starts renaming the project in place.
    var onRename: ((URL) -> Void)?
    /// Opens the project's Workspace settings.
    var onWorkspaceSettings: ((URL) -> Void)?
    /// Starts a new group with the project in it.
    var onNewGroup: ((URL) -> Void)?
    /// Runs once the list changed from the menu, such as after Remove from list.
    var onListChanged: (() -> Void)?
    /// Runs before a dialog of the menu shows over the window.
    var onDialog: (() -> Void)?

    init(
        welcome: WelcomeStore,
        app: any ProjectRowApp,
        machines: MachinesModel?,
        window: NSWindow,
        noticeWindow: NoticeWindow
    ) {
        self.welcome = welcome
        self.app = app
        self.machines = machines
        self.window = window
        self.noticeWindow = noticeWindow
    }

    /// The menu's entries for the project listed at `root`.
    func entries(for root: URL) -> [MenuEntry] {
        let open = app.appWindows.project(at: root)
        let host = app.knownProjects.serverOnlyHost(ofProjectAt: root)
        let server = host.flatMap(app.machines.serverName(of:))
        var first: [MenuEntry] = []
        if let open {
            first.append(.item(MenuItem("Close project", icon: .close) { [weak self] in self?.close(open) }))
        } else {
            first.append(.item(MenuItem("Open") { [weak self] in self?.onOpen?(root) }))
        }
        let path = root.path(percentEncoded: false)
        let shown = app.machines.shownPath(root, on: host)
        // A project that lives only on a server has no folder in the Finder.
        if server == nil {
            first.append(
                .item(
                    MenuItem("Reveal in Finder", icon: .reveal, hint: shown) {
                        NSWorkspace.shared.activateFileViewerSelecting([root])
                    }
                )
            )
        }
        first.append(
            .item(
                MenuItem("Copy path", icon: .copy, hint: shown) { [weak self] in
                    CopyNotice.copy(path, as: .folderPath, in: self?.window)
                }
            )
        )
        let rename: () -> Void = { [weak self] in self?.onRename?(root) }
        var entries = first + [.divider]
        entries += [
            .item(moveToGroup(root)),
            .item(
                MenuItem(
                    "Rename…",
                    icon: .pencil,
                    hint: "Renames it in this list; the folder stays as it is",
                    action: rename
                )
            ),
            .item(
                MenuItem("Workspace settings…", icon: .gear) { [weak self] in self?.onWorkspaceSettings?(root) }
            ),
        ]
        // Its machines' items have a group of their own: Remove from <machine>… is not Remove from list.
        let places =
            machines.map { machines in
                machines.placeEntries(
                    forProjectAt: root,
                    removable: machines.serverPlaces(of: root).map(\.machine.name)
                )
            } ?? []
        if !places.isEmpty { entries += [.divider] + places }
        entries += [
            .divider,
            .item(
                MenuItem(
                    "Remove from list",
                    icon: .close,
                    hint: "Files and sessions stay where they are; Open folder brings it back"
                ) { [weak self] in self?.removeFromList(root) }
            ),
            .item(trashItem(root, server: server)),
        ]
        return entries
    }

    /// Move to Trash…, or Delete on <server>… for a project that lives only there; grey with why while work of the
    /// project runs that it would cut short.
    private func trashItem(_ root: URL, server: String?) -> MenuItem {
        let title = server.map { "Delete on \($0)…" } ?? "Move to Trash…"
        var item = MenuItem(title, icon: .trash) { [weak self] in self?.moveToTrash(root) }
        item.isDestructive = true
        if let why = refusal(root, server: server) {
            item.isEnabled = false
            item.hint = why
        }
        return item
    }

    /// Why the project cannot go now, `nil` when it can.
    private func refusal(_ root: URL, server: String?) -> String? {
        if let server, machines?.machine(named: server)?.health.isReachable != true {
            return "\(server) is offline"
        }
        if let open = app.appWindows.project(at: root), !open.setups.running.isEmpty || !open.setups.runningFull.isEmpty
        {
            return "Its setup is running; try again once it ends"
        }
        // The user's own work on it that can still be stopped, such as Add to or a Move of its workspace: the purge
        // would pull the folder from under it.
        let name = app.knownProjects.knownProject(at: root)?.name
        if let name,
            let running = app.activities.activities.first(where: {
                $0.place == name && $0.starter == .user && $0.cancel != nil
            })
        {
            return "\(running.title) runs; try again once it ends"
        }
        if !app.workspaceGroups.workspaceGroups(of: root).isEmpty {
            return "Delete its workspaces of several repositories first"
        }
        return nil
    }

    // MARK: - Actions

    private func close(_ project: ProjectStore) {
        if let controller = ProjectWindowController.holding(project) {
            controller.close(project) { [weak self] in self?.onListChanged?() }
        } else {
            app.appWindows.closeProject(project)
            onListChanged?()
        }
    }

    /// Remove from list: an open project closes first, asking when its agents work.
    private func removeFromList(_ root: URL) {
        let remove: () -> Void = { [weak self] in
            guard let self else { return }
            app.knownProjects.removeKnownProject(root, noticeIn: noticeWindow)
            onListChanged?()
        }
        guard let open = app.appWindows.project(at: root), let controller = ProjectWindowController.holding(open) else {
            remove()
            return
        }
        if !app.busyPlaces(in: open).isEmpty { onDialog?() }
        controller.close(open, then: remove)
    }

    /// Move to Trash…: the dialog with what goes and what would be lost, its sizes counted while it shows.
    private func moveToTrash(_ root: URL) {
        onDialog?()
        Task { [weak self] in
            guard let self, let facts = await app.projectTrash.projectTrashFacts(of: root) else { return }
            // Re-check after await: the window may have closed meanwhile.
            guard let window else { return }
            var programs: [String] = []
            if let open = app.appWindows.project(at: root), let controller = ProjectWindowController.holding(open) {
                programs = controller.runningPrograms(of: open)
            }
            let trash = ProjectTrashDialog(
                facts,
                programs: programs,
                agent: AgentKind.defaultAgent.productName,
                sessionsFolder: welcome.sessionsFolder
            )
            let dialog = trash.dialog
            var shown = facts
            let cancel: () -> Void = { [weak dialog] in dialog?.close() }
            let refusals = trash.refusals
            let confirm: () -> Void = { [weak self, weak dialog] in
                guard let self else { return }
                // What refused it in the menu may have started while the dialog showed.
                guard refusals.allows({ [weak self] in self?.refusal(root, server: facts.server) }) else { return }
                dialog?.close()
                let trash: () -> Void = { [weak self] in
                    guard let self else { return }
                    app.projectTrash.moveProjectToTrash(shown, noticeIn: noticeWindow)
                    onListChanged?()
                }
                // The dialog warned of its agents: it closes without asking again, its editors settled first.
                guard let open = app.appWindows.project(at: root),
                    let controller = ProjectWindowController.holding(open)
                else {
                    return trash()
                }
                controller.close(open, asking: false, then: trash)
            }
            trash.cancel.onPress = cancel
            dialog.onCancel = cancel
            trash.confirm.onPress = confirm
            dialog.onDefault = confirm
            dialog.show(in: window)
            let counted = await app.projectTrash.countSizes(of: facts)
            shown = counted
            trash.update(counted)
        }
    }

    // MARK: - Groups

    /// Move to group ›: its groups open in a submenu to the side of the project menu.
    private func moveToGroup(_ root: URL) -> MenuItem {
        var move = MenuItem("Move to group", icon: .folder) {}
        move.showsMore = true
        move.submenu = { [weak self] in
            self?.moveMenu(root) ?? PopupMenu([], width: WelcomeMetrics.submenuWidth)
        }
        return move
    }

    private func moveMenu(_ root: URL) -> PopupMenu {
        let current = app.knownProjects.knownProject(at: root)?.group
        var entries: [MenuEntry] = app.knownProjects.groupNames.map { name in
            var entry = MenuItem(name) { [weak self] in
                self?.app.knownProjects.moveKnownProject(root, toGroup: name)
                self?.onListChanged?()
            }
            entry.tick = current == name
            return .item(entry)
        }
        if !entries.isEmpty { entries.append(.divider) }
        if current != nil {
            entries.append(
                .item(
                    MenuItem("No group", icon: .minus) { [weak self] in
                        self?.app.knownProjects.moveKnownProject(root, toGroup: nil)
                        self?.onListChanged?()
                    }
                )
            )
        }
        if let onNewGroup {
            entries.append(.item(MenuItem("New group…", icon: .plus) { onNewGroup(root) }))
        }
        entries.insert(.header("MOVE TO GROUP"), at: 0)
        return PopupMenu(entries, width: WelcomeMetrics.submenuWidth)
    }
}
