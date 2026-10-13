import AppKit
import DrakkarCore
import DrakkarState

/// The CHANGED FILES column: a folder tree of the changed files, note counts and line counts.
///
/// A click puts the keyboard here: arrows move through the rows, a file shows in the diff as it is reached.
/// The current row is bright while the column has the keyboard and dim while the diff has it; →, Return
/// and Tab on a file hand the keyboard to the diff.
package final class ReviewFileList: Surface {
    var onSelect: ((String) -> Void)?
    /// Called when a key asks to go into the diff.
    var onEnterDiff: (() -> Void)?
    private let header = TextLabel("CHANGED FILES", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let hintBox = Surface(background: Theme.Color.surfaceTerminal, cornerRadius: DesignTokens.Radius.sm)
    private let hint = TextLabel("", font: ReviewType.hint, color: Theme.Color.textMuted).wraps()
    private let scrollView = NSScrollView()
    private let list = FlippedView()
    private var collapsed: Set<String> = []
    private var shown: Shown?
    private var rows: [ReviewTreeRow] = []
    /// Path of the highlighted row when the keyboard or a click left it on a folder or on a file not
    /// shown yet; `nil` follows the shown file.
    private var cursor: String?
    /// The file this list asked to show and the store has not shown yet: when it arrives the cursor stays
    /// where the keyboard took it since; any other selection brings the cursor to the shown file.
    private var picked: String?

    private struct Shown: Equatable {
        var files: [ReviewFile]
        var selected: String?
        var notes: [String: Int]
    }

    init() {
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.right]
        header.attributedStringValue = NSAttributedString(
            string: "CHANGED FILES",
            attributes: [
                .font: DesignTokens.Text.labelCaps.nsFont,
                .foregroundColor: Theme.Color.textMuted.nsColor,
                .kern: DesignTokens.Text.labelCaps.tracking * DesignTokens.Text.labelCaps.size,
            ]
        )
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = list
        addSubview(header)
        addSubview(count)
        addSubview(scrollView)
        hintBox.addSubview(hint)
        addSubview(hintBox)
        showFocus()
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `files`, highlighting `selected`; `notes` counts notes per path.
    func show(_ files: [ReviewFile], selected: String?, notes: [String: Int]) {
        let wanted = Shown(files: files, selected: selected, notes: notes)
        if shown == wanted { return }
        if selected != shown?.selected {
            if selected == picked { picked = nil } else { cursor = nil }
        }
        shown = wanted
        count.stringValue = "\(files.count)"
        needsLayout = true
        rebuild()
    }

    private func rebuild() {
        guard let shown else { return }
        list.subviews.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 0
        let width = bounds.width - ReviewMetrics.filesPadding * 2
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
                    highlight: path == current ? highlight : nil
                )
                folder.onToggle = { [weak self] in
                    self?.cursor = path
                    self?.toggle(path)
                    self?.takeFocus()
                }
                view = folder
            case .file(let file, let depth):
                let fileRow = FileRow(
                    file,
                    depth: depth,
                    notes: shown.notes[file.path] ?? 0,
                    highlight: file.path == current ? highlight : nil
                )
                fileRow.onSelect = { [weak self] in self?.pick(row) }
                view = fileRow
            }
            // No autoresizing: `layout` sets the rows' width itself, and a mask would widen them a
            // second time when the list's frame follows.
            view.frame = NSRect(x: 0, y: y, width: width, height: ReviewMetrics.fileRowHeight)
            list.addSubview(view)
            y += ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap
        }
        list.frame = NSRect(x: 0, y: 0, width: width, height: max(y, 0))
    }

    private func toggle(_ folder: String) {
        if collapsed.contains(folder) { collapsed.remove(folder) } else { collapsed.insert(folder) }
        rebuild()
    }

    // MARK: - Keyboard

    override package var acceptsFirstResponder: Bool { true }

    private var hasKeyboard: Bool {
        window?.firstResponder === self
    }

    override package func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { showFocus() }
        return accepted
    }

    override package func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { showFocus() }
        return accepted
    }

    /// The current row and the key hint follow where the keyboard is.
    private func showFocus() {
        hint.stringValue = hasKeyboard ? "↑↓ files · ←→ folders · → ↩ Tab to the diff" : "Tab, ← or Esc comes back here"
        needsLayout = true
        rebuild()
    }

    override package func mouseDown(with event: NSEvent) {
        takeFocus()
    }

    override package func keyDown(with event: NSEvent) {
        if handleDiffKey(event) { return }
        guard let key = Self.treeKey(of: event) else {
            super.keyDown(with: event)
            return
        }
        let index = rows.firstIndex { $0.path == currentPath }
        // A key with nothing to do stays here: passed on, an arrow would reach the diff or beep.
        switch TreeNavigation.step(key, from: index, in: rows.map { $0.node(collapsed: collapsed) }) {
        case .move(let target):
            pick(rows[target])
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

    /// Tab and ⇧Tab go into the diff; Return goes there from a file and folds or unfolds a folder.
    private func handleDiffKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty else { return false }
        switch event.specialKey {
        case .tab?, .backTab?:
            onEnterDiff?()
        case .carriageReturn?, .enter?:
            switch currentRow {
            case .folder(let path, _, _, _)?: toggle(path)
            case .file?: onEnterDiff?()
            case nil: return false
            }
        default:
            return false
        }
        return true
    }

    private static func treeKey(of event: NSEvent) -> TreeKey? {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch (event.specialKey, modifiers) {
        case (.upArrow, []): return .up
        case (.downArrow, []): return .down
        case (.leftArrow, []): return .left
        case (.rightArrow, []): return .right
        case (.home, []), (.upArrow, .option): return .first
        case (.end, []), (.downArrow, .option): return .last
        default: return nil
        }
    }

    /// Puts the cursor on `row`; a file shows in the diff.
    private func pick(_ row: ReviewTreeRow) {
        cursor = row.path
        if case .file(let file, _) = row {
            picked = file.path
            onSelect?(file.path)
        }
        rebuild()
        // After `onSelect`: closing a note editor hands the keyboard to the diff.
        takeFocus()
    }

    private func takeFocus() {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    private func scrollToCursor() {
        guard let index = rows.firstIndex(where: { $0.path == cursor }) else { return }
        let step = ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap
        list.scrollToVisible(NSRect(x: 0, y: CGFloat(index) * step, width: 1, height: ReviewMetrics.fileRowHeight))
    }

    override package func layout() {
        super.layout()
        let padding = ReviewMetrics.filesPadding
        let rowHeight = ReviewMetrics.fileRowHeight
        let inner = bounds.width - padding * 2
        place(header, x: padding * 2, top: padding, height: rowHeight, width: inner - padding * 2)
        let countWidth = count.fittingWidth
        place(count, x: bounds.width - padding * 2 - countWidth, top: padding, height: rowHeight, width: countWidth)
        let top = padding + rowHeight + ReviewMetrics.filesHeaderBottom
        let hintPadding = ReviewMetrics.treeHintPadding
        let hintHeight = hint.fittingHeight(width: max(0, inner - hintPadding * 2)) + hintPadding * 2
        hintBox.frame = NSRect(x: padding, y: bounds.height - padding - hintHeight, width: inner, height: hintHeight)
        hint.frame = NSRect(
            x: hintPadding,
            y: hintPadding,
            width: max(0, inner - hintPadding * 2),
            height: hintHeight - hintPadding * 2
        )
        scrollView.frame = NSRect(
            x: padding,
            y: top,
            width: inner,
            height: max(0, hintBox.frame.minY - padding - top)
        )
        if list.frame.width != inner { resizeRows(to: inner) }
    }

    /// Widens or narrows the rows in place: a drag of the column's edge calls this on every move,
    /// and building the rows again each time made the drag stutter.
    private func resizeRows(to width: CGFloat) {
        for row in list.subviews where row.frame.width != width {
            row.frame.size.width = width
            row.needsLayout = true
        }
        list.frame.size.width = width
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
        toolTip = path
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
        onToggle?()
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
        name = TextLabel(file.name, font: Typography.row, color: Self.nameColor(file.kind))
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
        let change = "\(file.path) · \(Self.word(file))"
        toolTip = change
        setAccessibilityRole(.button)
        setAccessibilityLabel(change)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The colour the Files tree gives the file's mark; a deleted file, which that tree never shows, is red.
    static func nameColor(_ kind: FileChangeKind) -> RGBA {
        switch kind {
        case .added, .copied: Theme.Color.statusDone
        case .untracked, .deleted, .conflicted: Theme.Color.statusError
        case .modified, .renamed: Theme.Color.statusWorking
        }
    }

    /// The change in words for the tooltip, as the Files tree words its marks.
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
        onSelect?()
    }
}
