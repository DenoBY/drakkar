import AppKit
import DrakkarCore
import DrakkarState

/// The Files sidebar: the copy picker, `All | Changes`, Open file, and the tree of the copy.
package final class FilesSidebarView: FlippedView {
    private let store: FilesStore
    private let actions: FilesActions
    private let copyButton = CopyPickerButton()
    private let filter = SegmentedControl(
        [Segment("All", hint: "Every file of this copy"), Segment("Changes", hint: "Changed and new files only")],
        selectedIndex: 0,
        compact: true
    )
    private let searchButton = ChromeButton(icon: .search, style: .toolbar)
    private let scroll = NSScrollView()
    private let table = NSTableView()
    private var items: [TreeItem] = []
    private var menuRow: String?
    private var loop: ObservationLoop?

    /// Creates the sidebar of `store`.
    init(store: FilesStore, actions: FilesActions) {
        self.store = store
        self.actions = actions
        super.init(frame: .zero)
        copyButton.onPress = { [weak self] in self?.showCopyMenu() }
        filter.onChange = { [weak store] index in store?.filter = index == 0 ? .all : .changes }
        searchButton.iconSize = FilesMetrics.pickerIcon
        searchButton.toolTip = "Open file (⌘P)"
        searchButton.onPress = { [weak self] in
            guard let self, let project = self.store.project else { return }
            self.actions.openQuickly(project)
        }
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
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = table
        [copyButton, filter, searchButton, scroll].forEach(addSubview)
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
        copyButton.title = store.name(of: store.copyPath)
        copyButton.isHidden = !store.showsCopyPicker
        filter.selectedIndex = store.filter == .all ? 0 : 1
        let count = store.changeCount
        filter.toolTip = count == 1 ? "1 changed file" : "\(count) changed files"
        let rows = store.rows
        var next: [TreeItem] = rows.map { .row($0) }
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
        let state = RenderState(active: activePath, renaming: store.renaming, menu: menuRow)
        if next != items || state != renderState {
            items = next
            renderState = state
            table.reloadData()
            focusEditingRow()
        }
        needsLayout = true
    }

    private struct RenderState: Equatable {
        var active: String?
        var renaming: String?
        var menu: String?
    }

    private var renderState = RenderState()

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
        let searchSize = Dims.treeSearchButton
        let filterSize = filter.fittingSize
        let gap = DesignTokens.Space.s4
        searchButton.frame = NSRect(
            x: bounds.width - searchSize,
            y: (Dims.treeHeaderHeight - searchSize) / 2,
            width: searchSize,
            height: searchSize
        )
        filter.frame = NSRect(
            x: searchButton.frame.minX - gap - filterSize.width,
            y: (Dims.treeHeaderHeight - filterSize.height) / 2,
            width: filterSize.width,
            height: filterSize.height
        )
        if store.showsCopyPicker {
            copyButton.frame = NSRect(x: 0, y: 0, width: filter.frame.minX - gap, height: Dims.treeHeaderHeight)
        } else {
            filter.frame.origin.x = 0
        }
        let top = Dims.treeHeaderHeight + Dims.treeHeaderGap
        scroll.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    // MARK: - Actions

    @objc private func rowClicked() {
        let index = table.clickedRow
        guard items.indices.contains(index), case .row(let row) = items[index] else { return }
        if row.isFolder {
            store.toggle(row)
        } else {
            store.open(row.path, in: store.copyPath)
        }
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
            item.isSelected = copy.path == store.copyPath
            return .item(item)
        }
        let menu = PopupMenu(entries, width: FilesMetrics.pickerMenuWidth)
        copyButton.isOn = true
        let closed: () -> Void = { [weak self] in self?.copyButton.isOn = false }
        let anchor = copyButton.convert(copyButton.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading, onClose: closed)
    }

    fileprivate func showMenu(for row: FileTreeRow, at point: NSPoint?, anchor: NSView) {
        guard let window else { return }
        let entries = row.isFolder ? folderMenu(row) : fileMenu(row)
        let menu = PopupMenu(entries, width: Metrics.rowMenuWidth)
        menuRow = row.id
        render()
        let placement: PopupMenu.Placement
        if let point {
            placement = .at(point)
        } else {
            let frame = anchor.convert(anchor.bounds, to: nil)
            placement = .at(NSPoint(x: frame.minX + DesignTokens.Space.s24 - anchor.frame.minX, y: frame.minY))
        }
        menu.show(in: window, anchor: nil, placement: placement) { [weak self] in
            self?.menuRow = nil
            self?.render()
        }
    }

    private func fileMenu(_ row: FileTreeRow) -> [MenuEntry] {
        let copy = store.copyPath
        let absolute = store.absolutePath(row.path)
        let open: () -> Void = { [weak store] in store?.open(row.path, in: copy) }
        let rename: () -> Void = { [weak store] in store?.beginRename(row.path) }
        let remove: () -> Void = { [weak store] in store?.requestDelete(row) }
        var entries: [MenuEntry] = [.item(MenuItem("Open", icon: .file, action: open))]
        if store.isRepository, let project = store.project {
            let review: () -> Void = { [weak self] in self?.actions.review(project, copy, file: row.path) }
            let hint = "Its changes in Review for \(store.name(of: copy))"
            entries.append(.item(MenuItem("Open in Review", icon: .review, hint: hint, action: review)))
        }
        let atHint = "Copies @\(row.path) to paste into a claude prompt"
        entries += [
            .item(MenuItem("Copy path", icon: .copy, hint: absolute) { Self.copy(absolute) }),
            .item(MenuItem("Copy @path for claude", icon: .at, hint: atHint) { Self.copy("@" + row.path) }),
            .item(MenuItem("Reveal in Finder", icon: .reveal) { Self.reveal(absolute) }),
            .divider,
            .item(MenuItem("Rename…", icon: .pencil, hint: "The name turns into a field in the tree", action: rename)),
        ]
        var delete = MenuItem(
            "Delete…",
            icon: .trash,
            hint: "Moves it to the Trash after a confirmation",
            action: remove
        )
        delete.isDestructive = true
        entries.append(.item(delete))
        return entries
    }

    private func folderMenu(_ row: FileTreeRow) -> [MenuEntry] {
        let absolute = store.absolutePath(row.path)
        let newFile: () -> Void = { [weak store] in store?.beginNewFile(in: row.path) }
        let find: () -> Void = { [weak self] in
            guard let self, let project = self.store.project else { return }
            self.actions.findInFiles(project, folder: row.path)
        }
        return [
            .item(MenuItem("New file…", icon: .newFile, hint: "A name field appears in \(row.path)/", action: newFile)),
            .item(
                MenuItem(
                    "Find in folder",
                    icon: .search,
                    key: "⇧⌘F",
                    hint: "Search with the scope set to \(row.path)/",
                    action: find
                )
            ),
            .item(MenuItem("Copy path", icon: .copy, hint: absolute) { Self.copy(absolute) }),
            .item(MenuItem("Reveal in Finder", icon: .reveal) { Self.reveal(absolute) }),
        ]
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }
}

// MARK: - Table

/// A row of the tree table.
private enum TreeItem: Equatable {
    case row(FileTreeRow)
    /// The name field of New file….
    case newFile(folder: String, depth: Int)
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
                cell.showRename(item) { [weak store] name in
                    Task { await store?.rename(item.path, to: name) }
                } cancel: { [weak store] in
                    store?.cancelRename()
                }
            } else {
                cell.show(
                    item,
                    isActive: !item.isFolder && item.path == renderState.active,
                    menuOpen: item.id == menuRow
                )
                cell.onMenu = { [weak self, weak cell] point in
                    guard let self, let cell else { return }
                    self.showMenu(for: item, at: point, anchor: cell)
                }
            }
        case .newFile(let folder, let depth):
            cell.showNewFile(depth: depth) { [weak store] name in
                Task { await store?.createFile(named: name) }
            } cancel: { [weak store] in
                store?.cancelNewFile()
            }
            _ = folder
        }
        return cell
    }

    package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        false
    }
}

/// One tree row: chevron, icon, name in its git colour; `…` on hover opens the row's menu.
private final class TreeCell: Surface {
    static let editingHeight: CGFloat = 44
    var onMenu: ((NSPoint?) -> Void)?
    private(set) var field: InlineRenameField?
    private let chevron = IconView(.chevronRight, size: FilesMetrics.treeChevron, color: Theme.Color.textMuted)
    private let icon = IconView(.file, size: FilesMetrics.treeIcon, color: Theme.Color.textMuted)
    private let label = TextLabel("", font: FilesFonts.row, color: Theme.Color.textBody)
    private let more = ChromeButton(icon: .more, style: .toolbar)
    private var depth = 0
    private var tracking: NSTrackingArea?
    private var menuOpen = false

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        more.iconSize = FilesMetrics.treeIcon
        more.toolTip = "Actions · or right-click"
        more.isHidden = true
        more.onPress = { [weak self] in self?.onMenu?(nil) }
        [chevron, icon, label, more].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ row: FileTreeRow, isActive: Bool, menuOpen: Bool) {
        depth = row.depth
        self.menuOpen = menuOpen
        chevron.isHidden = !row.isFolder
        chevron.icon = row.isExpanded ? .chevronDown : .chevronRight
        icon.icon = row.isFolder ? .folder : .file
        label.stringValue = row.name
        label.font = row.isFolder ? FilesFonts.folder : FilesFonts.row
        label.color = Self.color(of: row.mark) ?? (isActive ? Theme.Color.textPrimary : Theme.Color.textBody)
        background = isActive || menuOpen ? Theme.Color.surfaceSelected : nil
        more.isHidden = !menuOpen
        more.isOn = menuOpen
        toolTip = row.mark.map { "\(row.path) · \($0.word)" }
        showsPointingHand = true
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
        [chevron, icon, label, more].forEach { $0.isHidden = true }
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
        icon.frame = NSRect(x: x, y: (height - Dims.treeIcon) / 2, width: Dims.treeIcon, height: Dims.treeIcon)
        x += Dims.treeIcon + Dims.treeGap
        let moreSize = Dims.tabClose + DesignTokens.Space.s2
        more.frame = NSRect(
            x: bounds.width - DesignTokens.Space.s4 - moreSize,
            y: (height - moreSize) / 2,
            width: moreSize,
            height: moreSize
        )
        place(label, x: x, height: height, width: bounds.width - x - Dims.tabRightPadding)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        if field == nil { more.isHidden = false }
    }

    override func mouseExited(with event: NSEvent) {
        more.isHidden = !menuOpen
    }

    override func rightMouseDown(with event: NSEvent) {
        guard field == nil else { return }
        let point = event.locationInWindow
        onMenu?(point)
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
    private let label = TextLabel("", font: FilesFonts.codeSmall, color: Theme.Color.textPrimary)
    private let chevron = IconView(.chevronDown, size: FilesMetrics.pickerChevron, color: Theme.Color.textMuted)

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
        toolTip = "Which branch to show. Follows the active tab."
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
