import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The Files panel's content: its header row with `Project | Changes` and the tree buttons, the copy the tree shows
/// under it (only with workspaces, on its own row: the copy of the tab in front), and the tree of the copy.
package final class FilesSidebarView: FlippedView, SidebarPaddedContent {
    let store: FilesStore
    let actions: FilesActions
    private let copyButton = CopyLabel()
    private let filter = SegmentedControl(
        [
            Segment("Project"),
            Segment("Changes"),
        ],
        selectedIndex: 0,
        size: .small
    )
    private let controls = TreeControls(locates: true, togglesExcluded: true)
    private let scroll = ChromeScrollView()
    private let table = TreeTableView()
    private var items: [TreeItem] = []
    private var menuRow: String?
    /// The rule git ignores the menu's row by, once git said, which Git › names on its greyed Adds.
    package internal(set) var menuIgnoreRule: (row: String, rule: IgnoreRule?)?
    /// The row the keyboard is on, by id; `nil` puts it on the file of the active tab.
    private var cursor: String?
    /// The file or folder the store asked to show, scrolled to once its row is in the table: another copy lists first.
    private var pendingReveal: TreeReveal?
    /// The store's request already taken into ``pendingReveal``.
    private var takenReveal: TreeReveal?
    /// The project's tab in front as ``pendingReveal`` was taken.
    private var revealTab: UUID?
    /// The store's Rename… or New file… as of the last render.
    private var shownNameForm: FileNameForm?
    /// The question of Send to, Replace N files on <machine>, while it is open.
    private var sendDialog: DialogView?
    /// The store's question the dialog shows; one answered stays until the store moves on, so it does not open again.
    private var shownSendRequest: FileSendRequest?
    private var loop: ObservationLoop?

    /// Creates the sidebar of `store`.
    init(store: FilesStore, actions: FilesActions) {
        self.store = store
        self.actions = actions
        super.init(frame: .zero)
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
        scroll.clipInsets = NSEdgeInsets(
            top: 0,
            left: Metrics.sidebarPadding,
            bottom: 0,
            right: Metrics.sidebarTrailingPadding
        )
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
        guard window != nil else { return }
        store.start()
        // A reveal that takes the keyboard waits for the window.
        if pendingReveal?.takesKeyboard == true { render() }
    }

    // MARK: - Render

    private func render() {
        if let reveal = store.treeReveal, reveal != takenReveal {
            takenReveal = reveal
            pendingReveal = reveal
            revealTab = store.project?.activeTabID
        }
        copyButton.title = store.name(of: store.copyPath)
        copyButton.machine = store.project.flatMap { actions.machine(of: store.copyPath, in: $0) }
        copyButton.isHidden = store.copies.count < 2
        filter.selectedIndex = store.shownFilter == .project ? 0 : 1
        filter.setDisabledReason(store.isRepository ? nil : "Not a git repository: nothing to compare with", at: 1)
        let rows = store.rows
        controls.update(store.folds(of: rows), canLocate: store.active != nil, hidesExcluded: !store.showsExcluded)
        let loading = store.treeListings.loadingFolders[store.copyPath] ?? []
        let next: [TreeItem] = rows.flatMap { row -> [TreeItem] in
            guard row.isFolder, row.isExpanded else { return [.row(row)] }
            if row.isUnreadable { return [.row(row), .unreadable(depth: row.depth + 1)] }
            guard loading.contains(row.path) else { return [.row(row)] }
            return [.row(row), .loading(depth: row.depth + 1)]
        }
        let activePath = store.active.flatMap { $0.copy == store.copyPath ? $0.path : nil }
        // Another tab shown, from the tree or elsewhere, brings the cursor to its file.
        if activePath != renderState.active { cursor = nil }
        dropStaleReveal(in: rows)
        let revealed = pendingReveal.flatMap { shownRow(of: $0, in: rows) }
        if let revealed, pendingReveal?.takesKeyboard == true { cursor = revealed.id }
        followNameForm()
        presentSendDialog()
        let state = RenderState(
            active: activePath,
            menu: menuRow,
            current: currentID(in: rows, active: activePath),
            hasKeyboard: hasKeyboard
        )
        if next != items || state != renderState {
            items = next
            renderState = state
            table.reloadData()
        }
        if let reveal = pendingReveal, reveal.copy != store.copyPath {
            pendingReveal = nil
        } else if let reveal = pendingReveal, let revealed, !reveal.takesKeyboard || window != nil {
            pendingReveal = nil
            revealRow(revealed.id)
            if reveal.takesKeyboard { takeKeyboard(on: revealed) }
        }
        needsLayout = true
    }

    /// Drops a reveal that takes the keyboard once its row will not come by itself.
    ///
    /// That is when the tree read its place without it, or another tab came to the front: shown later, by the eye
    /// button or a late read, the row would move the cursor and take the keyboard from wherever the user went on.
    private func dropStaleReveal(in rows: [FileTreeRow]) {
        guard let reveal = pendingReveal, reveal.takesKeyboard else { return }
        let missing = reveal.copy == store.copyPath && Self.row(of: reveal, in: rows) == nil && store.hasListed(reveal)
        if missing || store.project?.activeTabID != revealTab { pendingReveal = nil }
    }

    /// The row of `reveal` among the shown copy's rows; one that takes the keyboard only once the tree read its place:
    /// a folder git's lists vouch for may hold nothing the tree shows.
    private func shownRow(of reveal: TreeReveal, in rows: [FileTreeRow]) -> FileTreeRow? {
        guard reveal.copy == store.copyPath, !reveal.takesKeyboard || store.hasListed(reveal) else { return nil }
        return Self.row(of: reveal, in: rows)
    }

    /// The row a reveal asks for: a file's own, a folder's or the joined row (`Sources/Drakkar`) it is part of.
    private static func row(of reveal: TreeReveal, in rows: [FileTreeRow]) -> FileTreeRow? {
        guard reveal.isFolder else { return rows.first { $0.id == reveal.path } }
        return rows.first { $0.isFolder && $0.chain.contains(reveal.path) }
    }

    /// Opens a revealed folder whose row joins folders below it, then gives the tree the keyboard.
    private func takeKeyboard(on row: FileTreeRow) {
        if row.isFolder, !row.isExpanded { store.toggle(row) }
        // On the next turn: the window showing the Files panel in this one puts the keyboard in the tab in front.
        Task { @MainActor [weak self] in
            guard let self, let window = self.window, window.firstResponder !== self.table else { return }
            window.makeFirstResponder(self.table)
        }
    }

    /// Select opened file: opens the active file's folders and scrolls to its row; the editor keeps the keyboard.
    private func revealActiveFile() {
        guard store.revealActive() != nil else { return }
        // The cursor follows the active file again, so its row is the one lit.
        cursor = nil
        render()
    }

    /// Brings the keyboard back to the tree as Rename… closes, the cursor on what was renamed, or as a form is left
    /// with Esc; a file New file… made opens in its tab, which takes the keyboard.
    private func followNameForm() {
        let form = store.fileNameForm
        guard form !== shownNameForm else { return }
        let closed = shownNameForm
        shownNameForm = form
        guard form == nil, let closed else { return }
        // Esc leaves a form typing; one still busy has applied its name.
        if closed.isBusy {
            guard closed.kind != .new else { return }
            cursor = closed.kind == .directory ? closed.targetPath + "/" : closed.targetPath
        }
        window?.makeFirstResponder(table)
    }

    private struct RenderState: Equatable {
        var active: String?
        var menu: String?
        /// Id of the row the keyboard is on.
        var current: String?
        var hasKeyboard = false
    }

    private var renderState = RenderState()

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

    /// Scrolls the row to the middle unless it is already fully visible.
    private func revealRow(_ id: String) {
        let index = items.firstIndex { item in
            if case .row(let row) = item { return row.id == id }
            return false
        }
        guard let index else { return }
        let rect = table.rect(ofRow: index)
        if scroll.contentView.documentVisibleRect.contains(rect) { return }
        let visible = scroll.contentView.bounds.height
        let maxY = max(0, table.bounds.height - visible)
        let y = min(max(0, rect.midY - visible / 2), maxY)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let headerHeight: CGFloat = DesignTokens.Size.panelHeader
        let left = Metrics.sidebarPadding
        let right = bounds.width - Metrics.sidebarTrailingPadding
        let filterSize = filter.fittingSize
        filter.frame = NSRect(
            x: left,
            y: (headerHeight - filterSize.height) / 2,
            width: filterSize.width,
            height: filterSize.height
        )
        // A narrow panel drops tree buttons rather than lay them over Project | Changes.
        let controlsWidth = controls.fit(in: right - filter.frame.maxX - DesignTokens.Space.s8)
        controls.frame = NSRect(x: right - controlsWidth, y: 0, width: controlsWidth, height: headerHeight)
        var top = headerHeight
        if !copyButton.isHidden {
            top += Dims.pickerRowGap
            copyButton.frame = NSRect(x: left, y: top, width: right - left, height: Dims.pickerRowHeight)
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
        } else if !row.isDeleted {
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
        } else if !row.isDeleted {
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
        // A little room left of the chevron; on its right only the gap up to the icon.
        return x >= start - FilesMetrics.treeGap && x <= start + FilesMetrics.treeChevron + FilesMetrics.treeChevronGap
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
        let keymap = store.project?.windowApp?.settings.keymap ?? [:]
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
        guard !row.isDeleted else { return }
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
        // A deleted file is only a path: there is nothing on disk to reveal, rename or delete.
        if row.isDeleted, ![.copyPath, .copyReference].contains(command) { return }
        switch command {
        case .copyPath:
            let path = store.absolutePath(row.path)
            let file = store.project?.isServerPlace == false ? URL(filePath: path) : nil
            CopyNotice.copy(path, as: row.isFolder ? .folderPath : .path, in: window, file: file)
        case .copyReference: CopyNotice.copy(Self.reference(row), as: .reference, in: window)
        case .reveal: TreeActions.reveal(store.absolutePath(row.path))
        case .rename: store.beginRename(row.path, isFolder: row.isFolder)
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

    fileprivate func showMenu(for row: FileTreeRow, at point: NSPoint) {
        guard let window else { return }
        let entries = row.isFolder ? folderMenu(row) : fileMenu(row)
        let menu = PopupMenu(entries, width: Metrics.rowMenuWidth)
        menuRow = row.id
        // The menu's row is the one its shortcuts act on afterwards.
        cursor = row.id
        render()
        askIgnoreRule(of: row)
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
        var entries: [MenuEntry] = row.isDeleted ? [] : [.item(MenuItem("Open", icon: .file, action: open))]
        if store.isInRepository(row.path, in: copy), let project = store.project {
            let review: () -> Void = { [weak self] in self?.actions.review(project, copy, file: row.path) }
            entries.append(.item(MenuItem("Open in Review", icon: .review, action: review)))
        }
        if !row.isDeleted {
            let ask: () -> Void = { [weak store] in
                store?.project?.askInPanel(about: AskCode(path: row.path), in: copy)
            }
            entries.append(.item(MenuItem(AskPanelText.askAbout(nil), icon: .ask, action: ask)))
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
        let keymap = store.project?.windowApp?.settings.keymap ?? [:]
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

    /// The items files and folders share, with the tree's shortcuts; a deleted file's are its path and Git, whose
    /// Rollback… brings it back.
    private func rowEntries(_ row: FileTreeRow) -> [MenuEntry] {
        let keymap = store.project?.windowApp?.settings.keymap ?? [:]
        func item(_ command: TreeCommand, _ title: String, _ icon: Icon, hint: String?) -> MenuItem {
            MenuItem(title, icon: icon, key: Keymap.keys(of: command, in: keymap), hint: hint) { [weak self] in
                self?.perform(command, on: row)
            }
        }
        let atHint = "Copies \(Self.reference(row)) to paste into an agent prompt"
        var delete = item(.delete, "Delete…", .trash, hint: nil)
        delete.isDestructive = true
        let paths: [MenuEntry] = [
            .item(item(.copyPath, "Copy path", .copy, hint: store.absolutePath(row.path))),
            .item(item(.copyReference, TreeCommand.copyReference.command.name, .at, hint: atHint)),
        ]
        guard !row.isDeleted else { return paths + gitEntries(row) }
        return paths + [.item(item(.reveal, "Reveal in Finder", .reveal, hint: nil))]
            + sendEntries(row) + exclusionEntries(row) + gitEntries(row) + [
                .divider,
                .item(item(.rename, "Rename…", .pencil, hint: nil)),
                .item(delete),
            ]
    }

    /// Mark as excluded on a folder, Cancel exclusion on an excluded one, in a group of their own; none on a file or a
    /// folder inside an excluded one, where either would change nothing.
    private func exclusionEntries(_ row: FileTreeRow) -> [MenuEntry] {
        guard row.isFolder, !row.isInsideExcluded, let project = store.project else { return [] }
        let folder = row.id
        let roots = store.nestedRoots(of: store.copyPath)
        let item: MenuItem
        if row.excludesItself {
            item = MenuItem(
                "Cancel exclusion",
                icon: .eye,
                hint: "Only in this project: the Files tree, Open file and Find in files read it again"
            ) { project.cancelExclusion(folder, roots: roots) }
        } else {
            let showsExcluded = store.showsExcluded
            item = MenuItem(
                "Mark as excluded",
                icon: .eyeOff,
                hint: "Only in this project; the folders every project leaves out are in Settings › Files"
            ) { project.markExcluded(folder, showsExcluded: showsExcluded) }
        }
        return [.divider, .item(item)]
    }

    /// Send to <machine> in a group of its own, or Send to › with the project's other machines, one that does not
    /// answer greyed; none while the project lives on one machine.
    private func sendEntries(_ row: FileTreeRow) -> [MenuEntry] {
        let targets = store.sendTargets
        guard let only = targets.first else { return [] }
        var item: MenuItem
        if targets.count == 1 {
            item = sendItem(row, to: only, title: "Send to \(only.name)")
        } else {
            item = MenuItem("Send to", icon: .server)
            item.showsMore = true
            item.submenu = { [weak self] in
                let entries: [MenuEntry] = targets.compactMap { target in
                    guard let self else { return nil }
                    var line = self.sendItem(row, to: target, title: target.name)
                    line.iconColor = Theme.Color.textMuted
                    return .item(line)
                }
                return PopupMenu(entries, width: FilesMetrics.sendMenuWidth)
            }
        }
        // Nothing leaves a place whose server does not answer.
        if let offline = store.project.flatMap({ actions.offline($0) }) {
            item.isEnabled = false
            item.submenu = nil
            item.showsMore = false
            item.hint = offline.refusal
        }
        return [.divider, .item(item)]
    }

    /// The item that sends `row` to `target`: greyed with `offline` while its machine does not answer.
    private func sendItem(_ row: FileTreeRow, to target: FileSendTarget, title: String) -> MenuItem {
        var item = MenuItem(title, icon: target.isThisMac ? .mac : .server) { [store] in
            Task { await store.send(row.path, isFolder: row.isFolder, to: target) }
        }
        if !target.isReachable {
            item.isEnabled = false
            item.note = "offline"
        }
        return item
    }

    /// Shows the store's question of Send to, the answer going to that very question; none closes it.
    private func presentSendDialog() {
        let request = store.sendRequest
        guard request != shownSendRequest else { return }
        sendDialog?.close()
        sendDialog = nil
        shownSendRequest = nil
        guard let request, let window else { return }
        shownSendRequest = request
        let dialog = SendDialog.make(request) { [weak self, store] confirmed in
            self?.sendDialog?.close()
            self?.sendDialog = nil
            Task { await store.answerSend(request, confirmed) }
        }
        sendDialog = dialog
        dialog.show(in: window)
    }

    /// Rollback… of a row, as on CHANGED FILES in Review: greyed with the reason when there is nothing
    /// uncommitted to take back or the place's server does not answer; `nil` outside git, where nothing goes back.
    func rollbackItem(_ row: FileTreeRow) -> MenuItem? {
        guard store.isInRepository(row.path, in: store.copyPath) else { return nil }
        let state = store.rollback(of: row.path, isFolder: row.isFolder)
        var item = MenuItem("Rollback…", icon: .rollback, key: "⌥⌘Z") { [weak self] in self?.rollback(row) }
        item.isEnabled = state == .available
        item.hint = Self.rollbackHint(state)
        if let offline = store.project.flatMap({ actions.offline($0) }) {
            item.isEnabled = false
            item.hint = offline.refusal
        }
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
        guard let project = store.project, actions.offline(project) == nil,
            store.isInRepository(row.path, in: store.copyPath),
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
        FilesMetrics.treeRowHeight
    }

    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let cell = TreeCell()
        switch items[row] {
        case .row(let item):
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
    var onMenu: ((NSPoint) -> Void)?
    /// What VoiceOver's press does; a note has none and is no button.
    var onPress: (() -> Void)?
    private var spokenName: String?
    private let chevron = IconView(.chevronRight, size: FilesMetrics.treeChevron, color: Theme.Color.textMuted)
    private let icon = FileIconView(outlineSize: FilesMetrics.treeIcon)
    private let label = TextLabel("", font: FilesFonts.row, color: Theme.Color.textBody)
    /// The arrow on a link's icon, on a patch of the sidebar's colour.
    private let linkBadge = Surface(background: Theme.Color.surfaceSidebar, cornerRadius: DesignTokens.Radius.xs)
    private let linkArrow = IconView(.symlink, size: FilesMetrics.treeLinkBadge, color: Theme.Color.textBody)
    /// Where a link points, `→ ../shared`, or the lines a deleted file had, `−42`.
    private let target = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private var depth = 0
    /// A note's icon stands in place of the chevron and folder icon.
    private var isNote = false
    /// True for the row the keyboard is on.
    private var isCurrent = false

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
        icon.content =
            row.isFolder
            ? .folder : row.isDeleted ? GitColors.icon(row.name, kind: .deleted) : FileIconContent(fileName: row.name)
        icon.outlineColor = row.excludesItself ? Theme.Color.excluded : Theme.Color.textMuted
        icon.outlineFill = row.excludesItself ? Theme.Color.excludedFill : nil
        label.stringValue = row.name
        label.font = FilesFonts.row
        let markColor = Self.color(of: row.shownMark)
        let plain =
            row.isInsideExcluded ? Theme.Color.textMuted : isActive ? Theme.Color.textPrimary : Theme.Color.textBody
        label.color = markColor ?? plain
        // A deleted file as Review's CHANGED FILES shows one: struck through, its lines gone on the right.
        if let struck = row.isDeleted ? GitColors.struckName(row.name, kind: .deleted, font: FilesFonts.row) : nil {
            label.attributedStringValue = struck
        }
        linkBadge.isHidden = row.link == nil
        let trailing = row.link.map { "→ " + $0 } ?? row.deletions.map { "−\($0)" }
        target.isHidden = trailing == nil
        target.stringValue = trailing ?? ""
        target.color = row.link == nil ? Theme.Color.statusError : Theme.Color.textMuted
        isCurrent = highlight != nil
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

    static func color(of mark: GitMark?) -> RGBA? {
        switch mark {
        case .modified: Theme.Color.statusWorking
        case .added: Theme.Color.statusDone
        case .untracked, .conflicted: Theme.Color.statusError
        case .ignored: Theme.Color.ignored
        case .deleted: Theme.Color.textMuted
        case nil: nil
        }
    }

    override func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = Dims.treeRowHeight
        var x = Dims.treeLeftPadding + CGFloat(depth) * Dims.treeIndent
        chevron.frame = NSRect(
            x: x,
            y: (height - Dims.treeChevron) / 2,
            width: Dims.treeChevron,
            height: Dims.treeChevron
        )
        x += Dims.treeChevron + Dims.treeChevronGap
        if isNote {
            // A note lines up with the icons of the folder's rows; its own icon is 13 points.
            icon.frame = NSRect(
                x: x,
                y: (height - Dims.treeNoteIcon) / 2,
                width: Dims.treeNoteIcon,
                height: Dims.treeNoteIcon
            )
            if !icon.isHidden { x += Dims.treeNoteIcon + Dims.treeGap }
            place(label, x: x, height: height, width: bounds.width - x - Dims.treeRowRightPadding)
            return
        }
        let slot = FileIcon.slot
        icon.frame = NSRect(x: x, y: (height - slot) / 2, width: slot, height: slot)
        let badge = Dims.treeLinkBadge
        linkBadge.frame = NSRect(
            x: icon.frame.maxX + Dims.treeLinkBadgeOffset - badge,
            y: icon.frame.maxY + Dims.treeLinkBadgeOffset - badge,
            width: badge,
            height: badge
        )
        linkArrow.frame = linkBadge.bounds
        x += slot + FileIcon.nameGap
        let available = bounds.width - x - Dims.treeRowRightPadding
        guard !target.isHidden else {
            place(label, x: x, height: height, width: available)
            return
        }
        let targetWidth = min(target.fittingWidth, available / 2)
        place(label, x: x, height: height, width: available - targetWidth - Dims.treeGap)
        place(target, x: x + available - targetWidth, height: height, width: targetWidth)
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = event.locationInWindow
        onMenu?(point)
    }

    override func isAccessibilityElement() -> Bool { spokenName != nil }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? { spokenName }

    override func isAccessibilitySelected() -> Bool { isCurrent }

    /// Opens the file as a click does, or opens or closes the folder as its chevron does.
    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }
}

/// The copy above the tree: branch icon and the copy's name in mono; the list of workspaces picks it.
private final class CopyLabel: FlippedView {
    var title = "" {
        didSet {
            label.stringValue = title
            needsLayout = true
        }
    }
    /// The server of a copy there, labelled after its name.
    var machine: MachineSummary? {
        didSet {
            guard machine != oldValue else { return }
            machineLabel.isHidden = machine == nil
            if let machine {
                machineLabel.name = machine.name
                machineLabel.tone = machine.health.tone
            }
            needsLayout = true
        }
    }
    private let icon = IconView(.branch, size: FilesMetrics.pickerIcon, color: Theme.Color.statusRemote)
    private let label = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    private let machineLabel = MachineLabelView(name: "", tone: .normal)

    init() {
        super.init(frame: .zero)
        machineLabel.isHidden = true
        [icon, label, machineLabel].forEach(addSubview)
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
        let machineWidth = machineLabel.isHidden ? 0 : machineLabel.fittingWidth
        let machineRoom = machineLabel.isHidden ? 0 : machineWidth + DesignTokens.Space.s6
        let available = bounds.width - x - machineRoom - DesignTokens.Space.s6
        let width = min(label.fittingWidth, available)
        place(label, x: x, height: height, width: width)
        x += width
        if !machineLabel.isHidden {
            x += DesignTokens.Space.s6
            let side = MachineLabelView.height
            machineLabel.frame = NSRect(x: x, y: (height - side) / 2, width: machineWidth, height: side)
        }
    }
}
