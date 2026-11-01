import AppKit
import DrakkarCore
import DrakkarState

/// A tree of changed files, shared by Review's CHANGED FILES, the files of a commit in the Git log and Push.
///
/// Folders are nested and compacted, file names in the colour of their change, with a pencil for a note
/// draft, note counts and `+a −d`. Untracked files sit in the UNVERSIONED group, the last row; its owner keeps whether it is open.
///
/// The rows are drawn rather than made of views, as in ``DrawnList``: only the rows in view are drawn, so a
/// thousand files show, fold and scroll at once. The fill of a lit row is a real ``Surface`` under the drawing;
/// to VoiceOver the tree is a list of ``DrawnRowElement``s.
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
    /// What VoiceOver calls the tree.
    var listLabel = "Changed files"
    /// Keys (``ReviewTreeRow/key``) of the closed folders.
    private var collapsed: Set<String> = []
    /// Keys of the UNVERSIONED group's folders already closed on arrival; they fold as the user leaves them.
    private var seenUnversioned: Set<String> = []
    private var shown: Shown?
    private var rows: [ReviewTreeRow] = []
    /// How each of ``rows`` is drawn, in the same order.
    private var looks: [TreeRowLook] = []
    /// The index of each row in ``rows`` by its key.
    private var indexByKey: [String: Int] = [:]
    /// What ``rows`` were built from: a move of the cursor or the selection only lights other rows.
    private var built: Built?
    /// Key of the highlighted row when the keyboard or a click left it on a folder or on a file not
    /// selected yet; `nil` follows the selected file.
    private var cursor: String?
    /// The file this tree asked to select and the owner has not selected yet: when it arrives the cursor
    /// stays where the keyboard took it since; any other selection brings the cursor to the selected file.
    private var picked: String?
    /// Key of the row whose menu is open: it stays lit until the menu closes.
    private var menuPath: String?
    /// The fill of the current row, under the drawing.
    private let currentFill = Surface(cornerRadius: DesignTokens.Radius.sm)
    /// The fill of the row whose menu is open.
    private let menuFill = Surface(cornerRadius: DesignTokens.Radius.sm)
    private let canvas = TreeCanvas()
    /// What a project's base list opens under: put over the `vs <base> ▾` clicked.
    private let baseAnchor = BaseAnchor()
    private let painter = TreeRowPainter()
    /// The rows to VoiceOver, kept while the rows stay the same; `nil` until asked for.
    private var elements: [RowElement]?

    /// A row to VoiceOver, or the `vs <base> ▾` of a project row.
    private struct RowElement {
        var index: Int
        var element: DrawnRowElement
        var isBase = false
    }

    private static let folderPrefix = ReviewTreeRow.unversionedKey + "/"
    private static let step = ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap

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

    override package init(frame: NSRect) {
        super.init(frame: frame)
        currentFill.isHidden = true
        menuFill.isHidden = true
        canvas.frame = bounds
        canvas.autoresizingMask = [.width, .height]
        canvas.tree = self
        // The fills under the drawing; the anchor takes no clicks.
        [currentFill, menuFill, canvas, baseAnchor].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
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
        CGFloat(rows.count) * Self.step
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
        rows = ReviewTree.groupedRows(
            shown.files,
            projects: shown.projects,
            collapsed: collapsed,
            openUnversioned: shown.openUnversioned
        )
        // UNVERSIONED stands at the section's edge, not as a folder of the tree: its files and folders start
        // where the tracked ones do, a level up from the depth the tree gives them.
        var groupDepth: Int?
        looks = []
        for row in rows {
            switch row {
            case .unversioned(_, let depth, _): groupDepth = depth
            case .project: groupDepth = nil
            case .folder, .file: break
            }
            let drawn = look(row, shown: shown)
            if let groupDepth, drawn.depth > groupDepth { drawn.depth -= 1 }
            looks.append(drawn)
        }
        indexByKey = [:]
        for (index, row) in rows.enumerated() where indexByKey[row.key] == nil { indexByKey[row.key] = index }
        let height = contentHeight
        let grew = frame.height != height
        setFrameSize(NSSize(width: frame.width, height: height))
        // Elements of the old rows would name and press other rows now: VoiceOver reads the tree again.
        elements = nil
        NSAccessibility.post(element: self, notification: .layoutChanged)
        rowsMoved()
        if grew { onResize?() }
        onFoldsChange?(ReviewTree.folds(rows, collapsed: collapsed, openUnversioned: shown.openUnversioned))
    }

    private func look(_ row: ReviewTreeRow, shown: Shown) -> TreeRowLook {
        let open = !collapsed.contains(row.key)
        switch row {
        case .folder(_, _, _, let fileCount, _):
            return .folder(
                row,
                count: countsFolderFiles ? fileCount : nil,
                notes: notes(in: row, shown: shown),
                open: open
            )
        case .unversioned(let fileCount, let depth, let project):
            return .group(count: fileCount, depth: depth, open: shown.openUnversioned.contains(project ?? ""))
        case .project(let project, let additions, let deletions):
            return .project(
                project,
                additions: additions,
                deletions: deletions,
                notes: notes(in: row, shown: shown),
                open: open
            )
        case .file(let file, let depth):
            return .file(
                file,
                depth: depth,
                notes: shown.notes[file.path] ?? 0,
                draft: shown.drafts[file.path],
                mark: TreeRowLook.Mark(file.path, conflicts: shown.conflicts, unreadable: shown.unreadable)
            )
        }
    }

    /// The notes on the files inside a folder or a project row.
    private func notes(in row: ReviewTreeRow, shown: Shown) -> Int {
        // Most trees have no notes: no need to gather each folder's files.
        guard !shown.notes.isEmpty else { return 0 }
        return row.scope.files(in: shown.files).reduce(0) { $0 + (shown.notes[$1.path] ?? 0) }
    }

    /// The row at `index` in the tree's coordinates, as wide as the tree.
    private func rowRect(_ index: Int) -> NSRect {
        NSRect(x: 0, y: CGFloat(index) * Self.step, width: bounds.width, height: ReviewMetrics.fileRowHeight)
    }

    /// The rows whose band crosses `minY...maxY`.
    private func rowIndices(from minY: CGFloat, to maxY: CGFloat) -> Range<Int> {
        let first = max(0, Int((minY / Self.step).rounded(.down)))
        let end = min(rows.count, Int((maxY / Self.step).rounded(.up)) + 1)
        return first < end ? first..<end : 0..<0
    }

    /// The row under `point`, not counting the gap below it.
    private func rowIndex(at point: NSPoint) -> Int? {
        guard point.y >= 0, point.x >= 0, point.x < bounds.width else { return nil }
        let index = Int((point.y / Self.step).rounded(.down))
        guard rows.indices.contains(index), rowRect(index).contains(point) else { return nil }
        return index
    }

    /// Redraws the rows, and puts the fills, the tooltips and VoiceOver's rows where the rows are now.
    private func rowsMoved() {
        canvas.needsDisplay = true
        placeFills()
        canvas.resetToolTips(painter.toolTipRects(looks, rect: rowRect))
        window?.invalidateCursorRects(for: canvas)
        if let elements {
            for row in elements {
                let frame = elementFrame(row.index, isBase: row.isBase)
                row.element.setAccessibilityFrameInParentSpace(frame ?? .zero)
                if row.isBase { row.element.setAccessibilityEnabled(frame != nil) }
            }
        }
    }

    /// Lights the current row, and the row whose menu is open, on the rows as they are; `keyboard` tells
    /// whether the tree has the keyboard, which the window says only once focus has moved.
    private func relight(keyboard: Bool? = nil) {
        currentFill.background =
            (keyboard ?? hasKeyboard)
            ? Theme.Color.surfaceSelected : Theme.Color.surfaceSelectedInactive
        menuFill.background = Theme.Color.surfaceSelected
        placeFills()
        if let elements {
            let current = currentIndex
            for row in elements where !row.isBase {
                row.element.setAccessibilitySelected(row.index == current)
            }
        }
    }

    /// The row lit as the current one; `nil` when it is the row whose menu is open, which is lit as that.
    private var currentIndex: Int? {
        guard let key = currentKey, key != menuPath else { return nil }
        return indexByKey[key]
    }

    private func placeFills() {
        place(currentFill, at: currentIndex)
        place(menuFill, at: menuPath.flatMap { indexByKey[$0] })
    }

    private func place(_ fill: Surface, at index: Int?) {
        fill.isHidden = index == nil
        guard let index else { return }
        let rect = rowRect(index)
        if fill.frame != rect { fill.frame = rect }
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

    /// Widens or narrows the rows in place: a drag of the column's edge calls this on every move.
    func resize(width: CGFloat) {
        guard frame.width != width else { return }
        setFrameSize(NSSize(width: width, height: frame.height))
        rowsMoved()
    }

    // MARK: - Drawing

    fileprivate func drawRows(in dirtyRect: NSRect, on view: NSView) {
        for index in rowIndices(from: dirtyRect.minY, to: dirtyRect.maxY) {
            painter.draw(looks[index], in: rowRect(index), on: view)
        }
    }

    /// The pointing hand over the rows in view: every row acts on a click.
    fileprivate func addCursorRects(on view: NSView) {
        let visible = view.visibleRect
        for index in rowIndices(from: visible.minY, to: visible.maxY) {
            view.addPointingHand(over: rowRect(index))
        }
    }

    fileprivate func toolTip(at point: NSPoint) -> String? {
        let index = Int((point.y / Self.step).rounded(.down))
        guard looks.indices.contains(index) else { return nil }
        return painter.toolTip(looks[index], at: point, in: rowRect(index))
    }

    // MARK: - Mouse

    override package func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard let index = rowIndex(at: point) else {
            if takesKeyboard { takeFocus() }
            return
        }
        click(index, at: point, count: event.clickCount)
    }

    /// A click on the row at `index`: a folder or a project folds from its chevron or by a double click and
    /// is otherwise selected, the group folds by a single click, a file is selected.
    private func click(_ index: Int, at point: NSPoint, count: Int) {
        let row = rows[index]
        let key = row.key
        let rect = rowRect(index)
        let x = point.x - rect.minX
        switch row {
        case .folder:
            if count >= 2 || TreeRowPainter.isOnChevron(x, depth: looks[index].depth) {
                clickToggle(key)
            } else {
                clickSelect(key)
            }
        case .unversioned:
            // Not a row to select: the second click of a double click does nothing, or the group would fold back.
            if count == 1 { toggle(key) }
        case .project(let project, _, _):
            if let base = painter.baseRect(looks[index], in: rect), base.contains(point) {
                openBase(project.prefix, over: base)
            } else if count >= 2 || TreeRowPainter.isOnChevron(x, depth: 0) {
                clickToggle(key)
            } else {
                clickSelect(key)
            }
        case .file:
            guard takesKeyboard else { return }
            pick(row, select: true, byClick: true)
        }
    }

    private func openBase(_ prefix: String, over rect: NSRect) {
        baseAnchor.frame = rect
        onProjectBase?(prefix, baseAnchor)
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
        let index = Int((point.y / Self.step).rounded(.down))
        guard point.y >= 0, rows.indices.contains(index) else { return }
        showMenu(rows[index].scope, row: rows[index].key, at: event.locationInWindow)
    }

    /// Opens the menu of the row keyed `key` (``ReviewTreeRow/key``, a path for a file or a tracked folder) under it.
    package func showMenu(forRow key: String) {
        guard let index = indexByKey[key] else { return }
        let bottom = NSPoint(x: DesignTokens.Space.s24, y: rowRect(index).maxY)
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
        let index = currentKey.flatMap { indexByKey[$0] }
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
        currentKey.flatMap { indexByKey[$0] }.map { rows[$0] }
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
        guard let index = cursor.flatMap({ indexByKey[$0] }) else { return }
        scrollToVisible(NSRect(x: 0, y: rowRect(index).minY, width: 1, height: ReviewMetrics.fileRowHeight))
    }

    // MARK: - Accessibility

    override package func isAccessibilityElement() -> Bool { true }

    override package func accessibilityRole() -> NSAccessibility.Role? { .list }

    override package func accessibilityLabel() -> String? { listLabel }

    /// A ``DrawnRowElement`` for each row, and one more for the `vs <base> ▾` of a project, made when VoiceOver first
    /// asks.
    override package func accessibilityChildren() -> [Any]? {
        if let elements { return elements.map(\.element) }
        let current = currentIndex
        var made: [RowElement] = []
        for (index, look) in looks.enumerated() {
            let key = rows[index].key
            let row = DrawnRowElement(
                label: look.label,
                frame: rowRect(index),
                parent: self,
                isSelected: index == current,
                value: look.value,
                help: look.toolTip,
                actions: look.folds.map { isOpen in
                    [(isOpen ? "Collapse" : "Expand", { @MainActor [weak self] in self?.disclose(key) ?? false })]
                } ?? []
            ) { [weak self] in self?.press(key) ?? false }
            made.append(RowElement(index: index, element: row))
            if let base = look.base {
                // Off while the row has no room for it, as the base is then not shown.
                let rect = painter.baseRect(look, in: rowRect(index))
                let element = DrawnRowElement(
                    label: base,
                    frame: rect ?? .zero,
                    parent: self,
                    isSelected: false,
                    isEnabled: rect != nil,
                    help: look.baseHint
                ) { [weak self] in self?.pressBase(key) ?? false }
                made.append(RowElement(index: index, element: element, isBase: true))
            }
        }
        elements = made
        return made.map(\.element)
    }

    /// Where an element of the row at `index` is: the row, or its `vs <base> ▾`, `nil` while that has no room.
    private func elementFrame(_ index: Int, isBase: Bool) -> NSRect? {
        guard isBase else { return rowRect(index) }
        return painter.baseRect(looks[index], in: rowRect(index))
    }

    /// Selects the file of the row `key` as a click does, or folds the row; false when the tree no longer
    /// shows it.
    private func press(_ key: String) -> Bool {
        guard let index = indexByKey[key] else { return false }
        let row = rows[index]
        if row.folds {
            toggle(key)
        } else if takesKeyboard {
            pick(row, select: true, byClick: true)
        }
        return true
    }

    /// Opens or closes the row `key` for VoiceOver's `Expand` or `Collapse`.
    private func disclose(_ key: String) -> Bool {
        guard indexByKey[key] != nil else { return false }
        toggle(key)
        return true
    }

    /// Opens the base list of the project row `key`, as a click on its `vs <base> ▾` does.
    private func pressBase(_ key: String) -> Bool {
        guard let index = indexByKey[key], case .project(let project, _, _) = rows[index],
            let rect = painter.baseRect(looks[index], in: rowRect(index))
        else { return false }
        openBase(project.prefix, over: rect)
        return true
    }

    /// The texts drawn on each row, top to bottom, each row's in reading order: the name, then a folder's count,
    /// a project's base and counts, a file's counts, and the notes.
    func drawnTexts() -> [[TreeRowText]] {
        looks.map { look in
            [
                look.name, look.count, look.base.map { TreeRowText($0, .mono, Theme.Color.textMuted) }, look.stat,
                look.notes,
            ]
            .compactMap { $0 }
        }
    }

    /// The `+a −d` drawn on the row of the file at `path`, with its colours; `nil` without such a row.
    func drawnCounts(of path: String) -> NSAttributedString? {
        indexByKey[path].flatMap { looks[$0].stat }.map { $0.attributed ?? NSAttributedString(string: $0.plain) }
    }

    /// The fill under the row keyed `key`, `nil` when it is not lit.
    func fill(ofRow key: String) -> RGBA? {
        guard let index = indexByKey[key] else { return nil }
        if menuPath.flatMap({ indexByKey[$0] }) == index { return menuFill.background }
        return index == currentIndex ? currentFill.background : nil
    }
}

/// The first or the last row of a tree.
enum TreeEdge {
    case top
    case bottom
}

/// Draws the rows of a ``ChangedFilesTree`` over the fills of its lit rows, and gives their tooltips.
private final class TreeCanvas: NSView, NSViewToolTipOwner {
    weak var tree: ChangedFilesTree?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        tree?.drawRows(in: dirtyRect, on: self)
    }

    override func resetCursorRects() {
        tree?.addCursorRects(on: self)
    }

    func resetToolTips(_ rects: [NSRect]) {
        removeAllToolTips()
        for rect in rects { addToolTip(rect, owner: self, userData: nil) }
    }

    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        tree?.toolTip(at: point) ?? ""
    }
}

/// What a project's base list opens under; clicks pass through it to the row.
private final class BaseAnchor: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension ReviewFile {
    /// The colour of the file's name, as every changed-files list gives it.
    var nameColor: RGBA {
        GitColors.kind(kind)
    }
}
