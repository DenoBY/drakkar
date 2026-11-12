import AppKit
import DrakkarCore
import DrakkarState

/// Welcome with projects: the search bar with Open folder, then groups and projects.
package final class WelcomeListView: FlippedView, WelcomeRowActions {
    var onOpenFolder: (() -> Void)?
    /// Open folder on a server: the picker of the server named first; `nil` keeps Open folder on this Mac alone.
    var onOpenOnServer: ((String?) -> RemoteFolderModel?)?
    /// Opens the Workspace settings of the project rooted at the URL.
    var onWorkspaceSettings: ((URL) -> Void)?
    private let welcome: WelcomeStore
    /// The projects' servers, and the machine whose projects are listed.
    private let machines: MachinesModel?
    private let bar = Surface()
    private let search = WelcomeSearchField(placeholder: "Search projects")
    private let openButton = WelcomeOpenButton(title: "Open folder", shortcut: nil)
    private let scroll = ChromeScrollView()
    private let list = FlippedView()
    private let noMatch = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private var rows: [(row: WelcomeRow, view: any WelcomeListRow)] = []
    private var loop: ObservationLoop?
    /// The rows changed while the window was off screen; they are built when it shows again.
    private var isStale = false

    init(welcome: WelcomeStore, machines: MachinesModel? = nil) {
        self.welcome = welcome
        self.machines = machines
        super.init(frame: .zero)
        bar.dividers = [.bottom]
        search.field.delegate = self
        openButton.onPress = { [weak self] in self?.openFolder() }
        [search, openButton].forEach(bar.addSubview)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = list
        list.addSubview(noMatch)
        [scroll, bar].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Puts the cursor in the search field (⌘F); the first run shows no list to search.
    func focusSearch() {
        guard !isHidden else { return }
        window?.makeFirstResponder(search.field)
    }

    /// Builds the rows that changed while the window was off screen.
    func showLatest() {
        if isStale { render() }
    }

    private func render(_ wanted: [WelcomeRow]) {
        // Every agent's status reaches the rows; a window nobody sees does not rebuild them.
        guard window?.isVisible == true else {
            isStale = true
            return
        }
        isStale = false
        rows.forEach { $0.view.removeFromSuperview() }
        rows = wanted.map { row in
            let view: any WelcomeListRow =
                switch row {
                case .group(let group): GroupHeaderView(group, actions: self)
                case .newGroup(let count): NewGroupView(projects: count, actions: self)
                case .project(let project):
                    ProjectRowView(
                        project,
                        actions: self,
                        places: machines?.hasServers == true ? machines?.serverPlaces(of: project.root) ?? [] : []
                    )
                }
            list.addSubview(view)
            return (row, view)
        }
        if search.field.stringValue != welcome.query { search.field.stringValue = welcome.query }
        let query = welcome.query.trimmingCharacters(in: .whitespacesAndNewlines)
        noMatch.stringValue = "No projects match “\(query)”."
        noMatch.isHidden = !(rows.isEmpty && !query.isEmpty)
        needsLayout = true
        layoutSubtreeIfNeeded()
        // A name field that just opened takes the keyboard.
        DispatchQueue.main.async { [weak self] in
            self?.rows.forEach { $0.view.focusField() }
        }
    }

    private func render() {
        // With servers, Open folder asks for the machine first.
        openButton.showsChevron = opensOnServers
        render(
            Self.filtered(welcome.rows, by: machines, grouped: welcome.app.knownProjects.map { ($0.root, $0.group) })
        )
    }

    /// The rows of the projects on the machine Welcome is filtered by, and the headers of groups that keep some,
    /// each counting the projects it keeps; `grouped` is every known project's root and group.
    static func filtered(
        _ rows: [WelcomeRow],
        by machines: MachinesModel?,
        grouped: [(root: URL, group: String?)]
    ) -> [WelcomeRow] {
        guard let machines, machines.welcomeFilter != nil else { return rows }
        let kept = rows.filter { row in
            if case .project(let project) = row { return machines.showsOnWelcome(project.root) }
            return true
        }
        // A group header stays only over a project it still has.
        return kept.enumerated().compactMap { index, row in
            guard case .group(var group) = row else { return row }
            // A folded group lists no rows to look at: its projects are counted from the known ones.
            group.projects = machines.welcomeCount(ofGroup: group.name, in: grouped)
            if group.isCollapsed { return group.projects > 0 ? .group(group) : nil }
            let next = kept.indices.contains(index + 1) ? kept[index + 1] : nil
            if case .project(let project)? = next, project.group != nil { return .group(group) }
            return nil
        }
    }

    override package func layout() {
        super.layout()
        typealias Dims = WelcomeMetrics
        let barHeight = Dims.barPadding.height * 2 + Dims.primaryHeight + 1
        bar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: barHeight)
        let buttonWidth = openButton.intrinsicContentSize.width
        let inset = Dims.barPadding.width
        openButton.frame = NSRect(
            x: bounds.width - inset - buttonWidth,
            y: Dims.barPadding.height,
            width: buttonWidth,
            height: Dims.primaryHeight
        )
        search.frame = NSRect(
            x: inset,
            y: Dims.barPadding.height,
            width: max(0, openButton.frame.minX - DesignTokens.Space.s8 - inset),
            height: Dims.primaryHeight
        )
        scroll.frame = NSRect(x: 0, y: barHeight, width: bounds.width, height: max(0, bounds.height - barHeight))
        layoutList(width: scroll.contentSize.width)
    }

    private func layoutList(width: CGFloat) {
        typealias Dims = WelcomeMetrics
        let insets = Dims.listInsets
        let inner = width - insets.left - insets.right
        var y = insets.top
        // Projects listed under the name field of a new group belong to it.
        var underNewGroup = 0
        for (row, view) in rows {
            var indent: CGFloat = 0
            switch row {
            case .newGroup(let count):
                underNewGroup = count
            case .project(let project):
                if project.group != nil || underNewGroup > 0 { indent = Dims.groupIndent }
                underNewGroup = max(0, underNewGroup - 1)
            case .group:
                underNewGroup = 0
            }
            let height = view.height(forWidth: inner - indent)
            view.frame = NSRect(x: insets.left + indent, y: y, width: inner - indent, height: height)
            y += height
        }
        if !noMatch.isHidden {
            let lineHeight = DesignTokens.Text.small.lineHeight
            list.place(noMatch, x: insets.left + Dims.rowPadding, top: y, height: lineHeight, width: inner)
            y += lineHeight
        }
        list.frame = NSRect(x: 0, y: 0, width: width, height: max(y + insets.bottom, scroll.frame.height))
    }

    // MARK: - Row actions

    func toggleGroup(_ name: String) {
        welcome.toggleGroup(name)
    }

    func toggleProject(_ root: URL) {
        welcome.toggleExpanded(root)
    }

    func openProject(_ root: URL) {
        Task { await welcome.open(root) }
    }

    func cancelEditing() {
        welcome.cancelEditing()
    }

    func commitNewGroup(_ name: String) {
        welcome.commitNewGroup(name)
    }

    func commitProjectRename(_ name: String) {
        welcome.commitRename(name)
    }

    func commitGroupRename(_ name: String, field: WelcomeNameField) {
        guard !welcome.commitRenameGroup(name) else { return }
        // Empty or taken: the field stays open with a red border.
        field.border = Theme.Color.statusError
        field.reopen()
    }

    /// True while Open folder asks for the machine: there are servers to open a folder on.
    private var opensOnServers: Bool {
        onOpenOnServer != nil && machines?.hasServers == true
    }

    /// Open folder: the Finder's panel on this Mac alone; with servers, a menu of this Mac and the servers.
    private func openFolder() {
        guard opensOnServers, let window, let machines else {
            onOpenFolder?()
            return
        }
        var entries: [MenuEntry] = [
            .item(item("This Mac…", icon: .mac) { [weak self] in self?.onOpenFolder?() })
        ]
        for server in machines.servers {
            var row = item("\(server.name)…", icon: .server) { [weak self] in self?.openOnServer(server.name) }
            if case .offline(let since) = server.health { row.note = "offline since \(since)" }
            entries.append(.item(row))
        }
        show(PopupMenu(entries, width: WelcomeMetrics.menuWidth), in: window, at: nil, anchor: openButton)
    }

    /// The picker of the folders of the server named `name` over Welcome.
    private func openOnServer(_ name: String) {
        guard let window, let picker = onOpenOnServer?(name) else { return }
        MachineSheets.present(picker, over: window)
    }

    func projectMenu(_ row: WelcomeProjectRow, at point: NSPoint?, anchor: NSView) {
        guard let window else { return }
        let rename: () -> Void = { [weak self] in self?.welcome.beginRename(row.root) }
        let settings: () -> Void = { [weak self] in self?.onWorkspaceSettings?(row.root) }
        let reveal: () -> Void = { NSWorkspace.shared.activateFileViewerSelecting([row.root]) }
        let remove: () -> Void = { [weak self] in self?.welcome.app.removeKnownProject(row.root) }
        var entries: [MenuEntry] = [
            .item(moveToGroup(row)),
            .item(
                item(
                    "Rename…",
                    icon: .pencil,
                    hint: "Renames it in this list; the folder stays as it is",
                    action: rename
                )
            ),
            .item(item("Reveal in Finder", icon: .reveal, action: reveal)),
            .item(
                item("Workspace settings…", icon: .gear, action: settings)
            ),
        ]
        // A project that lives only on a server has no folder in the Finder.
        if machines?.serverOnly[row.root.standardizedFileURL] != nil { entries.remove(at: 2) }
        // Its machines' items have a group of their own: Remove from <machine>… is not Remove from list.
        let places =
            machines.map { machines in
                machines.placeEntries(
                    forProjectAt: row.root,
                    removable: machines.serverPlaces(of: row.root).map(\.machine.name)
                )
            } ?? []
        if !places.isEmpty { entries += [.divider] + places }
        entries += [
            .divider,
            .item(
                item(
                    "Remove from list",
                    icon: .close,
                    hint: "Files and sessions stay where they are; Open folder brings it back",
                    action: remove
                )
            ),
        ]
        show(PopupMenu(entries, width: WelcomeMetrics.menuWidth), in: window, at: point, anchor: anchor)
    }

    /// Move to group ›: its groups open in a submenu to the left of the project menu.
    private func moveToGroup(_ row: WelcomeProjectRow) -> MenuItem {
        var move = item("Move to group", icon: .folder, more: true) {}
        move.submenu = { [weak self] in self?.moveMenu(row) ?? PopupMenu([], width: WelcomeMetrics.submenuWidth) }
        return move
    }

    private func moveMenu(_ row: WelcomeProjectRow) -> PopupMenu {
        var entries: [MenuEntry] = welcome.app.groupNames.map { name in
            var entry = item(name) { [weak self] in self?.welcome.app.moveKnownProject(row.root, toGroup: name) }
            entry.tick = row.group == name
            return .item(entry)
        }
        if !entries.isEmpty { entries.append(.divider) }
        if row.group != nil {
            entries.append(
                .item(
                    item("No group", icon: .minus) { [weak self] in
                        self?.welcome.app.moveKnownProject(row.root, toGroup: nil)
                    }
                )
            )
        }
        entries.append(
            .item(
                item("New group…", icon: .plus) { [weak self] in
                    self?.welcome.beginNewGroup(.project(row.root))
                }
            )
        )
        entries.insert(.header("Move to group"), at: 0)
        return PopupMenu(entries, width: WelcomeMetrics.submenuWidth)
    }

    func groupMenu(_ row: WelcomeGroupRow, at point: NSPoint?, anchor: NSView) {
        guard let window else { return }
        let entries: [MenuEntry] = [
            .item(
                item("New group…", icon: .plus) { [weak self] in
                    self?.welcome.beginNewGroup(.empty)
                }
            ),
            .item(
                item("Rename group…", icon: .pencil) { [weak self] in
                    self?.welcome.beginRenameGroup(row.name)
                }
            ),
            .divider,
            .item(
                destructive(
                    "Delete group…",
                    hint:
                        "Removes the group; its \(row.projects == 1 ? "project moves" : "projects move") to the top level"
                ) { [weak self] in self?.deleteGroup(row) }
            ),
        ]
        show(PopupMenu(entries, width: WelcomeMetrics.menuWidth), in: window, at: point, anchor: anchor)
    }

    private func deleteGroup(_ row: WelcomeGroupRow) {
        // The row counts only what a search shows; all of the group's projects move.
        let projects = welcome.projectCount(inGroup: row.name)
        guard projects > 0, let window else {
            welcome.app.deleteGroup(row.name)
            return
        }
        let count = projects == 1 ? "Its project moves" : "Its \(projects) projects move"
        let body = TextDialogBody([
            TextLabel(
                "\(count) to the top level of the list. Files and sessions stay where they are.",
                style: DesignTokens.Text.body,
                color: Theme.Color.textBody
            )
            .wraps()
        ])
        let cancel = ChromeButton("Cancel", style: .plain)
        let delete = ChromeButton("Delete group", style: .destructive)
        let dialog = DialogView(
            title: "Delete group \(row.name)?",
            width: WelcomeMetrics.dialogWidth,
            body: body,
            hint: [.confirm("delete"), .cancel],
            buttons: [cancel, delete]
        )
        dialog.requiresCommandForDefault = true
        let close: () -> Void = { [weak dialog] in dialog?.close() }
        let confirm: () -> Void = { [weak self, weak dialog] in
            dialog?.close()
            self?.welcome.app.deleteGroup(row.name)
        }
        cancel.onPress = close
        dialog.onCancel = close
        delete.onPress = confirm
        dialog.onDefault = confirm
        dialog.show(in: window)
    }

    private func show(_ menu: PopupMenu, in window: NSWindow, at point: NSPoint?, anchor: NSView) {
        let row = anchor.superview
        setMenuOpen(row, true)
        let onClose: () -> Void = { [weak self, weak row] in self?.setMenuOpen(row, false) }
        if let point {
            menu.show(in: window, anchor: nil, placement: .at(point), onClose: onClose)
        } else {
            menu.show(
                in: window,
                anchor: anchor.convert(anchor.bounds, to: nil),
                placement: .belowTrailing,
                onClose: onClose
            )
        }
    }

    private func setMenuOpen(_ row: NSView?, _ open: Bool) {
        (row as? ProjectRowView)?.menuOpen = open
        (row as? GroupHeaderView)?.menuOpen = open
    }

    private func item(
        _ title: String,
        icon: Icon? = nil,
        hint: String? = nil,
        more: Bool = false,
        action: @escaping () -> Void
    )
        -> MenuItem
    {
        var item = MenuItem(title, icon: icon, hint: hint, action: action)
        item.showsMore = more
        return item
    }

    private func destructive(_ title: String, hint: String, action: @escaping () -> Void) -> MenuItem {
        var item = MenuItem(title, icon: .trash, hint: hint, action: action)
        item.isDestructive = true
        return item
    }
}

extension WelcomeListView: NSTextFieldDelegate {
    package func controlTextDidChange(_ notification: Notification) {
        welcome.query = search.field.stringValue
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        search.field.stringValue = ""
        welcome.query = ""
        return true
    }
}
