import AppKit
import DrakkarCore
import DrakkarState

/// A tree of changed files, shared by Review's CHANGED FILES and the files of a commit in the Git log.
///
/// Folders are nested and compacted, file names in the colour of their change, with note counts and
/// `+a −d`.
///
/// A click puts the keyboard here: arrows move through the rows. The current row is bright while the tree
/// has the keyboard and dim otherwise. A right-click on a row opens its menu. Folders start open and the
/// folds are not kept.
package final class ChangedFilesTree: FlippedView {
    /// A file was clicked, or reached by the keyboard when `selectsOnMove` is on.
    var onSelect: ((String) -> Void)?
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
    private var collapsed: Set<String> = []
    private var shown: Shown?
    private var rows: [ReviewTreeRow] = []
    /// Path of the highlighted row when the keyboard or a click left it on a folder or on a file not
    /// selected yet; `nil` follows the selected file.
    private var cursor: String?
    /// The file this tree asked to select and the owner has not selected yet: when it arrives the cursor
    /// stays where the keyboard took it since; any other selection brings the cursor to the selected file.
    private var picked: String?
    /// Path of the row whose menu is open: it stays lit until the menu closes.
    private var menuPath: String?

    private struct Shown: Equatable {
        var files: [ReviewFile]
        var selected: String?
        var notes: [String: Int]
    }

    /// Shows `files`, highlighting `selected`; `notes` counts notes per path.
    ///
    /// - Parameters:
    ///   - files: The changed files.
    ///   - selected: The file shown next to the tree.
    ///   - notes: Notes per path.
    ///   - resetFolds: Opens every folder again, as for another commit.
    func show(_ files: [ReviewFile], selected: String?, notes: [String: Int] = [:], resetFolds: Bool = false) {
        if resetFolds { collapsed = [] }
        let wanted = Shown(files: files, selected: selected, notes: notes)
        if shown == wanted, !resetFolds { return }
        if selected != shown?.selected {
            if selected == picked { picked = nil } else { cursor = nil }
        }
        shown = wanted
        rebuild()
    }

    /// The height the rows take.
    var contentHeight: CGFloat {
        let step = ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap
        return CGFloat(rows.count) * step
    }

    private func rebuild() {
        guard let shown else { return }
        subviews.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 0
        let width = frame.width
        let current = cursor ?? shown.selected
        let highlight = hasKeyboard ? Theme.Color.surfaceSelected : Theme.Color.surfaceChrome
        rows = ReviewTree.rows(shown.files, collapsed: collapsed)
        for row in rows {
            let view: NSView
            switch row {
            case .folder(let path, let name, let depth, let fileCount):
                let inside = shown.files.filter { $0.path.hasPrefix(path + "/") }
                let folder = FolderRow(
                    path: path,
                    name: name,
                    depth: depth,
                    count: fileCount,
                    notes: inside.reduce(0) { $0 + (shown.notes[$1.path] ?? 0) },
                    open: !collapsed.contains(path),
                    highlight: path == menuPath ? Theme.Color.surfaceSelected : (path == current ? highlight : nil)
                )
                folder.onToggle = { [weak self] in
                    self?.cursor = path
                    self?.toggle(path)
                    self?.takeFocus()
                }
                folder.onSelect = { [weak self] in
                    self?.cursor = path
                    self?.rebuild()
                    self?.takeFocus()
                }
                view = folder
            case .file(let file, let depth):
                let fileRow = FileRow(
                    file,
                    depth: depth,
                    notes: shown.notes[file.path] ?? 0,
                    highlight: file.path == menuPath
                        ? Theme.Color.surfaceSelected : (file.path == current ? highlight : nil)
                )
                fileRow.onSelect = { [weak self] in self?.pick(row, select: true) }
                view = fileRow
            }
            // No autoresizing: `resize` sets the rows' width itself, and a mask would widen them a
            // second time when the tree's frame follows.
            view.frame = NSRect(x: 0, y: y, width: width, height: ReviewMetrics.fileRowHeight)
            addSubview(view)
            y += ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap
        }
        let height = max(y, 0)
        let grew = frame.height != height
        setFrameSize(NSSize(width: width, height: height))
        if grew { onResize?() }
        onFoldsChange?(TreeFolds(rows.map { $0.node(collapsed: collapsed) }))
    }

    private func toggle(_ folder: String) {
        if collapsed.contains(folder) { collapsed.remove(folder) } else { collapsed.insert(folder) }
        rebuild()
    }

    /// Opens every folder.
    func expandAll() {
        guard !collapsed.isEmpty else { return }
        collapsed = []
        rebuild()
    }

    /// Closes every folder.
    func collapseAll() {
        guard let shown else { return }
        let folders = ReviewTree.folders(shown.files)
        guard collapsed != folders else { return }
        collapsed = folders
        rebuild()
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

    override package var acceptsFirstResponder: Bool { true }

    private var hasKeyboard: Bool {
        window?.firstResponder === self
    }

    override package func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        // The current row follows where the keyboard is.
        if accepted { rebuild() }
        return accepted
    }

    override package func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { rebuild() }
        return accepted
    }

    override package func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        takeFocus()
    }

    /// Gives the tree the keyboard; false when the window keeps it elsewhere.
    @discardableResult
    func takeFocus() -> Bool {
        if window?.firstResponder === self { return true }
        return window?.makeFirstResponder(self) ?? false
    }

    // MARK: - Menu

    override package func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let step = ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap
        let index = Int((point.y / step).rounded(.down))
        guard point.y >= 0, rows.indices.contains(index) else { return }
        showMenu(Self.scope(of: rows[index]), row: rows[index].path, at: event.locationInWindow)
    }

    /// Opens the menu of the row at `path` under it.
    package func showMenu(forRow path: String) {
        guard let index = rows.firstIndex(where: { $0.path == path }) else { return }
        let step = ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap
        let bottom = NSPoint(x: DesignTokens.Space.s24, y: CGFloat(index) * step + ReviewMetrics.fileRowHeight)
        showMenu(Self.scope(of: rows[index]), row: path, at: convert(bottom, to: nil))
    }

    /// Opens the menu of `scope` at `point` in the window; `path` is the row that stays lit meanwhile.
    func showMenu(_ scope: ReviewScope, row path: String?, at point: NSPoint) {
        guard let window, let entries = menuEntries?(scope), !entries.isEmpty else { return }
        let menu = PopupMenu(entries, width: ReviewMetrics.treeMenuWidth)
        menuPath = path
        rebuild()
        menu.show(in: window, anchor: nil, placement: .at(point)) { [weak self] in
            self?.menuPath = nil
            self?.rebuild()
        }
    }

    private static func scope(of row: ReviewTreeRow) -> ReviewScope {
        switch row {
        case .folder(let path, _, _, _): .folder(path)
        case .file(let file, _): .file(file.path)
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
        if let currentRow { onTreeCommand?(command, Self.scope(of: currentRow)) }
        return true
    }

    override package func keyDown(with event: NSEvent) {
        if handleTreeCommand(event) { return }
        if let onRollback, Self.isRollbackKey(event) {
            if let currentRow { onRollback(Self.scope(of: currentRow)) }
            return
        }
        if handleReturnOrTab(event) { return }
        guard let key = event.treeKey else {
            // The diff's own keys work from the tree too; the diff sits outside the sidebar.
            if onOtherKey?(event) != true { super.keyDown(with: event) }
            return
        }
        let index = rows.firstIndex { $0.path == currentPath }
        // A key with nothing to do stays here: passed on, an arrow would reach the diff or beep.
        switch TreeNavigation.step(key, from: index, in: rows.map { $0.node(collapsed: collapsed) }) {
        case .move(let target):
            pick(rows[target], select: selectsOnMove)
            scrollToCursor()
        case .expand(let folder), .collapse(let folder):
            toggle(rows[folder].path)
        case nil:
            if key == .right, case .file? = currentRow { onEnterDiff?() }
        }
    }

    private var currentPath: String? {
        cursor ?? shown?.selected
    }

    private var currentRow: ReviewTreeRow? {
        rows.first { $0.path == currentPath }
    }

    /// Tab and ⇧Tab go into the diff; Return folds or unfolds a folder, and on a file goes into the diff
    /// or, where moves do not select, selects it.
    private func handleReturnOrTab(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty else { return false }
        switch event.specialKey {
        case .tab?, .backTab?:
            guard let onEnterDiff else { return false }
            onEnterDiff()
        case .carriageReturn?, .enter?:
            switch currentRow {
            case .folder(let path, _, _, _)?: toggle(path)
            case .file?:
                if selectsOnMove {
                    onEnterDiff?()
                } else if let currentRow {
                    pick(currentRow, select: true)
                }
            case nil: return false
            }
        default:
            return false
        }
        return true
    }

    /// ⌥⌘Z: Rollback… of the current row.
    private static func isRollbackKey(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command, .option]
            && event.charactersIgnoringModifiers?.lowercased() == "z"
    }

    /// Puts the cursor on `row`; with `select`, a file is selected.
    private func pick(_ row: ReviewTreeRow, select: Bool) {
        cursor = row.path
        if select, case .file(let file, _) = row {
            picked = file.path
            onSelect?(file.path)
        }
        rebuild()
        // After `onSelect`: closing a note editor hands the keyboard to the diff.
        takeFocus()
    }

    private func scrollToCursor() {
        guard let index = rows.firstIndex(where: { $0.path == cursor }) else { return }
        let step = ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap
        scrollToVisible(NSRect(x: 0, y: CGFloat(index) * step, width: 1, height: ReviewMetrics.fileRowHeight))
    }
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

/// A folder row: chevron, folder icon, its name, notes and changed files at any depth in it.
private final class FolderRow: TreeRow {
    var onToggle: (() -> Void)?
    var onSelect: (() -> Void)?
    private let depth: Int
    private let chevron: IconView
    private let icon = IconView(.folder, size: ReviewMetrics.folderIcon, color: Theme.Color.textMuted)
    private let name: TextLabel
    private let notes: TextLabel?
    private let count: TextLabel

    init(path: String, name: String, depth: Int, count: Int, notes: Int, open: Bool, highlight: RGBA?) {
        self.depth = depth
        chevron = IconView(
            open ? .chevronDown : .chevronRight,
            size: ReviewMetrics.chevron,
            color: Theme.Color.textMuted
        )
        self.name = TextLabel(name, font: ReviewType.folder, color: Theme.Color.textPrimary)
        self.notes =
            notes > 0 ? TextLabel("● \(notes)", style: DesignTokens.Text.monoSmall, color: Theme.Color.accentText) : nil
        self.count = TextLabel("\(count)", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        super.init(background: highlight, cornerRadius: DesignTokens.Radius.sm)
        [chevron, icon, self.name, self.count].forEach(addSubview)
        showsPointingHand = true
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
        x += ReviewMetrics.folderIcon + gap
        var right = bounds.width - ReviewMetrics.fileRowPadding
        right -= measured(count).width
        place(count, x: right)
        if let notes {
            right -= gap + measured(notes).width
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

/// A file row: file icon, name in the colour of its change, notes, `+a −d`.
private final class FileRow: TreeRow {
    var onSelect: (() -> Void)?
    private let icon = IconView(.file, size: ReviewMetrics.folderIcon, color: Theme.Color.textMuted)
    private let name: TextLabel
    private let notes: TextLabel?
    private let stat: TextLabel
    private let depth: Int

    init(_ file: ReviewFile, depth: Int, notes: Int, highlight: RGBA?) {
        self.depth = depth
        name = TextLabel(file.name, font: Typography.row, color: file.nameColor)
        self.notes =
            notes > 0 ? TextLabel("● \(notes)", style: DesignTokens.Text.monoSmall, color: Theme.Color.accentText) : nil
        if file.isBinary {
            stat = TextLabel("bin", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        } else {
            let color = highlight != nil ? Theme.Color.textBody : Theme.Color.textMuted
            var parts: [String] = []
            if file.additions > 0 { parts.append("+\(file.additions)") }
            if file.deletions > 0 { parts.append("−\(file.deletions)") }
            stat = TextLabel(parts.joined(separator: " "), style: DesignTokens.Text.monoSmall, color: color)
        }
        super.init(background: highlight, cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        [icon, name, stat].forEach(addSubview)
        if let notes = self.notes { addSubview(notes) }
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(file.path) · \(Self.word(file))")
    }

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
        x += ReviewMetrics.folderIcon + gap
        var right = bounds.width - ReviewMetrics.fileRowPadding - measured(stat).width
        place(stat, x: right)
        if let notes {
            right -= gap + measured(notes).width
            place(notes, x: right)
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
}

extension ReviewFile {
    /// The colour the Files tree gives the file's mark; a deleted file, which that tree never shows, is red.
    var nameColor: RGBA {
        switch kind {
        case .added, .copied: Theme.Color.statusDone
        case .untracked, .deleted, .conflicted: Theme.Color.statusError
        case .modified, .renamed: Theme.Color.statusWorking
        }
    }
}
