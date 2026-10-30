import AppKit
import DrakkarCore
import DrakkarState

/// Changed files as a tree with check boxes: a caps root per section (CHANGES, UNVERSIONED), then
/// compressed folders and files; Rollback Changes and the Commit window show it.
///
/// A folder's box is ticked when every file inside is, dashed when some are; ``FileChecks`` holds the
/// rules and the owner the checked paths. Without ``onSelect`` a click on a row or Space on the
/// current one checks or clears it. With it the box checks and the rest of a row picks it, a file
/// for its diff. The chevron and ←→ fold.
final class CheckTree: FlippedView {
    /// A root row and the files under it.
    struct Section: Equatable {
        var title: String
        var files: [ReviewFile]
        /// Whether the root is open when its owner keeps that, as the Commit window does for UNVERSIONED;
        /// `nil` lets the tree fold it, open at first.
        var isOpen: Bool?
        /// The folder of the project of a copy of several repositories the section holds, `web/`: the root
        /// is the project, named as in CHANGED FILES, and its folders start below it. `nil` for a caps root.
        var project: String?
    }

    /// Runs with the paths of the row whose box was clicked: one file, or every file inside.
    var onToggle: (([String]) -> Void)?
    /// Runs with the title of a root whose owner keeps its fold (``Section/isOpen``) and whether it opened.
    var onFoldSection: ((String, Bool) -> Void)?
    /// Runs when the cursor reaches a file; `nil` makes a click anywhere on a row check it.
    var onSelect: ((String) -> Void)?
    /// Runs after folding changed the number of rows.
    var onResize: (() -> Void)?
    /// Runs with a file shown as conflicted (``show(_:checked:selected:conflicted:)``) when its Resolve… is
    /// clicked.
    var onResolve: ((String) -> Void)?
    /// Runs on Tab and ⇧Tab, which then leave the tree; `nil` leaves them to the window.
    var onTab: (() -> Void)?
    /// Dims the current row while the keyboard is elsewhere, as Review's CHANGED FILES does.
    var showsFocus = false
    /// Space around the rows.
    var inset: CGFloat = 0
    private var sections: [Section] = []
    private var checked: Set<String> = []
    private var selected: String?
    private var conflicted: [String: String] = [:]
    /// Keys of folded rows: ``Row/key``.
    private var collapsed: Set<String> = []
    /// Keys of the folders of a section with its own fold already closed on arrival.
    private var seenFolders: Set<String> = []
    private var rows: [Row] = []
    /// Key of the current row; the selected file's until the keyboard or a click moves it.
    private var cursor: String?

    private enum Row {
        case root(section: Int)
        case folder(section: Int, path: String, name: String, depth: Int, fileCount: Int)
        case file(ReviewFile, depth: Int)

        /// What folding and the cursor keep; folders carry their section, file paths are unique.
        var key: String {
            switch self {
            case .root(let section): "\(section):"
            case .folder(let section, let path, _, _, _): "\(section):\(path)"
            case .file(let file, _): "/" + file.path
            }
        }

        var isFolder: Bool {
            if case .file = self { return false }
            return true
        }

        var depth: Int {
            switch self {
            case .root: 0
            case .folder(_, _, _, let depth, _), .file(_, let depth): depth
            }
        }
    }

    /// Shows the files; the rows are built again only when something they show changed.
    ///
    /// - Parameters:
    ///   - sections: The roots in order; empty ones are left out.
    ///   - checked: Paths whose boxes are ticked.
    ///   - selected: The file picked for its diff; the cursor goes to it when it changes.
    ///   - conflicted: Files of a stopped merge or rebase not resolved yet, with the tooltip of their
    ///     Resolve…: `conflicted` after the name and Resolve… on the right.
    func show(
        _ sections: [Section],
        checked: Set<String>,
        selected: String? = nil,
        conflicted: [String: String] = [:]
    ) {
        guard
            sections != self.sections || checked != self.checked || selected != self.selected
                || conflicted != self.conflicted
        else { return }
        if selected != self.selected {
            cursor = selected.map { "/" + $0 }
            if let selected {
                for (index, section) in sections.enumerated() where section.isOpen != nil {
                    ReviewTree.revealFolders(
                        to: selected,
                        in: section.files,
                        keyPrefix: Row.root(section: index).key,
                        collapsed: &collapsed
                    )
                }
            }
        }
        self.sections = sections
        self.checked = checked
        self.selected = selected
        self.conflicted = conflicted
        rebuild()
    }

    private var step: CGFloat { ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap }

    /// The height that shows every row.
    var fittingHeight: CGFloat {
        CGFloat(rows.count) * step - (rows.isEmpty ? 0 : ReviewMetrics.fileRowGap) + inset * 2
    }

    override func layout() {
        super.layout()
        for (index, view) in subviews.enumerated() {
            view.frame = NSRect(
                x: inset,
                y: inset + CGFloat(index) * step,
                width: bounds.width - inset * 2,
                height: ReviewMetrics.fileRowHeight
            )
        }
    }

    /// Paths of the files under a row, the row's own for a file.
    private func paths(of row: Row) -> [String] {
        switch row {
        case .root(let section): sections[section].files.map(\.path)
        case .folder(let section, let path, _, _, _):
            sections[section].files.map(\.path).filter { $0.hasPrefix(path + "/") }
        case .file(let file, _): [file.path]
        }
    }

    private func rebuild() {
        let count = rows.count
        rows = []
        for (index, section) in sections.enumerated() where !section.files.isEmpty {
            let root = Row.root(section: index)
            rows.append(root)
            guard isOpen(root) else { continue }
            if section.isOpen != nil {
                // A section the owner folds is UNVERSIONED: its folders open closed.
                ReviewTree.foldNewFolders(
                    of: section.files,
                    keyPrefix: root.key,
                    reveal: section.files.first { $0.path == selected }?.path,
                    seen: &seenFolders,
                    collapsed: &collapsed
                )
            }
            let folded = Set(
                collapsed.compactMap { key in key.hasPrefix(root.key) ? String(key.dropFirst(root.key.count)) : nil }
            )
            for row in ReviewTree.rows(section.files, under: section.project ?? "", collapsed: folded) {
                switch row {
                case .folder(let path, let name, let depth, let fileCount, _):
                    rows.append(.folder(section: index, path: path, name: name, depth: depth + 1, fileCount: fileCount))
                case .file(let file, let depth):
                    rows.append(.file(file, depth: depth + 1))
                case .unversioned, .project:
                    // `ReviewTree.rows` neither groups nor heads projects.
                    break
                }
            }
        }
        subviews.forEach { $0.removeFromSuperview() }
        for row in rows { addSubview(makeRow(row)) }
        needsLayout = true
        if rows.count != count { onResize?() }
    }

    private func makeRow(_ row: Row) -> CheckTreeRow {
        let mono = DesignTokens.Text.monoSmall
        let view: CheckTreeRow
        let box = Self.boxState(FileChecks.state(of: paths(of: row), checked: checked))
        switch row {
        case .root(let section):
            let isProject = sections[section].project != nil
            view = CheckTreeRow(
                depth: 0,
                isOpen: isOpen(row),
                state: box,
                icon: isProject ? .folder : nil,
                name: isProject
                    ? TextLabel(sections[section].title, font: ReviewType.folder, color: Theme.Color.textPrimary)
                    : DialogParts.caps(sections[section].title),
                trailing: TextLabel(
                    ReviewNaming.plural(sections[section].files.count, "file", "files"),
                    style: mono,
                    color: Theme.Color.textMuted
                )
            )
        case .folder(_, _, let name, let depth, let fileCount):
            view = CheckTreeRow(
                depth: depth,
                isOpen: !collapsed.contains(row.key),
                state: box,
                icon: .folder,
                name: TextLabel(name, font: ReviewType.folder, color: Theme.Color.textPrimary),
                trailing: TextLabel(
                    ReviewNaming.plural(fileCount, "file", "files"),
                    style: mono,
                    color: Theme.Color.textMuted
                )
            )
        case .file(let file, let depth):
            let counts =
                file.countsStandIn.map { RichText().add($0, mono.nsFont, Theme.Color.textMuted) }
                ?? RichText.counts(file.additions, file.deletions, font: mono.nsFont)
            view = CheckTreeRow(
                depth: depth,
                isOpen: nil,
                state: box,
                icon: GitColors.icon(file.name, kind: file.kind),
                name: GitColors.name(file.name, kind: file.kind, font: Typography.row),
                trailing: counts.label(),
                stretchesName: true
            )
            view.dimsIcon = GitColors.dimsIcon(file.kind)
            view.toolTip = file.deletedHint
            if let hint = conflicted[file.path] {
                view.showConflict(hint: hint) { [weak self] in self?.onResolve?(file.path) }
            }
        }
        view.currentColor = currentColor(hasKeyboard: window?.firstResponder === self)
        view.isCurrent = row.key == cursor
        view.onToggle = { [weak self] in self?.toggle(row) }
        if row.isFolder { view.onFold = { [weak self] in self?.fold(row) } }
        if onSelect != nil {
            view.onPick = { [weak self] in
                guard let self else { return }
                window?.makeFirstResponder(self)
                move(to: row)
            }
        }
        return view
    }

    private static func boxState(_ check: GroupCheck) -> TickBox.State {
        switch check {
        case .all: .on
        case .some: .mixed
        case .none: .off
        }
    }

    private func toggle(_ row: Row) {
        onToggle?(paths(of: row))
    }

    /// True when a folder or a root shows what is inside.
    private func isOpen(_ row: Row) -> Bool {
        if case .root(let section) = row, let isOpen = sections[section].isOpen { return isOpen }
        return !collapsed.contains(row.key)
    }

    private func fold(_ row: Row) {
        if case .root(let section) = row, let isOpen = sections[section].isOpen {
            // Shown at once; the owner keeps it and shows the same back.
            sections[section].isOpen = !isOpen
            onFoldSection?(sections[section].title, !isOpen)
        } else if collapsed.contains(row.key) {
            collapsed.remove(row.key)
        } else {
            collapsed.insert(row.key)
        }
        rebuild()
    }

    /// Puts the cursor on a row; a file shows its diff when the tree picks files.
    private func move(to row: Row) {
        cursor = row.key
        if case .file(let file, _) = row, let onSelect {
            selected = file.path
            onSelect(file.path)
        }
        showCurrent()
        if let index = rows.firstIndex(where: { $0.key == cursor }) {
            scrollToVisible(
                NSRect(x: 0, y: inset + CGFloat(index) * step, width: 1, height: ReviewMetrics.fileRowHeight)
            )
        }
    }

    /// The current row's highlight: dimmed while the keyboard is elsewhere when the tree shows focus.
    private func currentColor(hasKeyboard: Bool) -> RGBA {
        showsFocus && !hasKeyboard ? Theme.Color.surfaceSelectedInactive : Theme.Color.surfaceSelected
    }

    /// Marks the current row, in the highlight of where the keyboard is.
    private func showCurrent(hasKeyboard: Bool? = nil) {
        let color = currentColor(hasKeyboard: hasKeyboard ?? (window?.firstResponder === self))
        for (index, view) in subviews.enumerated() {
            guard let row = view as? CheckTreeRow else { continue }
            row.currentColor = color
            row.isCurrent = rows.indices.contains(index) && rows[index].key == cursor
        }
    }

    // MARK: - Keyboard

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { showCurrent(hasKeyboard: true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { showCurrent(hasKeyboard: false) }
        return accepted
    }

    override func keyDown(with event: NSEvent) {
        // Tab and ⇧Tab only: ⌃Tab and ⌥Tab stay the window's.
        if event.keyCode == TreeKeys.tab, event.modifierFlags.isDisjoint(with: [.control, .option, .command]),
            let onTab
        {
            onTab()
            return
        }
        var index = rows.firstIndex { $0.key == cursor }
        if index == nil, onSelect == nil, event.treeKey != nil || event.charactersIgnoringModifiers == " " {
            // Before the first key the cursor waits on the first checked file: what the dialog opened for.
            let first = rows.firstIndex {
                if case .file(let file, _) = $0 { return checked.contains(file.path) }
                return false
            }
            index = first ?? 0
            if event.treeKey == .up || event.treeKey == .down, let index, rows.indices.contains(index) {
                move(to: rows[index])
                return
            }
        }
        if event.charactersIgnoringModifiers == " ",
            event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
        {
            guard let index, rows.indices.contains(index) else { return }
            cursor = rows[index].key
            toggle(rows[index])
            return
        }
        guard let key = event.treeKey else {
            super.keyDown(with: event)
            return
        }
        let nodes = rows.map { TreeNode(depth: $0.depth, isFolder: $0.isFolder, isExpanded: isOpen($0)) }
        switch TreeNavigation.step(key, from: index, in: nodes) {
        case .move(let target): move(to: rows[target])
        case .expand(let folder), .collapse(let folder):
            cursor = rows[folder].key
            fold(rows[folder])
        case nil: break
        }
    }
}

/// A row of a ``CheckTree``: chevron, check box, icon, name and a note on the right.
private final class CheckTreeRow: Surface {
    var onToggle: (() -> Void)?
    var onFold: (() -> Void)?
    /// Runs on a click beside the box; `nil` makes such a click check the row.
    var onPick: (() -> Void)?
    var isCurrent = false {
        didSet { background = isCurrent ? currentColor : nil }
    }
    /// The highlight of the current row.
    var currentColor = Theme.Color.surfaceSelected
    /// Dims the type icon, as for a deleted file.
    var dimsIcon: Bool {
        get { icon?.isIgnored ?? false }
        set { icon?.isIgnored = newValue }
    }
    private let depth: Int
    private let chevron: IconView?
    private let box = TickBox()
    private let icon: FileIconView?
    private let name: TextLabel
    private let trailing: TextLabel
    private let stretchesName: Bool
    /// `conflicted` after the name and Resolve… before the note, on a file of a stopped merge or rebase.
    private var conflictNote: TextLabel?
    private var resolve: TextLabel?
    private var onResolve: (() -> Void)?
    private var resolveTip: NSView.ToolTipTag?
    /// Kept alive here: a tooltip rect does not retain its owner.
    private var resolveHint: NSString = ""

    /// Creates a row; `isOpen` is `nil` for a file, which has no chevron.
    init(
        depth: Int,
        isOpen: Bool?,
        state: TickBox.State,
        icon: FileIconContent?,
        name: TextLabel,
        trailing: TextLabel,
        stretchesName: Bool = false
    ) {
        self.depth = depth
        chevron = isOpen.map {
            IconView($0 ? .chevronDown : .chevronRight, size: ReviewMetrics.chevron, color: Theme.Color.textMuted)
        }
        self.icon = icon.map { FileIconView($0) }
        self.name = name
        self.trailing = trailing
        self.stretchesName = stretchesName
        super.init(background: nil, cornerRadius: DesignTokens.Radius.sm)
        box.state = state
        showsPointingHand = true
        [chevron, box, self.icon, name, trailing].compactMap(\.self).forEach(addSubview)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(name.stringValue)
        setAccessibilityValue(state == .on ? 1 : (state == .mixed ? 2 : 0))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Marks the file as not resolved yet; `onResolve` runs on its Resolve…, whose tooltip is `hint`.
    func showConflict(hint: String, onResolve: @escaping () -> Void) {
        resolveHint = hint as NSString
        let note = TextLabel(
            "conflicted",
            font: DesignTokens.Text.small.resized(to: DesignTokens.Text.monoSmall.size),
            color: Theme.Color.statusError
        )
        let resolve = TextLabel("Resolve…", style: DesignTokens.Text.small, color: Theme.Color.accentText)
        [note, resolve].forEach(addSubview)
        conflictNote = note
        self.resolve = resolve
        self.onResolve = onResolve
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let gap = DesignTokens.Space.s6
        var x = ReviewMetrics.fileRowPadding + CGFloat(depth) * ReviewMetrics.treeIndent
        if let chevron { place(chevron, x: x, height: bounds.height) }
        x += ReviewMetrics.chevron + gap
        place(box, x: x, height: bounds.height, width: Metrics.checkboxSize)
        x += Metrics.checkboxSize + gap
        if let icon {
            place(icon, x: x, height: bounds.height)
            x += FileIcon.slot + gap
        }
        let trailingWidth = trailing.fittingWidth
        let right = bounds.width - ReviewMetrics.fileRowPadding
        if let resolve, let conflictNote {
            layoutConflict(resolve: resolve, note: conflictNote, from: x, to: right - trailingWidth - gap)
            place(trailing, x: right - trailingWidth, height: bounds.height, width: trailingWidth)
            return
        }
        let nameWidth = min(name.fittingWidth, max(0, right - trailingWidth - gap - x))
        place(name, x: x, height: bounds.height, width: nameWidth)
        let trailingX = stretchesName ? right - trailingWidth : x + nameWidth + gap
        place(trailing, x: trailingX, height: bounds.height, width: trailingWidth)
    }

    /// Name, `conflicted` and Resolve… between `left` and `right`; the name gives way first.
    private func layoutConflict(resolve: TextLabel, note: TextLabel, from left: CGFloat, to right: CGFloat) {
        let gap = DesignTokens.Space.s6
        let height = bounds.height
        let resolveWidth = resolve.fittingWidth
        place(resolve, x: right - resolveWidth, height: height, width: resolveWidth)
        // The row takes every click, so the label cannot hold a tooltip of its own.
        if let resolveTip { removeToolTip(resolveTip) }
        resolveTip = addToolTip(resolve.frame, owner: resolveHint, userData: nil)
        let end = right - resolveWidth - gap
        // In a narrow column the name keeps its room: its red already says it conflicts.
        note.isHidden = name.fittingWidth + gap + note.fittingWidth > end - left
        let noteWidth = note.isHidden ? 0 : note.fittingWidth
        let nameWidth = min(name.fittingWidth, max(0, end - noteWidth - gap - left))
        place(name, x: left, height: height, width: nameWidth)
        let noteX = left + nameWidth + gap
        place(note, x: noteX, height: height, width: min(noteWidth, max(0, end - noteX)))
    }

    // VoiceOver's press ticks or clears the box, as a click on it does.
    override func accessibilityPerformPress() -> Bool {
        onToggle?()
        return onToggle != nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let gap = DesignTokens.Space.s6 / 2
        if let chevron, point.x < chevron.frame.maxX + gap {
            onFold?()
        } else if let resolve, let onResolve, point.x >= resolve.frame.minX - gap, point.x <= resolve.frame.maxX + gap {
            onResolve()
        } else if let onPick, point.x >= box.frame.maxX + gap {
            // A double click on a folder folds it, as the chevron does.
            if event.clickCount == 2, let onFold { onFold() } else { onPick() }
        } else {
            onToggle?()
        }
    }
}

/// Key codes the tree reads besides its arrows.
private enum TreeKeys {
    static let tab: UInt16 = 48
}
