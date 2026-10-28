import AppKit
import DrakkarCore
import DrakkarState

/// A tree of changed files, shared by Review's CHANGED FILES and the files of a commit in the Git log.
///
/// Folders are nested and compacted, file names in the colour of their change, with a pencil for a note
/// draft, note counts and `+a −d`. Untracked files sit in the UNVERSIONED group, the last row; its owner keeps whether it is open.
///
/// A click puts the keyboard here: arrows move through the rows, unless ``takesKeyboard`` is off. The current
/// row is bright while the tree has the keyboard and dim otherwise. A right-click on a row opens its menu. Folders start open and the
/// folds are not kept.
package final class ChangedFilesTree: FlippedView, ClipWidthDocument {
    /// A file was clicked, or reached by the keyboard when `selectsOnMove` is on.
    var onSelect: ((String) -> Void)?
    /// Whether the file ``onSelect`` reports was clicked rather than reached by the keyboard.
    private(set) var selectedByClick = false
    /// Whether a file reached by the keyboard is selected.
    ///
    /// Review shows it in the diff at once; elsewhere only a click or Return selects it.
    var selectsOnMove = true
    /// The menu of a file or a folder.
    var menuEntries: ((ReviewScope) -> [MenuEntry])?
    /// Settings › Keymap, for the shortcuts of the trees' menu.
    var keymap: () -> [String: String] = { [:] }
    /// A shortcut of the row menu on the current row (Copy path, Reveal in Finder, Delete…).
    var onTreeCommand: ((TreeCommand, ReviewScope) -> Void)?
    /// ⌥⌘Z on the current row; `nil` leaves the key alone.
    var onRollback: ((ReviewScope) -> Void)?
    /// Called when a key asks to go into the diff; `nil` where there is no diff next to the tree.
    var onEnterDiff: (() -> Void)?
    /// Keys the tree does not use, such as the diff's own keys; true when handled.
    var onOtherKey: ((NSEvent) -> Bool)?
    /// The height of the rows changed, as when a folder folds.
    var onResize: (() -> Void)?
    /// The rows were built again: what Expand all and Collapse all can do may have changed.
    var onFoldsChange: ((TreeFolds) -> Void)?
    /// An UNVERSIONED group (``ReviewTreeRow/unversionedGroup``) was opened or closed here; the owner keeps
    /// it and shows it back.
    var onUnversionedFold: ((String, Bool) -> Void)?
    /// ↑ on the first row or ↓ on the last: the owner may move the keyboard to the row past that edge.
    var onPastEdge: ((TreeEdge) -> Void)?
    /// `vs <base> ▾` of a project row was clicked: the project's prefix and the view to open its base list under.
    var onProjectBase: ((String, NSView) -> Void)?
    /// Whether a folder row shows how many changed files are in it; SYNCED FILES does not.
    var countsFolderFiles = true
    /// Whether a click gives the tree the keyboard and moves its current row.
    ///
    /// Off, as in Push, whose arrows always move through the commits: a click on a folder only folds or unfolds
    /// it, a click on a file does nothing, and the keyboard stays where it is.
    var takesKeyboard = true
    /// Keys (``ReviewTreeRow/key``) of the closed folders.
    private var collapsed: Set<String> = []
    /// Keys of the UNVERSIONED group's folders already closed on arrival; they fold as the user leaves them.
    private var seenUnversioned: Set<String> = []
    private var shown: Shown?
    private var rows: [ReviewTreeRow] = []
    /// The views of ``rows``, in the same order.
    private var rowViews: [TreeRow] = []
    /// What ``rows`` were built from: a move of the cursor or the selection only lights other rows, as building
    /// a thousand rows again takes longer than a key repeat.
    private var built: Built?
    /// Key of the highlighted row when the keyboard or a click left it on a folder or on a file not
    /// selected yet; `nil` follows the selected file.
    private var cursor: String?
    /// The file this tree asked to select and the owner has not selected yet: when it arrives the cursor
    /// stays where the keyboard took it since; any other selection brings the cursor to the selected file.
    private var picked: String?
    /// Key of the row whose menu is open: it stays lit until the menu closes.
    private var menuPath: String?

    private static let folderPrefix = ReviewTreeRow.unversionedKey + "/"

    private struct Shown: Equatable {
        var files: [ReviewFile]
        var projects: [ReviewTreeProject]
        var selected: String?
        var notes: [String: Int]
        var drafts: [String: String]
        var openUnversioned: Set<String>
        var conflicts: Set<String>
        var unreadable: Set<String>
    }

    private struct Built: Equatable {
        var files: [ReviewFile]
        var projects: [ReviewTreeProject]
        var notes: [String: Int]
        var drafts: [String: String]
        var openUnversioned: Set<String>
        var conflicts: Set<String>
        var unreadable: Set<String>
        var collapsed: Set<String>
        var countsFolderFiles: Bool
    }

    /// Shows `files`, highlighting `selected`; `notes` counts notes per path.
    ///
    /// - Parameters:
    ///   - files: The changed files.
    ///   - projects: The projects of a copy of several repositories, each heading its files; fewer than two
    ///     show none.
    ///   - selected: The file shown next to the tree.
    ///   - notes: Notes per path.
    ///   - drafts: The hint of the pencil of each path with a note draft, such as `Unsaved note on line 19`.
    ///   - openUnversioned: The UNVERSIONED groups that show their files (``ReviewTreeRow/unversionedGroup``).
    ///   - conflicts: Paths whose row says `conflict` in place of `+a −d`: agent files not carried.
    ///   - unreadable: Paths whose row says `can’t read` in place of `+a −d`, in a grey name: agent files
    ///     a side could not read.
    ///   - resetFolds: Opens every folder again, as for another commit.
    func show(
        _ files: [ReviewFile],
        projects: [ReviewTreeProject] = [],
        selected: String?,
        notes: [String: Int] = [:],
        drafts: [String: String] = [:],
        openUnversioned: Set<String> = [],
        conflicts: Set<String> = [],
        unreadable: Set<String> = [],
        resetFolds: Bool = false
    ) {
        if resetFolds {
            collapsed = []
            seenUnversioned = []
            built = nil
        }
        let wanted = Shown(
            files: files,
            projects: projects,
            selected: selected,
            notes: notes,
            drafts: drafts,
            openUnversioned: openUnversioned,
            conflicts: conflicts,
            unreadable: unreadable
        )
        if shown == wanted, !resetFolds { return }
        if selected != shown?.selected {
            if selected == picked { picked = nil } else { cursor = nil }
            if let selected, let file = files.first(where: { $0.path == selected }), file.kind == .untracked {
                ReviewTree.revealFolders(
                    to: selected,
                    in: files.filter { $0.kind == .untracked },
                    keyPrefix: Self.folderPrefix,
                    collapsed: &collapsed
                )
            }
        }
        shown = wanted
        refresh()
    }

    /// The height the rows take.
    var contentHeight: CGFloat {
        let step = ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap
        return CGFloat(rows.count) * step
    }

    /// Builds the rows again when what they show changed, and lights the current row.
    private func refresh() {
        guard let shown else { return }
        if !shown.openUnversioned.isEmpty,
            built?.files != shown.files || built?.openUnversioned != shown.openUnversioned
        {
            // Only new files bring folders not seen yet.
            let picked = shown.files.first { $0.path == shown.selected && $0.kind == .untracked }
            ReviewTree.foldNewFolders(
                of: shown.files.filter { $0.kind == .untracked },
                keyPrefix: Self.folderPrefix,
                reveal: picked?.path,
                seen: &seenUnversioned,
                collapsed: &collapsed
            )
        }
        let wanted = Built(
            files: shown.files,
            projects: shown.projects,
            notes: shown.notes,
            drafts: shown.drafts,
            openUnversioned: shown.openUnversioned,
            conflicts: shown.conflicts,
            unreadable: shown.unreadable,
            collapsed: collapsed,
            countsFolderFiles: countsFolderFiles
        )
        if wanted != built {
            built = wanted
            rebuild(shown)
        }
        relight()
    }

    private func rebuild(_ shown: Shown) {
        subviews.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 0
        let width = frame.width
        rows = ReviewTree.groupedRows(
            shown.files,
            projects: shown.projects,
            collapsed: collapsed,
            openUnversioned: shown.openUnversioned
        )
        rowViews = rows.map { row in
            let view = rowView(row, shown: shown)
            // No autoresizing: `resize` sets the rows' width itself, and a mask would widen them a
            // second time when the tree's frame follows.
            view.frame = NSRect(x: 0, y: y, width: width, height: ReviewMetrics.fileRowHeight)
            addSubview(view)
            y += ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap
            return view
        }
        let height = max(y, 0)
        let grew = frame.height != height
        setFrameSize(NSSize(width: width, height: height))
        if grew { onResize?() }
        onFoldsChange?(ReviewTree.folds(rows, collapsed: collapsed, openUnversioned: shown.openUnversioned))
    }

    private func rowView(_ row: ReviewTreeRow, shown: Shown) -> TreeRow {
        let key = row.key
        switch row {
        case .folder(let path, let name, let depth, let fileCount, _):
            let inside = row.scope.files(in: shown.files)
            let folder = FolderRow(
                path: path,
                name: name,
                depth: depth,
                count: countsFolderFiles ? fileCount : nil,
                notes: inside.reduce(0) { $0 + (shown.notes[$1.path] ?? 0) },
                open: !collapsed.contains(key)
            )
            folder.onToggle = { [weak self] in self?.clickToggle(key) }
            folder.onSelect = { [weak self] in self?.clickSelect(key) }
            return folder
        case .unversioned(let fileCount, let depth, let project):
            let group = GroupRow(count: fileCount, depth: depth, open: shown.openUnversioned.contains(project ?? ""))
            group.onToggle = { [weak self] in self?.toggle(key) }
            return group
        case .project(let project, let additions, let deletions):
            let inside = row.scope.files(in: shown.files)
            let projectRow = ProjectRow(
                project,
                additions: additions,
                deletions: deletions,
                notes: inside.reduce(0) { $0 + (shown.notes[$1.path] ?? 0) },
                open: !collapsed.contains(key)
            )
            projectRow.onToggle = { [weak self] in self?.clickToggle(key) }
            projectRow.onSelect = { [weak self] in self?.clickSelect(key) }
            projectRow.onBase = { [weak self, weak projectRow] in
                guard let self, let projectRow else { return }
                onProjectBase?(project.prefix, projectRow.baseAnchor)
            }
            return projectRow
        case .file(let file, let depth):
            let fileRow = FileRow(
                file,
                depth: depth,
                notes: shown.notes[file.path] ?? 0,
                draft: shown.drafts[file.path],
                mark: FileRow.Mark(file.path, conflicts: shown.conflicts, unreadable: shown.unreadable)
            )
            fileRow.onSelect = { [weak self] in
                guard let self, takesKeyboard else { return }
                pick(row, select: true, byClick: true)
            }
            return fileRow
        }
    }

    /// Lights the current row, and the row whose menu is open, on the rows as they are; `keyboard` tells
    /// whether the tree has the keyboard, which the window says only once focus has moved.
    private func relight(keyboard: Bool? = nil) {
        let current = currentKey
        let highlight = (keyboard ?? hasKeyboard) ? Theme.Color.surfaceSelected : Theme.Color.surfaceSelectedInactive
        for (row, view) in zip(rows, rowViews) {
            let key = row.key
            let lit = key == menuPath ? Theme.Color.surfaceSelected : (key == current ? highlight : nil)
            if view.highlight != lit { view.highlight = lit }
        }
    }

    private func clickToggle(_ key: String) {
        guard takesKeyboard else { return toggle(key) }
        cursor = key
        toggle(key)
        takeFocus()
    }

    private func clickSelect(_ key: String) {
        // Without a current row to move, a click anywhere on a folder folds it.
        guard takesKeyboard else { return toggle(key) }
        cursor = key
        relight()
        takeFocus()
    }

    /// Opens or closes the folder or the group keyed `key`.
    private func toggle(_ key: String) {
        if let group = rows.first(where: { $0.key == key })?.unversionedGroup {
            setUnversionedOpen(shown?.openUnversioned.contains(group) != true, group: group)
        } else if collapsed.contains(key) {
            collapsed.remove(key)
        } else {
            collapsed.insert(key)
        }
        refresh()
    }

    /// Shows the group open or closed at once and tells the owner, which shows the same back.
    private func setUnversionedOpen(_ isOpen: Bool, group: String) {
        guard let shown, shown.openUnversioned.contains(group) != isOpen else { return }
        if isOpen {
            self.shown?.openUnversioned.insert(group)
        } else {
            self.shown?.openUnversioned.remove(group)
        }
        onUnversionedFold?(group, isOpen)
    }

    /// Opens every folder; the UNVERSIONED group stays as it is.
    func expandAll() {
        guard !collapsed.isEmpty else { return }
        collapsed = []
        refresh()
    }

    /// Closes every folder and the UNVERSIONED groups.
    func collapseAll() {
        guard let shown else { return }
        let folders = ReviewTree.folders(shown.files, projects: shown.projects)
        guard collapsed != folders || !shown.openUnversioned.isEmpty else { return }
        collapsed = folders
        for group in shown.openUnversioned { setUnversionedOpen(false, group: group) }
        refresh()
    }

    /// Widens or narrows the rows in place: a drag of the column's edge calls this on every move,
    /// and building the rows again each time made the drag stutter.
    func resize(width: CGFloat) {
        guard frame.width != width else { return }
        for row in subviews where row.frame.width != width {
            row.frame.size.width = width
            row.needsLayout = true
        }
        setFrameSize(NSSize(width: width, height: frame.height))
    }

    // MARK: - Keyboard

    override package var acceptsFirstResponder: Bool { takesKeyboard }

    private var hasKeyboard: Bool {
        window?.firstResponder === self
    }

    override package func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        // The current row follows where the keyboard is.
        if accepted { relight(keyboard: true) }
        return accepted
    }

    override package func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { relight(keyboard: false) }
        return accepted
    }

    override package func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        if takesKeyboard { takeFocus() }
    }

    /// Gives the tree the keyboard; false when the window keeps it elsewhere.
    @discardableResult
    func takeFocus() -> Bool {
        if window?.firstResponder === self { return true }
        return window?.makeFirstResponder(self) ?? false
    }

    /// Gives the tree the keyboard on its row at `edge`, as an arrow arriving from the next section does:
    /// a file there is selected where moves select.
    ///
    /// - Returns: False when the tree has no rows.
    @discardableResult
    func takeFocus(at edge: TreeEdge) -> Bool {
        guard let row = edge == .top ? rows.first : rows.last else { return false }
        pick(row, select: selectsOnMove)
        scrollToCursor()
        return true
    }

    // MARK: - Menu

    override package func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let step = ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap
        let index = Int((point.y / step).rounded(.down))
        guard point.y >= 0, rows.indices.contains(index) else { return }
        showMenu(rows[index].scope, row: rows[index].key, at: event.locationInWindow)
    }

    /// Opens the menu of the row keyed `key` (``ReviewTreeRow/key``, a path for a file or a tracked folder) under it.
    package func showMenu(forRow key: String) {
        guard let index = rows.firstIndex(where: { $0.key == key }) else { return }
        let step = ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap
        let bottom = NSPoint(x: DesignTokens.Space.s24, y: CGFloat(index) * step + ReviewMetrics.fileRowHeight)
        showMenu(rows[index].scope, row: key, at: convert(bottom, to: nil))
    }

    /// Opens the menu of `scope` at `point` in the window; `key` is the row that stays lit meanwhile.
    func showMenu(_ scope: ReviewScope, row key: String?, at point: NSPoint) {
        guard let window, let entries = menuEntries?(scope), !entries.isEmpty else { return }
        let menu = PopupMenu(entries, width: ReviewMetrics.treeMenuWidth)
        menuPath = key
        relight()
        menu.show(in: window, anchor: nil, placement: .at(point)) { [weak self] in
            self?.menuPath = nil
            self?.relight()
        }
    }

    // MARK: - Keys

    // ⌘-shortcuts come here before the app menu; only while the tree has the keyboard.
    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        if hasKeyboard, handleTreeCommand(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    private func handleTreeCommand(_ event: NSEvent) -> Bool {
        switch Keymap.foldCommand(pressedBy: event, in: keymap()) {
        case .expandAll?:
            expandAll()
            return true
        case .collapseAll?:
            collapseAll()
            return true
        case nil:
            break
        }
        guard let command = Keymap.treeCommand(pressedBy: event, in: keymap()), command != .rename else {
            return false
        }
        if let currentRow { onTreeCommand?(command, currentRow.scope) }
        return true
    }

    override package func keyDown(with event: NSEvent) {
        if handleTreeCommand(event) { return }
        if let onRollback, Self.isRollbackKey(event) {
            if let currentRow { onRollback(currentRow.scope) }
            return
        }
        if handleReturnOrTab(event) { return }
        guard let key = event.treeKey else {
            // The diff's own keys work from the tree too; the diff sits outside the sidebar.
            if onOtherKey?(event) != true { super.keyDown(with: event) }
            return
        }
        let index = rows.firstIndex { $0.key == currentKey }
        let open = shown?.openUnversioned ?? []
        let nodes = rows.map { $0.node(collapsed: collapsed, openUnversioned: open) }
        // A key with nothing to do stays here: passed on, an arrow would reach the diff or beep.
        switch TreeNavigation.step(key, from: index, in: nodes) {
        case .move(let target):
            pick(rows[target], select: selectsOnMove)
            scrollToCursor()
        case .expand(let folder), .collapse(let folder):
            toggle(rows[folder].key)
        case nil:
            leave(by: key, from: index)
        }
    }

    /// A key that moves nowhere in the tree: → on a file goes into the diff, ↑ on the first row and ↓ on
    /// the last past the tree's edge.
    private func leave(by key: TreeKey, from index: Int?) {
        if key == .right, case .file? = currentRow { onEnterDiff?() }
        guard let index else { return }
        if key == .up, index == rows.startIndex { onPastEdge?(.top) }
        if key == .down, index == rows.endIndex - 1 { onPastEdge?(.bottom) }
    }

    private var currentKey: String? {
        cursor ?? shown?.selected
    }

    private var currentRow: ReviewTreeRow? {
        rows.first { $0.key == currentKey }
    }

    /// Tab and ⇧Tab go into the diff; Return folds or unfolds a folder or the group, and on a file goes into
    /// the diff or, where moves do not select, selects it.
    private func handleReturnOrTab(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty else { return false }
        switch event.specialKey {
        case .tab?, .backTab?:
            guard let onEnterDiff else { return false }
            onEnterDiff()
        case .carriageReturn?, .enter?:
            switch currentRow {
            case let row? where row.folds: toggle(row.key)
            case .file?:
                if selectsOnMove {
                    onEnterDiff?()
                } else if let currentRow {
                    pick(currentRow, select: true)
                }
            default: return false
            }
        default:
            return false
        }
        return true
    }

    /// ⌥⌘Z: Rollback… of the current row, here and in the Files tree.
    static func isRollbackKey(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command, .option]
            && event.charactersIgnoringModifiers?.lowercased() == "z"
    }

    /// Puts the cursor on `row`; with `select`, a file is selected.
    private func pick(_ row: ReviewTreeRow, select: Bool, byClick: Bool = false) {
        cursor = row.key
        if select, case .file(let file, _) = row {
            picked = file.path
            selectedByClick = byClick
            onSelect?(file.path)
        }
        relight()
        // After `onSelect`: closing a note editor hands the keyboard to the diff.
        takeFocus()
    }

    private func scrollToCursor() {
        guard let index = rows.firstIndex(where: { $0.key == cursor }) else { return }
        let step = ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap
        scrollToVisible(NSRect(x: 0, y: CGFloat(index) * step, width: 1, height: ReviewMetrics.fileRowHeight))
    }
}

/// The first or the last row of a tree.
enum TreeEdge {
    case top
    case bottom
}

/// Where a row of `depth` starts: the chevron of a folder, the room for one in front of a file.
private func rowStart(_ depth: Int) -> CGFloat {
    ReviewMetrics.fileRowPadding + CGFloat(depth) * ReviewMetrics.treeIndent
}

/// A row of the tree that measures its labels once.
///
/// The texts of a row never change, and measuring them on every layout cost most of a drag of
/// the column's edge, which lays out every row on each move.
private class TreeRow: Surface {
    private var sizes: [ObjectIdentifier: NSSize] = [:]

    /// The fill of the current row, `nil` for the others.
    var highlight: RGBA? {
        didSet { background = highlight }
    }

    init() {
        super.init(cornerRadius: DesignTokens.Radius.sm)
    }

    /// The width `label` needs on one line and its height.
    func measured(_ label: TextLabel) -> NSSize {
        let key = ObjectIdentifier(label)
        if let size = sizes[key] { return size }
        let size = NSSize(width: label.fittingWidth, height: label.fittingSize.height)
        sizes[key] = size
        return size
    }

    /// Centres `label` vertically in the row, `width` wide, its measured width by default.
    func place(_ label: TextLabel, x: CGFloat, width: CGFloat? = nil) {
        let size = measured(label)
        let height = min(size.height, bounds.height)
        label.frame = NSRect(x: x, y: (bounds.height - height) / 2, width: width ?? size.width, height: height)
    }
}

/// A folder row: chevron, folder icon, its name, notes and, unless `count` is `nil`, changed files at any
/// depth in it.
private final class FolderRow: TreeRow {
    var onToggle: (() -> Void)?
    var onSelect: (() -> Void)?
    private let depth: Int
    private let chevron: IconView
    private let icon = FileIconView(.folder)
    private let name: TextLabel
    private let notes: TextLabel?
    private let count: TextLabel?

    init(path: String, name: String, depth: Int, count: Int?, notes: Int, open: Bool) {
        self.depth = depth
        chevron = IconView(
            open ? .chevronDown : .chevronRight,
            size: ReviewMetrics.chevron,
            color: Theme.Color.textMuted
        )
        self.name = TextLabel(name, font: ReviewType.folder, color: Theme.Color.textPrimary)
        self.notes =
            notes > 0 ? TextLabel("● \(notes)", style: DesignTokens.Text.monoSmall, color: Theme.Color.accentText) : nil
        self.count = count.map {
            TextLabel("\($0)", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        }
        super.init()
        [chevron, icon, self.name].forEach(addSubview)
        showsPointingHand = true
        if let count = self.count { addSubview(count) }
        if let notes = self.notes { addSubview(notes) }
        setAccessibilityRole(.button)
        setAccessibilityLabel(path)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let gap = DesignTokens.Space.s6
        var x = rowStart(depth)
        place(chevron, x: x, height: bounds.height)
        x += ReviewMetrics.chevron + gap
        place(icon, x: x, height: bounds.height)
        x += FileIcon.slot + gap
        var right = bounds.width - ReviewMetrics.fileRowPadding
        if let count {
            right -= measured(count).width
            place(count, x: right)
        }
        if let notes {
            right -= (count == nil ? 0 : gap) + measured(notes).width
            place(notes, x: right)
        }
        place(name, x: x, width: max(0, right - gap - x))
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        // As in the Files tree: a click selects, the chevron or a double click toggles.
        if event.clickCount >= 2 || isOnChevron(event) { onToggle?() } else { onSelect?() }
    }

    private func isOnChevron(_ event: NSEvent) -> Bool {
        let x = convert(event.locationInWindow, from: nil).x
        let start = rowStart(depth)
        let slop = DesignTokens.Space.s6
        return x >= start - slop && x <= start + ReviewMetrics.chevron + slop
    }
}

/// The UNVERSIONED group row, as the Commit window's root row without a check box: chevron, caps title and
/// how many files are in it.
private final class GroupRow: TreeRow {
    var onToggle: (() -> Void)?
    private let chevron: IconView
    private let title = DialogParts.caps("UNVERSIONED")
    private let count: TextLabel
    private let depth: Int

    init(count: Int, depth: Int, open: Bool) {
        self.depth = depth
        chevron = IconView(
            open ? .chevronDown : .chevronRight,
            size: ReviewMetrics.chevron,
            color: Theme.Color.textMuted
        )
        self.count = TextLabel(
            ReviewNaming.plural(count, "file", "files"),
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        super.init()
        [chevron, title, self.count].forEach(addSubview)
        showsPointingHand = true
        setAccessibilityRole(.button)
        setAccessibilityLabel("Unversioned files")
        setAccessibilityValue(open ? "open" : "closed")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let gap = DesignTokens.Space.s6
        var x = rowStart(depth)
        place(chevron, x: x, height: bounds.height)
        x += ReviewMetrics.chevron + gap
        let right = bounds.width - ReviewMetrics.fileRowPadding
        let countWidth = measured(count).width
        let titleWidth = min(measured(title).width, max(0, right - x - DesignTokens.Space.s8 - countWidth))
        place(title, x: x, width: titleWidth)
        place(count, x: x + titleWidth + DesignTokens.Space.s8)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        // Not a row to select: a click anywhere opens or closes the group; the second click of a double
        // click does nothing, or the group would fold back.
        if event.clickCount == 1 { onToggle?() }
    }
}

/// A project row of a copy of several repositories: chevron, folder icon, the project's name, `vs <base> ▾`
/// that opens its base list, notes and the lines its tracked files add and remove.
private final class ProjectRow: TreeRow {
    var onToggle: (() -> Void)?
    var onSelect: (() -> Void)?
    /// `vs <base> ▾` was clicked.
    var onBase: (() -> Void)?
    /// What the base list opens under.
    var baseAnchor: NSView { base }
    private let chevron: IconView
    private let icon = FileIconView(.folder)
    private let name: TextLabel
    private let base = ProjectBase()
    private let notes: TextLabel?
    private let stat: TextLabel

    init(_ project: ReviewTreeProject, additions: Int, deletions: Int, notes: Int, open: Bool) {
        chevron = IconView(
            open ? .chevronDown : .chevronRight,
            size: ReviewMetrics.chevron,
            color: Theme.Color.textMuted
        )
        name = TextLabel(project.name, font: ReviewType.folder, color: Theme.Color.textPrimary)
        self.notes =
            notes > 0 ? TextLabel("● \(notes)", style: DesignTokens.Text.monoSmall, color: Theme.Color.accentText) : nil
        stat = RichText.counts(additions, deletions, font: DesignTokens.Text.monoSmall.nsFont).label()
        super.init()
        base.show(project.base)
        base.onPress = { [weak self] in self?.onBase?() }
        [chevron, icon, name, base, stat].forEach(addSubview)
        if let notes = self.notes { addSubview(notes) }
        showsPointingHand = true
        setAccessibilityRole(.button)
        setAccessibilityLabel(project.name + (project.base.map { " vs \($0)" } ?? ""))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let gap = DesignTokens.Space.s6
        var x = rowStart(0)
        place(chevron, x: x, height: bounds.height)
        x += ReviewMetrics.chevron + gap
        place(icon, x: x, height: bounds.height)
        x += FileIcon.slot + gap
        var right = bounds.width - ReviewMetrics.fileRowPadding - measured(stat).width
        place(stat, x: right)
        if let notes {
            right -= gap + measured(notes).width
            place(notes, x: right)
        }
        let nameWidth = min(measured(name).width, max(0, right - gap - x))
        place(name, x: x, width: nameWidth)
        x += nameWidth + gap
        let baseSize = base.fittingSize
        let baseWidth = min(baseSize.width, max(0, right - gap - x))
        base.isHidden = base.isEmpty || baseWidth <= 0
        base.frame = NSRect(x: x, y: (bounds.height - baseSize.height) / 2, width: baseWidth, height: baseSize.height)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        // As a folder row: a click selects, the chevron or a double click toggles.
        let x = convert(event.locationInWindow, from: nil).x
        let start = rowStart(0)
        let onChevron = x >= start - DesignTokens.Space.s6 && x <= start + ReviewMetrics.chevron + DesignTokens.Space.s6
        if event.clickCount >= 2 || onChevron { onToggle?() } else { onSelect?() }
    }
}

/// `vs main ▾` of a project row: its base, which opens the project's base list.
private final class ProjectBase: Surface {
    var onPress: (() -> Void)?
    private let label = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let arrow = IconView(.chevronDown, size: ReviewMetrics.chevron, color: Theme.Color.textMuted)

    /// True when the project has no base to show.
    var isEmpty: Bool { label.stringValue.isEmpty }

    init() {
        super.init()
        showsPointingHand = true
        [label, arrow].forEach(addSubview)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ base: String?) {
        label.stringValue = base.map { "vs \($0)" } ?? ""
        toolTip = base.map { "Compared with \($0): click to pick another base" }
        setAccessibilityLabel(label.stringValue)
    }

    override var fittingSize: NSSize {
        NSSize(
            width: label.fittingWidth + DesignTokens.Space.s4 + ReviewMetrics.chevron,
            height: max(label.fittingSize.height, ReviewMetrics.chevron)
        )
    }

    override func layout() {
        super.layout()
        let arrowX = bounds.width - ReviewMetrics.chevron
        place(arrow, x: arrowX, height: bounds.height)
        place(label, x: 0, height: bounds.height, width: max(0, arrowX - DesignTokens.Space.s4))
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }
}

/// A file row: file icon, name in the colour of its change, the pencil of a note draft, notes, `+a −d`.
private final class FileRow: TreeRow {
    /// What an agent file's row says in place of `+a −d`.
    enum Mark {
        case counts
        /// Not carried: the base changed the same lines.
        case conflict
        /// A side could not read it: what changed is unknown, so the name is grey.
        case unreadable

        init(_ path: String, conflicts: Set<String>, unreadable: Set<String>) {
            if unreadable.contains(path) {
                self = .unreadable
            } else if conflicts.contains(path) {
                self = .conflict
            } else {
                self = .counts
            }
        }
    }

    var onSelect: (() -> Void)?
    private let icon: FileIconView
    private let name: TextLabel
    private let draft: DraftMark?
    private let notes: TextLabel?
    private let stat: TextLabel
    /// Whether ``stat`` is `+a −d`, brighter on the current row.
    private var statLights = false
    private let depth: Int

    override var highlight: RGBA? {
        didSet {
            if statLights { stat.color = highlight != nil ? Theme.Color.textBody : Theme.Color.textMuted }
        }
    }

    init(
        _ file: ReviewFile,
        depth: Int,
        notes: Int,
        draft: String?,
        mark: Mark
    ) {
        self.depth = depth
        icon = FileIconView(FileIconContent(fileName: file.name))
        icon.isIgnored = GitColors.dimsIcon(file.kind)
        name =
            mark == .unreadable
            ? TextLabel(file.name, font: Typography.row, color: Theme.Color.textMuted)
            : GitColors.name(file.name, kind: file.kind, font: Typography.row)
        self.notes =
            notes > 0 ? TextLabel("● \(notes)", style: DesignTokens.Text.monoSmall, color: Theme.Color.accentText) : nil
        self.draft = draft.map { DraftMark(hint: $0) }
        if mark == .unreadable {
            stat = TextLabel(Self.unreadableWord, style: DesignTokens.Text.monoSmall, color: Theme.Color.statusError)
        } else if mark == .conflict {
            stat = TextLabel("conflict", style: DesignTokens.Text.monoSmall, color: Theme.Color.statusError)
        } else if let standIn = file.countsStandIn {
            stat = TextLabel(standIn, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        } else {
            var parts: [String] = []
            if file.additions > 0 { parts.append("+\(file.additions)") }
            if file.deletions > 0 { parts.append("−\(file.deletions)") }
            let counts = parts.joined(separator: " ")
            stat = TextLabel(counts, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
            statLights = true
        }
        super.init()
        showsPointingHand = true
        toolTip = file.deletedHint
        // In reading order: name, counts.
        [icon, name, stat].forEach(addSubview)
        if let notes = self.notes { addSubview(notes) }
        if let draft = self.draft { addSubview(draft) }
        setAccessibilityRole(.button)
        let word = mark == .unreadable ? Self.unreadableWord : Self.word(file)
        setAccessibilityLabel("\(file.path) · \(word)" + (draft.map { " · \($0)" } ?? ""))
    }

    private static let unreadableWord = "can’t read"

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The change in words for VoiceOver, as the Files tree words its marks.
    static func word(_ file: ReviewFile) -> String {
        switch file.kind {
        case .added: "added"
        case .copied: file.oldPath.map { "copied from \($0)" } ?? "copied"
        case .untracked: "not in git"
        case .modified: "modified"
        case .deleted: "deleted"
        case .renamed: file.oldPath.map { "renamed from \($0)" } ?? "renamed"
        case .conflicted: "conflicted"
        }
    }

    override func layout() {
        super.layout()
        let gap = DesignTokens.Space.s6
        var x = rowStart(depth) + ReviewMetrics.chevron + gap
        place(icon, x: x, height: bounds.height)
        x += FileIcon.slot + gap
        var right = bounds.width - ReviewMetrics.fileRowPadding - measured(stat).width
        place(stat, x: right)
        if let notes {
            right -= gap + measured(notes).width
            place(notes, x: right)
        }
        if let draft {
            let side = ReviewMetrics.draftIcon
            right -= gap + side
            draft.frame = NSRect(x: right, y: (bounds.height - side) / 2, width: side, height: side)
        }
        place(name, x: x, width: max(0, right - gap - x))
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        onSelect?()
    }

    override func isAccessibilityElement() -> Bool { true }

    /// Selects the file as a click does.
    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }
}

/// The pencil of a file with a note draft, in the colour of notes; its hint names the line.
private final class DraftMark: NSView {
    init(hint: String) {
        let side = ReviewMetrics.draftIcon
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        toolTip = hint
        let icon = IconView(.pencil, size: side, color: Theme.Color.accentText)
        icon.autoresizingMask = [.width, .height]
        icon.frame = bounds
        addSubview(icon)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

extension ReviewFile {
    /// The colour of the file's name, as every changed-files list gives it.
    var nameColor: RGBA {
        GitColors.kind(kind)
    }
}
