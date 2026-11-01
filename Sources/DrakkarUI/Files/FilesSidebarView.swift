import AppKit
import DrakkarCore
import DrakkarState

/// The Files sidebar: its header row with `Project | Changes` and the tree buttons, the copy picker under it (only
/// with workspaces, on its own row), and the tree of the copy.
package final class FilesSidebarView: FlippedView {
    private let store: FilesStore
    private let actions: FilesActions
    private let copyButton = CopyPickerButton()
    private let filter = SegmentedControl(
        [
            Segment("Project"),
            Segment("Changes"),
        ],
        selectedIndex: 0,
        compact: true
    )
    private let controls = TreeControls(locates: true, togglesExcluded: true)
    private let scroll = ChromeScrollView()
    private let table = TreeTableView()
    private var items: [TreeItem] = []
    private var menuRow: String?
    /// The row the keyboard is on, by id; `nil` puts it on the file of the active tab.
    private var cursor: String?
    /// The file the store asked to show, scrolled to once its row is in the table: another copy lists first.
    private var pendingReveal: TreeReveal?
    /// The store's request already taken into ``pendingReveal``.
    private var takenReveal: TreeReveal?
    private var loop: ObservationLoop?

    /// Creates the sidebar of `store`.
    init(store: FilesStore, actions: FilesActions) {
        self.store = store
        self.actions = actions
        super.init(frame: .zero)
        copyButton.onPress = { [weak self] in self?.showCopyMenu() }
        filter.onChange = { [weak store] index in store?.filter = index == 0 ? .project : .changes }
        controls.onLocate = { [weak self] in self?.revealActiveFile() }
        controls.onExpandAll = { [weak store] in store?.expandAll() }
        controls.onCollapseAll = { [weak store] in store?.collapseAll() }
        controls.onToggleExcluded = { [weak store] in store?.toggleExcludedShown() }
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tree"))
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: FilesMetrics.treeRowSpacing)
        table.selectionHighlightStyle = .none
        table.style = .plain
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.doubleAction = #selector(rowDoubleClicked)
        table.onFocus = { [weak self] in self?.render() }
        table.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        [filter, controls, copyButton, scroll].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { store.start() }
    }

    // MARK: - Render

    private func render() {
        if let reveal = store.treeReveal, reveal != takenReveal {
            takenReveal = reveal
            pendingReveal = reveal
        }
        copyButton.title = store.name(of: store.copyPath)
        copyButton.isHidden = store.copies.count < 2
        filter.selectedIndex = store.shownFilter == .project ? 0 : 1
        filter.setDisabledReason(store.isRepository ? nil : "Not a git repository: nothing to compare with", at: 1)
        let rows = store.rows
        controls.update(store.folds(of: rows), canLocate: store.active != nil, hidesExcluded: !store.showsExcluded)
        let loading = store.loadingFolders[store.copyPath] ?? []
        var next: [TreeItem] = rows.flatMap { row -> [TreeItem] in
            guard row.isFolder, row.isExpanded else { return [.row(row)] }
            if row.isUnreadable { return [.row(row), .unreadable(depth: row.depth + 1)] }
            guard loading.contains(row.path) else { return [.row(row)] }
            return [.row(row), .loading(depth: row.depth + 1)]
        }
        if let folder = store.newFileFolder {
            let parentIndex = next.firstIndex { item in
                if case .row(let row) = item { return row.isFolder && row.path == folder }
                return false
            }
            let depth: Int
            let index: Int
            if let parentIndex, case .row(let parent) = next[parentIndex] {
                depth = parent.depth + 1
                index = parentIndex + 1
            } else {
                depth = 0
                index = 0
            }
            next.insert(.newFile(folder: folder, depth: depth), at: index)
        }
        let activePath = store.active.flatMap { $0.copy == store.copyPath ? $0.path : nil }
        // Another tab shown, from the tree or elsewhere, brings the cursor to its file.
        if activePath != renderState.active { cursor = nil }
        let editing = store.renaming != nil || store.newFileFolder != nil
        let state = RenderState(
            active: activePath,
            renaming: store.renaming,
            menu: menuRow,
            current: currentID(in: rows, active: activePath),
            hasKeyboard: hasKeyboard && !editing
        )
        let editingRow = editing ? EditingRow(renaming: store.renaming, newFileFolder: store.newFileFolder) : nil
        // Reloading while a name is typed would make its field again and lose the typing, as on
        // every listing after a change on disk; the table catches up once the edit ends.
        if next != items || state != renderState, editingRow == nil || editingRow != shownEditing {
            items = next
            renderState = state
            shownEditing = editingRow
            table.reloadData()
            focusEditingRow()
        }
        if let pendingReveal, pendingReveal.copy != store.copyPath || revealRow(pendingReveal.path) {
            self.pendingReveal = nil
        }
        needsLayout = true
    }

    /// Select opened file: opens the active file's folders and scrolls to its row; the editor keeps the keyboard.
    private func revealActiveFile() {
        guard store.revealActive() != nil else { return }
        // The cursor follows the active file again, so its row is the one lit.
        cursor = nil
        render()
    }

    private struct RenderState: Equatable {
        var active: String?
        var renaming: String?
        var menu: String?
        /// Id of the row the keyboard is on.
        var current: String?
        var hasKeyboard = false
    }

    private var renderState = RenderState()

    /// The row whose name is being typed: a file renamed or the New file row of a folder.
    private struct EditingRow: Equatable {
        var renaming: String?
        var newFileFolder: String?
    }

    /// The edited row when the table was last reloaded.
    private var shownEditing: EditingRow?

    private var hasKeyboard: Bool {
        window?.firstResponder === table
    }

    /// The cursor's row, else the active file's when the tree shows it.
    private func currentID(in rows: [FileTreeRow], active: String?) -> String? {
        if let cursor, rows.contains(where: { $0.id == cursor }) { return cursor }
        return active.flatMap { path in rows.contains { $0.id == path } ? path : nil }
    }

    private var currentRow: FileTreeRow? {
        let rows = store.rows
        let active = store.active.flatMap { $0.copy == store.copyPath ? $0.path : nil }
        let id = currentID(in: rows, active: active)
        return rows.first { $0.id == id }
    }

    /// Scrolls the file's row to the middle unless it is already fully visible.
    ///
    /// - Returns: False when the table has no row for the file yet.
    @discardableResult
    private func revealRow(_ path: String) -> Bool {
        let index = items.firstIndex { item in
            if case .row(let row) = item { return row.id == path }
            return false
        }
        guard let index else { return false }
        let rect = table.rect(ofRow: index)
        if scroll.contentView.documentVisibleRect.contains(rect) { return true }
        let visible = scroll.contentView.bounds.height
        let maxY = max(0, table.bounds.height - visible)
        let y = min(max(0, rect.midY - visible / 2), maxY)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        return true
    }

    private func focusEditingRow() {
        guard store.renaming != nil || store.newFileFolder != nil else { return }
        for index in items.indices {
            guard let cell = table.view(atColumn: 0, row: index, makeIfNecessary: true) as? TreeCell,
                let field = cell.field
            else { continue }
            table.scrollRowToVisible(index)
            Task { @MainActor in field.beginEditing() }
            return
        }
    }

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let headerHeight: CGFloat = DesignTokens.Size.panelHeader
        let filterSize = filter.fittingSize
        filter.frame = NSRect(
            x: 0,
            y: (headerHeight - filterSize.height) / 2,
            width: filterSize.width,
            height: filterSize.height
        )
        let controlsWidth = controls.width
        controls.frame = NSRect(x: bounds.width - controlsWidth, y: 0, width: controlsWidth, height: headerHeight)
        var top = headerHeight
        if !copyButton.isHidden {
            top += Dims.pickerRowGap
            copyButton.frame = NSRect(x: 0, y: top, width: bounds.width, height: Dims.pickerRowHeight)
            top += Dims.pickerRowHeight
        }
        top += Dims.treeHeaderGap
        scroll.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    // MARK: - Actions

    /// A click selects the row and opens a file; a folder opens or closes from its chevron only.
    @objc private func rowClicked() {
        let index = table.clickedRow
        guard items.indices.contains(index), case .row(let row) = items[index] else { return }
        cursor = row.id
        if window?.firstResponder !== table { window?.makeFirstResponder(table) }
        if row.isFolder {
            // The second click of a double click is the double action's.
            if NSApp.currentEvent?.clickCount ?? 1 == 1, isOnChevron(row, index: index) { store.toggle(row) }
        } else {
            store.open(row.path, in: store.copyPath)
        }
        render()
    }

    /// A press from VoiceOver: a file opens as a click opens it; a folder opens or closes, as a click on its
    /// chevron does (a click elsewhere on a folder only selects it).
    private func pressed(_ row: FileTreeRow) {
        cursor = row.id
        if window?.firstResponder !== table { window?.makeFirstResponder(table) }
        if row.isFolder {
            store.toggle(row)
        } else {
            store.open(row.path, in: store.copyPath)
        }
        render()
    }

    /// A double click opens or closes a folder anywhere on its row.
    @objc private func rowDoubleClicked() {
        let index = table.clickedRow
        guard items.indices.contains(index), case .row(let row) = items[index], row.isFolder,
            !isOnChevron(row, index: index)
        else { return }
        store.toggle(row)
    }

    private func isOnChevron(_ row: FileTreeRow, index: Int) -> Bool {
        guard let event = NSApp.currentEvent else { return false }
        let x = table.convert(event.locationInWindow, from: nil).x
        let start = FilesMetrics.treeLeftPadding + CGFloat(row.depth) * FilesMetrics.treeIndent
        let slop = FilesMetrics.treeGap
        return x >= start - slop && x <= start + FilesMetrics.treeChevron + slop
    }

    // MARK: - Keys

    /// Arrows move through the tree, Return opens; the row menu's shortcuts act on the current row.
    private func handleKey(_ event: NSEvent) -> Bool {
        if handleShortcut(event) { return true }
        let plain = event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
        if plain, event.specialKey == .carriageReturn || event.specialKey == .enter {
            if let row = currentRow { activate(row) }
            return true
        }
        guard let key = event.treeKey else { return false }
        let rows = store.rows
        let index = rows.firstIndex { $0.id == renderState.current }
        switch TreeNavigation.step(key, from: index, in: rows.map(\.node)) {
        case .move(let target):
            cursor = rows[target].id
            render()
            scrollToCurrent()
        case .expand(let folder), .collapse(let folder):
            cursor = rows[folder].id
            store.toggle(rows[folder])
        case nil:
            break
        }
        // An arrow with nothing to do stays here rather than beep.
        return true
    }

    /// The tree's shortcuts: folding, the row menu's commands, ⌥⌘Z (Rollback…) and ⇧⌘F on a folder.
    private func handleShortcut(_ event: NSEvent) -> Bool {
        let keymap = store.project?.app?.settings.keymap ?? [:]
        if let fold = Keymap.foldCommand(pressedBy: event, in: keymap) {
            perform(fold)
            return true
        }
        if let command = Keymap.treeCommand(pressedBy: event, in: keymap) {
            if let row = currentRow { perform(command, on: row) }
            return true
        }
        if ChangedFilesTree.isRollbackKey(event) {
            if let row = currentRow { rollback(row) }
            return true
        }
        if isFindInFiles(event, keymap: keymap), let row = currentRow, row.isFolder, let project = store.project {
            actions.findInFiles(project, folder: row.path)
            return true
        }
        return false
    }

    /// Return: a file opens with the caret in it, a folder opens or closes.
    private func activate(_ row: FileTreeRow) {
        if row.isFolder {
            store.toggle(row)
            return
        }
        store.open(row.path, in: store.copyPath)
        if let project = store.project { actions.focusEditor(project) }
    }

    /// ⇧⌘F on a folder searches in it, as Find in folder says.
    private func isFindInFiles(_ event: NSEvent, keymap: [String: String]) -> Bool {
        Keymap.command("findInFiles", isPressedBy: event, in: keymap)
    }

    private func perform(_ fold: TreeFoldCommand) {
        switch fold {
        case .expandAll: store.expandAll()
        case .collapseAll: store.collapseAll()
        }
    }

    private func perform(_ command: TreeCommand, on row: FileTreeRow) {
        switch command {
        case .copyPath:
            CopyNotice.copy(store.absolutePath(row.path), as: row.isFolder ? .folderPath : .path, in: window)
        case .copyReference: CopyNotice.copy(Self.reference(row), as: .reference, in: window)
        case .reveal: TreeActions.reveal(store.absolutePath(row.path))
        case .rename: store.beginRename(row.path)
        case .delete: store.requestDelete(row)
        }
    }

    private func scrollToCurrent() {
        let index = items.firstIndex { item in
            if case .row(let row) = item { return row.id == renderState.current }
            return false
        }
        if let index { table.scrollRowToVisible(index) }
    }

    /// Ends a rename from the tree: the keyboard comes back to the tree, on the renamed row.
    private func commitRename(_ row: FileTreeRow, to name: String) {
        let parent = (row.path as NSString).deletingLastPathComponent
        let target = parent.isEmpty ? name : parent + "/" + name
        cursor = row.isFolder ? target + "/" : target
        window?.makeFirstResponder(table)
        Task { await store.rename(row.path, to: name) }
    }

    private func cancelEditing(_ cancel: () -> Void) {
        window?.makeFirstResponder(table)
        cancel()
    }

    private func showCopyMenu() {
        guard let window else { return }
        let entries: [MenuEntry] = store.copies.map { copy in
            var item = MenuItem(store.name(of: copy.path), icon: .branch) { [weak store] in
                store?.showCopy(copy.path)
            }
            item.iconColor = Theme.Color.statusRemote
            item.monoTitle = true
            item.note = copy.isMain ? "your tab" : "agent"
            item.tick = copy.path == store.copyPath
            return .item(item)
        }
        let menu = PopupMenu(entries, width: FilesMetrics.pickerMenuWidth)
        copyButton.isOn = true
        let closed: () -> Void = { [weak self] in self?.copyButton.isOn = false }
        let anchor = copyButton.convert(copyButton.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading, onClose: closed)
    }

    fileprivate func showMenu(for row: FileTreeRow, at point: NSPoint) {
        guard let window else { return }
        let entries = row.isFolder ? folderMenu(row) : fileMenu(row)
        let menu = PopupMenu(entries, width: Metrics.rowMenuWidth)
        menuRow = row.id
        // The menu's row is the one its shortcuts act on afterwards.
        cursor = row.id
        render()
        menu.show(in: window, anchor: nil, placement: .at(point)) { [weak self] in
            self?.menuRow = nil
            self?.render()
        }
    }

    /// Opens the menu of the row `id` under it and puts the keyboard there, as a right-click would.
    package func showMenu(forRow id: String) {
        // First: taking the keyboard redraws the rows.
        window?.makeFirstResponder(table)
        guard let index = items.firstIndex(where: { if case .row(let row) = $0 { row.id == id } else { false } }),
            case .row(let row) = items[index],
            let cell = table.view(atColumn: 0, row: index, makeIfNecessary: true)
        else { return }
        let frame = cell.convert(cell.bounds, to: nil)
        showMenu(for: row, at: NSPoint(x: frame.minX + DesignTokens.Space.s24, y: frame.minY))
    }

    private func fileMenu(_ row: FileTreeRow) -> [MenuEntry] {
        let copy = store.copyPath
        let open: () -> Void = { [weak store] in store?.open(row.path, in: copy) }
        var entries: [MenuEntry] = [.item(MenuItem("Open", icon: .file, action: open))]
        if store.isInRepository(row.path, in: copy), let project = store.project {
            let review: () -> Void = { [weak self] in self?.actions.review(project, copy, file: row.path) }
            entries.append(.item(MenuItem("Open in Review", icon: .review, action: review)))
        }
        return entries + rowEntries(row)
    }

    private func folderMenu(_ row: FileTreeRow) -> [MenuEntry] {
        let copy = store.copyPath
        let newFile: () -> Void = { [weak store] in store?.beginNewFile(in: row.path) }
        let find: () -> Void = { [weak self] in
            guard let self, let project = self.store.project else { return }
            self.actions.findInFiles(project, folder: row.path)
        }
        let keymap = store.project?.app?.settings.keymap ?? [:]
        let findKeys = Keymap.keys(ofCommand: "findInFiles", in: keymap)
        var entries: [MenuEntry] = [
            .item(MenuItem("New file…", icon: .newFile, action: newFile)),
            .item(MenuItem("Find in folder", icon: .search, key: findKeys, action: find)),
        ]
        // Review opens on the folder's first changed file; a folder without changes has nothing to show there.
        if store.isRepository, let project = store.project, let first = store.firstChange(in: row.path) {
            let review: () -> Void = { [weak self] in self?.actions.review(project, copy, file: first) }
            entries.append(.item(MenuItem("Open in Review", icon: .review, action: review)))
        }
        return entries + rowEntries(row)
    }

    /// The items files and folders share, with the tree's shortcuts.
    private func rowEntries(_ row: FileTreeRow) -> [MenuEntry] {
        let keymap = store.project?.app?.settings.keymap ?? [:]
        func item(_ command: TreeCommand, _ title: String, _ icon: Icon, hint: String?) -> MenuItem {
            MenuItem(title, icon: icon, key: Keymap.keys(of: command, in: keymap), hint: hint) { [weak self] in
                self?.perform(command, on: row)
            }
        }
        let atHint = "Copies \(Self.reference(row)) to paste into an agent prompt"
        var delete = item(.delete, "Delete…", .trash, hint: nil)
        delete.isDestructive = true
        return [
            .item(item(.copyPath, "Copy path", .copy, hint: store.absolutePath(row.path))),
            .item(item(.copyReference, TreeCommand.copyReference.command.name, .at, hint: atHint)),
            .item(item(.reveal, "Reveal in Finder", .reveal, hint: nil)),
            .divider,
            .item(item(.rename, "Rename…", .pencil, hint: nil)),
        ] + (rollbackItem(row).map { [.item($0)] } ?? []) + [.item(delete)]
    }

    /// Rollback… of a row, as on CHANGED FILES in Review: greyed with the reason when there is nothing
    /// uncommitted to take back; `nil` outside git, where nothing goes back.
    private func rollbackItem(_ row: FileTreeRow) -> MenuItem? {
        guard store.isInRepository(row.path, in: store.copyPath) else { return nil }
        let state = store.rollback(of: row.path, isFolder: row.isFolder)
        var item = MenuItem("Rollback…", icon: .rollback, key: "⌥⌘Z") { [weak self] in self?.rollback(row) }
        item.isEnabled = state == .available
        item.hint = Self.rollbackHint(state)
        return item
    }

    /// The tooltip of Rollback…: what it does, or why there is nothing to do.
    static func rollbackHint(_ state: TreeRollback) -> String {
        switch state {
        case .available: "Undo the changes: a dialog with the files to check"
        case .untracked: "Not in git yet: nothing to go back to. Delete… removes it."
        case .clean: "No uncommitted changes — nothing to roll back"
        }
    }

    /// Opens Rollback Changes on the shown copy with the row's file, or its folder's files, checked.
    private func rollback(_ row: FileTreeRow) {
        guard let project = store.project, store.isInRepository(row.path, in: store.copyPath),
            store.rollback(of: row.path, isFolder: row.isFolder) == .available
        else { return }
        let scope: ReviewScope = row.isFolder ? .folder(row.path) : .file(row.path)
        actions.rollback(project, store.copyPath, scope: scope)
    }

    private static func reference(_ row: FileTreeRow) -> String {
        TreeActions.reference(row.path, isFolder: row.isFolder)
    }
}

// MARK: - Table

/// The tree's table: says when it gains or loses the keyboard and hands its keys to the sidebar.
private final class TreeTableView: NSTableView {
    var onFocus: (() -> Void)?
    /// Returns true for a key it handled.
    var onKey: ((NSEvent) -> Bool)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    // ⌘-shortcuts come here before the app menu; only while the tree has the keyboard.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// A row of the tree table.
private enum TreeItem: Equatable {
    case row(FileTreeRow)
    /// The name field of New file….
    case newFile(folder: String, depth: Int)
    /// Loading… under a folder whose first read from disk is slow.
    case loading(depth: Int)
    /// The lock line under an open folder that could not be read.
    case unreadable(depth: Int)
}

extension FilesSidebarView: NSTableViewDataSource, NSTableViewDelegate {
    package func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard items.indices.contains(row) else { return FilesMetrics.treeRowHeight }
        switch items[row] {
        case .row(let item) where item.path == store.renaming && !item.isFolder:
            return TreeCell.editingHeight
        case .row(let item) where item.path == store.renaming:
            return TreeCell.editingHeight
        case .newFile:
            return TreeCell.editingHeight
        default:
            return FilesMetrics.treeRowHeight
        }
    }

    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let cell = TreeCell()
        switch items[row] {
        case .row(let item):
            if item.path == store.renaming {
                cell.showRename(item) { [weak self] name in
                    self?.commitRename(item, to: name)
                } cancel: { [weak self] in
                    self?.cancelEditing { self?.store.cancelRename() }
                }
            } else {
                let isCurrent = item.id == renderState.current
                cell.show(
                    item,
                    isActive: !item.isFolder && item.path == renderState.active,
                    highlight: isCurrent
                        ? (renderState.hasKeyboard ? Theme.Color.surfaceSelected : Theme.Color.surfaceSelectedInactive)
                        : nil,
                    menuOpen: item.id == menuRow
                )
                cell.onMenu = { [weak self] point in
                    guard let self else { return }
                    self.showMenu(for: item, at: point)
                }
                cell.onPress = { [weak self] in self?.pressed(item) }
            }
        case .newFile(let folder, let depth):
            cell.showNewFile(depth: depth) { [weak store] name in
                Task { await store?.createFile(named: name) }
            } cancel: { [weak self] in
                self?.cancelEditing { self?.store.cancelNewFile() }
            }
            _ = folder
        case .loading(let depth):
            cell.showNote("Loading…", depth: depth)
        case .unreadable(let depth):
            cell.showNote("No permission to read this folder", icon: .lock, depth: depth)
        }
        return cell
    }

    package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        false
    }
}

/// One tree row: chevron, icon, name in its git colour; right-click opens the row's menu.
///
/// To VoiceOver a row is a button named by its path and mark: `src/`, `.env · ignored`.
final class TreeCell: Surface {
    static let editingHeight = Scale.length(44)
    var onMenu: ((NSPoint) -> Void)?
    /// What VoiceOver's press does; a note or a name field has none and is no button.
    var onPress: (() -> Void)?
    private var spokenName: String?
    private(set) var field: InlineRenameField?
    private let chevron = IconView(.chevronRight, size: FilesMetrics.treeChevron, color: Theme.Color.textMuted)
    private let icon = FileIconView()
    private let label = TextLabel("", font: FilesFonts.row, color: Theme.Color.textBody)
    /// The arrow on a link's icon, on a patch of the sidebar's colour.
    private let linkBadge = Surface(background: Theme.Color.surfaceSidebar, cornerRadius: DesignTokens.Radius.xs)
    private let linkArrow = IconView(.symlink, size: FilesMetrics.treeLinkBadge, color: Theme.Color.textBody)
    /// Where a link points: `→ ../shared`.
    private let target = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private var depth = 0
    /// A note's icon stands in place of the chevron and folder icon.
    private var isNote = false

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        linkBadge.addSubview(linkArrow)
        linkBadge.isHidden = true
        target.isHidden = true
        [chevron, icon, linkBadge, label, target].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// `highlight` marks the row the keyboard is on: brighter while the tree has the keyboard.
    func show(_ row: FileTreeRow, isActive: Bool, highlight: RGBA?, menuOpen: Bool) {
        depth = row.depth
        chevron.isHidden = !row.isFolder || row.isLoop
        chevron.icon = row.isExpanded ? .chevronDown : .chevronRight
        icon.content = row.isFolder ? .folder : FileIconContent(fileName: row.name)
        icon.outlineSize = row.isFolder ? FilesMetrics.treeIcon : FileIcon.outline
        icon.outlineColor = row.isDimmed ? Theme.Color.statusIdle : Theme.Color.textMuted
        icon.isIgnored = row.isDimmed
        label.stringValue = row.name
        label.font = row.isFolder ? FilesFonts.folder : FilesFonts.row
        let markColor = row.isDimmed ? Theme.Color.textMuted : Self.color(of: row.mark)
        label.color = markColor ?? (isActive ? Theme.Color.textPrimary : Theme.Color.textBody)
        linkBadge.isHidden = row.link == nil
        target.isHidden = row.link == nil
        target.stringValue = row.link.map { "→ " + $0 } ?? ""
        background = menuOpen ? Theme.Color.surfaceSelected : highlight
        if let link = row.link {
            toolTip = "\(row.name) → \(link) (symbolic link)"
        } else {
            toolTip = row.word.map { "\(row.path) · \($0)" }
        }
        showsPointingHand = true
        spokenName = Self.spokenName(of: row)
    }

    /// The row's path, a folder's with its `/`, then its mark: `src/`, `.env · ignored`, `vendor/ · excluded`.
    static func spokenName(of row: FileTreeRow) -> String {
        row.id + (row.word.map { " · \($0)" } ?? "")
    }

    /// A muted line in place of a row's name, such as Loading…, with an icon where the folder's would be.
    func showNote(_ text: String, icon noteIcon: Icon? = nil, depth: Int) {
        self.depth = depth
        isNote = true
        chevron.isHidden = true
        icon.isHidden = noteIcon == nil
        if let noteIcon { icon.content = .outline(noteIcon) }
        label.stringValue = text
        label.font = FilesFonts.row
        label.color = Theme.Color.textMuted
    }

    func showRename(_ row: FileTreeRow, commit: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        depth = row.depth
        let field = InlineRenameField(text: row.name, font: FilesFonts.row)
        field.onCommit = commit
        field.onCancel = cancel
        install(field)
    }

    func showNewFile(depth: Int, commit: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        self.depth = depth
        let field = InlineRenameField(text: "", font: FilesFonts.row)
        field.onCommit = commit
        field.onCancel = cancel
        install(field)
    }

    private func install(_ field: InlineRenameField) {
        [chevron, icon, label].forEach { $0.isHidden = true }
        self.field = field
        addSubview(field)
    }

    static func color(of mark: GitMark?) -> RGBA? {
        switch mark {
        case .modified: Theme.Color.statusWorking
        case .added: Theme.Color.statusDone
        case .untracked, .conflicted: Theme.Color.statusError
        case .ignored: Theme.Color.textMuted
        case nil: nil
        }
    }

    override func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = Dims.treeRowHeight
        var x = Dims.treeLeftPadding + CGFloat(depth) * Dims.treeIndent
        if let field {
            field.frame = NSRect(x: x, y: 0, width: bounds.width - x - Dims.treeLeftPadding, height: bounds.height)
            return
        }
        chevron.frame = NSRect(
            x: x,
            y: (height - Dims.treeChevron) / 2,
            width: Dims.treeChevron,
            height: Dims.treeChevron
        )
        x += Dims.treeChevron + Dims.treeGap
        if isNote {
            // A note lines up with the icons of the folder's rows; its own icon is 13 points.
            icon.frame = NSRect(
                x: x,
                y: (height - Dims.treeNoteIcon) / 2,
                width: Dims.treeNoteIcon,
                height: Dims.treeNoteIcon
            )
            if !icon.isHidden { x += Dims.treeNoteIcon + Dims.treeGap }
            place(label, x: x, height: height, width: bounds.width - x - Dims.tabRightPadding)
            return
        }
        let slot = FileIcon.slot
        icon.frame = NSRect(x: x, y: (height - slot) / 2, width: slot, height: slot)
        // The badge sits on the corner of the icon's outline, not of the slot.
        let side = icon.outlineSize
        let outline = icon.frame.insetBy(dx: (slot - side) / 2, dy: (slot - side) / 2)
        let badge = Dims.treeLinkBadge
        linkBadge.frame = NSRect(
            x: outline.maxX + Dims.treeLinkBadgeOffset - badge,
            y: outline.maxY + Dims.treeLinkBadgeOffset - badge,
            width: badge,
            height: badge
        )
        linkArrow.frame = linkBadge.bounds
        x += slot + Dims.treeGap
        let available = bounds.width - x - Dims.tabRightPadding
        guard !target.isHidden else {
            place(label, x: x, height: height, width: available)
            return
        }
        // The target sits at the row's right end.
        let targetWidth = min(target.fittingWidth, available / 2)
        place(label, x: x, height: height, width: available - targetWidth - Dims.treeGap)
        place(target, x: x + available - targetWidth, height: height, width: targetWidth)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard field == nil else { return }
        let point = event.locationInWindow
        onMenu?(point)
    }

    override func isAccessibilityElement() -> Bool { spokenName != nil && field == nil }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? { spokenName }

    /// Opens the file as a click does, or opens or closes the folder as its chevron does.
    override func accessibilityPerformPress() -> Bool {
        guard field == nil, let onPress else { return false }
        onPress()
        return true
    }
}

/// The copy picker above the tree: branch icon, the copy's name in mono, a chevron.
private final class CopyPickerButton: Surface {
    var onPress: (() -> Void)?
    var title = "" {
        didSet {
            label.stringValue = title
            needsLayout = true
        }
    }
    var isOn = false {
        didSet { background = isOn ? Theme.Color.surfaceSelected : nil }
    }
    private let icon = IconView(.branch, size: FilesMetrics.pickerIcon, color: Theme.Color.statusRemote)
    private let label = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    private let chevron = IconView(.chevronDown, size: FilesMetrics.pickerChevron, color: Theme.Color.textMuted)

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        [icon, label, chevron].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = bounds.height
        var x = DesignTokens.Space.s6
        icon.frame = NSRect(x: x, y: (height - Dims.pickerIcon) / 2, width: Dims.pickerIcon, height: Dims.pickerIcon)
        x += Dims.pickerIcon + DesignTokens.Space.s6
        let available = bounds.width - x - Dims.pickerChevron - DesignTokens.Space.s6 * 2
        let width = min(label.fittingWidth, available)
        place(label, x: x, height: height, width: width)
        x += width + DesignTokens.Space.s2
        chevron.frame = NSRect(
            x: x,
            y: (height - Dims.pickerChevron) / 2,
            width: Dims.pickerChevron,
            height: Dims.pickerChevron
        )
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }
}
