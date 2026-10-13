import AppKit
import DrakkarCore
import DrakkarState

// MARK: - Rollback Changes

/// Rollback Changes: the tracked changes of the reviewed copy as a tree with check boxes.
///
/// Your branch goes back to its last commit; a workspace goes back to how the files are in main.
/// Cannot be undone.
@MainActor
final class RollbackDialog {
    let view: DialogView
    /// The tree takes the keyboard: arrows move, Space checks.
    let tree: RollbackTree
    private let facts: RollbackFacts
    private weak var store: ReviewStore?
    private let summary = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody)
    private let deleteAdded: Checkbox
    private let deleteAddedRow: DimmableView
    private let warning = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let run = FilledButton("Rollback", fill: Theme.Color.statusError)

    init(_ facts: RollbackFacts, store: ReviewStore) {
        self.facts = facts
        self.store = store
        tree = RollbackTree(files: facts.files, checked: facts.checked)
        deleteAdded = Checkbox(
            "Delete local copies of added files",
            isOn: store.deletesAddedCopies,
            font: Typography.row
        )
        deleteAddedRow = DimmableView(deleteAdded)
        var items: [StackBody.Item] = [
            .init(view: tree, gapBefore: 0),
            .init(view: summary, gapBefore: DesignTokens.Space.s10),
            .init(view: deleteAddedRow, gapBefore: DesignTokens.Space.s10, height: ReviewMetrics.rollbackCheckRow),
            .init(view: warning, gapBefore: DesignTokens.Space.s10),
        ]
        if let busy = facts.busyAgent {
            let state = busy == .needsYou ? "is waiting for you" : "is working"
            let line = RichText()
                .add("●  ", DesignTokens.Text.small.nsFont, Theme.Color.statusWaiting)
                .add(
                    "claude in \(facts.name) \(state); tell it, or it may redo these files.",
                    DesignTokens.Text.small.nsFont,
                    Theme.Color.statusWaiting
                )
                .label()
                .wraps()
            items.append(.init(view: line, gapBefore: DesignTokens.Space.s10))
        }
        let accessory = InlineRow([
            (DialogParts.branch(facts.name), 0),
            (
                TextLabel(
                    facts.workspace.isMain ? "uncommitted · your tab" : "back to \(facts.base)",
                    style: DesignTokens.Text.monoSmall,
                    color: Theme.Color.textMuted
                ),
                DesignTokens.Space.s10
            ),
        ])
        let close = ChromeButton("Close", style: .plain) { store.closeDialog() }
        close.toolTip = "Esc"
        view = DialogView(
            title: "Rollback Changes",
            accessory: accessory,
            width: ReviewMetrics.dialogWidth,
            body: StackBody(items),
            hint: "Space check · ⌘↵ rollback · Esc close",
            buttons: [close, run]
        )
        run.onPress = { [weak self] in self?.rollback() }
        view.onDefault = { [weak self] in self?.rollback() }
        view.onCancel = { store.closeDialog() }
        view.requiresCommandForDefault = true
        tree.onChange = { [weak self] in self?.update() }
        deleteAdded.onChange = { [weak self] _ in self?.update() }
        update()
    }

    private var checkedFiles: [ReviewFile] {
        facts.files.filter { tree.checked.contains($0.path) }
    }

    private func update() {
        let checked = checkedFiles
        let hasAdded = checked.contains(where: ReviewFileActions.isAdded)
        summary.stringValue = ReviewFileActions.summary(checked)
        deleteAddedRow.isEnabled = hasAdded
        deleteAddedRow.toolTip = hasAdded ? nil : "No added files are checked"
        warning.attributedStringValue = explanation(checked, hasAdded: hasAdded).value
        run.isEnabled = !checked.isEmpty
        view.bodyDidResize()
    }

    /// What the checked files go back to, and what happens to added ones.
    private func explanation(_ checked: [ReviewFile], hasAdded: Bool) -> RichText {
        let font = DesignTokens.Text.small.nsFont
        let muted = Theme.Color.textMuted
        let text = RichText()
        guard !checked.isEmpty else { return text.add("Check the files to roll back.", font, muted) }
        text.add("Cannot be undone.", ReviewType.strong12, Theme.Color.textPrimary)
        if !facts.workspace.isMain {
            text.add(
                " Checked files go back to how they are in \(facts.base); the change is left uncommitted in the worktree.",
                font,
                muted
            )
        } else if checked.contains(where: { !ReviewFileActions.isAdded($0) }) {
            text.add(" Modified files go back to the last commit", font, muted)
            if let head = facts.head { text.add(" " + head, DesignTokens.Text.monoSmall.nsFont, muted) }
            text.add(".", font, muted)
        }
        guard hasAdded else { return text }
        if deleteAdded.isOn {
            text.add(" Added files leave git and are ", font, muted)
            text.add("deleted from disk", font, Theme.Color.statusError)
            text.add(".", font, muted)
        } else {
            text.add(" Added files leave git and stay on disk as untracked (red).", font, muted)
        }
        return text
    }

    private func rollback() {
        guard let store, !tree.checked.isEmpty, !store.isRunning else { return }
        run.isEnabled = false
        let paths = tree.checked
        let deleting = deleteAdded.isOn && checkedFiles.contains(where: ReviewFileActions.isAdded)
        Task { await store.runRollback(paths, deletingAdded: deleting) }
    }
}

/// A view that greys its content out and lets no click through while disabled.
private final class DimmableView: FlippedView {
    private let content: NSView

    var isEnabled = true {
        didSet { alphaValue = isEnabled ? 1 : ReviewMetrics.disabledAlpha }
    }

    init(_ content: NSView) {
        self.content = content
        super.init(frame: .zero)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        content.frame = NSRect(x: 0, y: 0, width: min(bounds.width, content.fittingSize.width), height: bounds.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isEnabled ? super.hitTest(point) : nil
    }
}

// MARK: - Tree

/// The changed files of the Rollback dialog: CHANGES at the root, folders and files with check boxes.
///
/// A folder's box is ticked when every file inside is, dashed when some are. A click on a row or Space
/// on the current one checks or clears it, with everything inside for a folder; the chevron folds.
final class RollbackTree: Surface, DialogBody {
    /// Runs after the checked files changed.
    var onChange: (() -> Void)?
    private(set) var checked: Set<String>
    private let files: [ReviewFile]
    private var collapsed: Set<String> = []
    private var rows: [Row] = []
    /// Index of the current row; shown once the keyboard moved it.
    private var cursor: Int?
    private let scrollView = NSScrollView()
    private let list = FlippedView()

    /// A row: the CHANGES root, a folder, or a file.
    private enum Row {
        case root
        case folder(path: String, name: String, depth: Int)
        case file(ReviewFile, depth: Int)

        /// The key of a folder for folding; the root's is empty.
        var folderKey: String? {
            switch self {
            case .root: ""
            case .folder(let path, _, _): path
            case .file: nil
            }
        }
    }

    init(files: [ReviewFile], checked: Set<String>) {
        self.files = files
        self.checked = checked
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderDivider,
            cornerRadius: DesignTokens.Radius.md
        )
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = list
        addSubview(scrollView)
        rebuild()
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var contentHeight: CGFloat {
        let count = CGFloat(rows.count)
        return count * ReviewMetrics.fileRowHeight + max(0, count - 1) * ReviewMetrics.fileRowGap
    }

    package func height(forWidth width: CGFloat) -> CGFloat {
        min(contentHeight, ReviewMetrics.rollbackTreeMaxHeight) + ReviewMetrics.rollbackTreePadding * 2
    }

    override package func layout() {
        super.layout()
        let padding = ReviewMetrics.rollbackTreePadding
        scrollView.frame = bounds.insetBy(dx: padding, dy: padding)
        let width = scrollView.frame.width
        if list.frame.width != width {
            list.frame = NSRect(x: 0, y: 0, width: width, height: contentHeight)
            for row in list.subviews { row.frame.size.width = width }
        }
    }

    /// Files inside `folder`, all of them for the root.
    private func files(in folder: String) -> [ReviewFile] {
        folder.isEmpty ? files : files.filter { $0.path.hasPrefix(folder + "/") }
    }

    private func state(of folder: String) -> TickBox.State {
        let inside = files(in: folder)
        let count = inside.count { checked.contains($0.path) }
        return count == 0 ? .off : (count == inside.count ? .on : .mixed)
    }

    private func rebuild() {
        rows = [.root]
        if !collapsed.contains("") {
            for row in ReviewTree.rows(files, collapsed: collapsed) {
                switch row {
                case .folder(let path, let name, let depth, _):
                    rows.append(.folder(path: path, name: name, depth: depth + 1))
                case .file(let file, let depth): rows.append(.file(file, depth: depth + 1))
                }
            }
        }
        list.subviews.forEach { $0.removeFromSuperview() }
        let width = list.frame.width
        var y: CGFloat = 0
        for (index, row) in rows.enumerated() {
            let view = makeRow(row, isCurrent: index == cursor)
            view.frame = NSRect(x: 0, y: y, width: width, height: ReviewMetrics.fileRowHeight)
            list.addSubview(view)
            y += ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap
        }
        list.frame.size.height = contentHeight
    }

    private func makeRow(_ row: Row, isCurrent: Bool) -> RollbackRow {
        let mono = DesignTokens.Text.monoSmall
        let view: RollbackRow
        switch row {
        case .root:
            view = RollbackRow(
                depth: 0,
                isOpen: !collapsed.contains(""),
                state: state(of: ""),
                icon: nil,
                name: DialogParts.caps("CHANGES"),
                trailing: TextLabel(
                    ReviewNaming.plural(files.count, "file", "files"),
                    style: mono,
                    color: Theme.Color.textMuted
                )
            )
        case .folder(let path, let name, let depth):
            view = RollbackRow(
                depth: depth,
                isOpen: !collapsed.contains(path),
                state: state(of: path),
                icon: .folder,
                name: TextLabel(name, font: ReviewType.folder, color: Theme.Color.textPrimary),
                trailing: TextLabel(
                    ReviewNaming.plural(files(in: path).count, "file", "files"),
                    style: mono,
                    color: Theme.Color.textMuted
                )
            )
        case .file(let file, let depth):
            let counts =
                file.isBinary
                ? RichText().add("bin", mono.nsFont, Theme.Color.textMuted)
                : RichText.counts(file.additions, file.deletions, font: mono.nsFont)
            view = RollbackRow(
                depth: depth,
                isOpen: nil,
                state: checked.contains(file.path) ? .on : .off,
                icon: .file,
                name: TextLabel(file.name, font: Typography.row, color: file.nameColor),
                trailing: counts.label(),
                stretchesName: true
            )
            view.toolTip = file.path
        }
        view.isCurrent = isCurrent
        view.onToggle = { [weak self] in self?.toggle(row) }
        view.onFold = { [weak self] in
            guard let key = row.folderKey else { return }
            self?.fold(key)
        }
        return view
    }

    private func toggle(_ row: Row) {
        let paths: [String]
        switch row {
        case .root: paths = files.map(\.path)
        case .folder(let path, _, _): paths = files(in: path).map(\.path)
        case .file(let file, _): paths = [file.path]
        }
        if paths.allSatisfy(checked.contains) {
            checked.subtract(paths)
        } else {
            checked.formUnion(paths)
        }
        rebuild()
        onChange?()
    }

    private func fold(_ key: String) {
        if collapsed.contains(key) { collapsed.remove(key) } else { collapsed.insert(key) }
        if let cursor, cursor >= rows.count { self.cursor = rows.count - 1 }
        rebuild()
        onChange?()
    }

    // MARK: - Keyboard

    override package var acceptsFirstResponder: Bool { true }

    override package func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.isEmpty else {
            super.keyDown(with: event)
            return
        }
        // Before the first key the cursor waits on the first checked file: what the dialog opened for.
        let step = cursor == nil ? 0 : 1
        let current = cursor ?? firstChecked
        switch event.specialKey {
        case .upArrow?: move(to: max(0, current - step))
        case .downArrow?: move(to: min(rows.count - 1, current + step))
        case .leftArrow?, .rightArrow?:
            guard rows.indices.contains(current), let key = rows[current].folderKey else { return }
            let isOpen = !collapsed.contains(key)
            if (event.specialKey == .leftArrow) == isOpen { fold(key) }
        default:
            guard event.charactersIgnoringModifiers == " ", rows.indices.contains(current) else {
                super.keyDown(with: event)
                return
            }
            cursor = current
            toggle(rows[current])
        }
    }

    private var firstChecked: Int {
        rows.firstIndex {
            if case .file(let file, _) = $0 { return checked.contains(file.path) }
            return false
        } ?? 0
    }

    private func move(to index: Int) {
        cursor = index
        rebuild()
        let step = ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap
        list.scrollToVisible(NSRect(x: 0, y: CGFloat(index) * step, width: 1, height: ReviewMetrics.fileRowHeight))
    }
}

/// A row of the Rollback tree: chevron, check box, icon, name and a note on the right.
private final class RollbackRow: Surface {
    var onToggle: (() -> Void)?
    var onFold: (() -> Void)?
    var isCurrent = false {
        didSet { background = isCurrent ? Theme.Color.surfaceSelected : nil }
    }
    private let depth: Int
    private let chevron: IconView?
    private let box = TickBox()
    private let icon: IconView?
    private let name: TextLabel
    private let trailing: TextLabel
    private let stretchesName: Bool

    /// Creates a row; `isOpen` is `nil` for a file, which has no chevron.
    init(
        depth: Int,
        isOpen: Bool?,
        state: TickBox.State,
        icon: Icon?,
        name: TextLabel,
        trailing: TextLabel,
        stretchesName: Bool = false
    ) {
        self.depth = depth
        chevron = isOpen.map {
            IconView($0 ? .chevronDown : .chevronRight, size: ReviewMetrics.chevron, color: Theme.Color.textMuted)
        }
        self.icon = icon.map { IconView($0, size: ReviewMetrics.folderIcon, color: Theme.Color.textMuted) }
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
            x += ReviewMetrics.folderIcon + gap
        }
        let trailingWidth = trailing.fittingWidth
        let right = bounds.width - ReviewMetrics.fileRowPadding
        let nameWidth = min(name.fittingWidth, max(0, right - trailingWidth - gap - x))
        place(name, x: x, height: bounds.height, width: nameWidth)
        let trailingX = stretchesName ? right - trailingWidth : x + nameWidth + gap
        place(trailing, x: trailingX, height: bounds.height, width: trailingWidth)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let chevron, point.x < chevron.frame.maxX + DesignTokens.Space.s6 / 2 {
            onFold?()
        } else {
            onToggle?()
        }
    }
}

// MARK: - Delete

/// Delete… on CHANGED FILES: the files by name; they go to the macOS Trash.
@MainActor
enum TrashFilesDialog {
    static func make(_ facts: TrashFacts, store: ReviewStore) -> DialogView {
        let cancel = DialogParts.cancel { store.closeDialog() }
        let trash = ChromeButton("Move to Trash", style: .destructive)
        let run: () -> Void = { [weak store] in
            guard let store else { return }
            Task { await store.runTrash() }
        }
        trash.onPress = run
        let body: any DialogBody
        let title: String
        var accessory: NSView?
        if facts.files.count == 1, let file = facts.files.first {
            title = "Delete \(file.name)?"
            let path = TextLabel(
                facts.workspace.path.appending(path: file.path).path(percentEncoded: false),
                style: DesignTokens.Text.monoSmall,
                color: Theme.Color.textMuted
            )
            path.lineBreakMode = .byTruncatingMiddle
            body = TextDialogBody(
                [
                    TextLabel(
                        "It goes to the macOS Trash; you can put it back from there.",
                        style: DesignTokens.Text.body,
                        color: Theme.Color.textBody
                    ).wraps(),
                    path,
                ],
                spacing: DesignTokens.Space.s6
            )
        } else {
            let count = ReviewNaming.plural(facts.files.count, "file", "files")
            title = facts.folder == nil ? "Delete \(count)?" : "Delete \(count) in"
            accessory = facts.folder.map {
                TextLabel($0 + "?", font: ReviewType.monoTitle, color: Theme.Color.textPrimary)
            }
            body = list(facts)
        }
        let dialog = DialogView(
            title: title,
            accessory: accessory,
            width: ReviewMetrics.trashDialogWidth,
            body: body,
            hint: "↵ move to Trash · Esc cancel",
            buttons: [cancel, trash]
        )
        dialog.onCancel = { store.closeDialog() }
        dialog.onDefault = run
        return dialog
    }

    /// The files in a grey box, then where they go.
    private static func list(_ facts: TrashFacts) -> StackBody {
        let box = DialogBox(padding: ReviewMetrics.trashBoxInsets)
        box.set(
            facts.files.map { file in
                let name = RichText()
                    .add(file.name, Typography.row, file.nameColor)
                    .add(
                        file.folder.isEmpty ? "" : "  " + file.folder + "/",
                        DesignTokens.Text.monoSmall.nsFont,
                        Theme.Color.textMuted
                    )
                let row = BoxRow([
                    .init(
                        view: IconView(.file, size: ReviewMetrics.folderIcon, color: Theme.Color.textMuted),
                        width: ReviewMetrics.folderIcon
                    ),
                    .init(view: name.label(), stretches: true),
                ])
                return (row, ReviewMetrics.trashRow)
            }
        )
        var items: [StackBody.Item] = [
            .init(view: box, gapBefore: 0),
            .init(
                view: TextLabel(
                    "They go to the macOS Trash; you can put them back from there.",
                    style: DesignTokens.Text.body,
                    color: Theme.Color.textBody
                ).wraps(),
                gapBefore: DesignTokens.Space.s8
            ),
        ]
        if let folder = facts.folder {
            items.append(
                .init(
                    view: DialogParts.note("Only the changed files in the folder; the rest of \(folder) stays."),
                    gapBefore: DesignTokens.Space.s8
                )
            )
        }
        return StackBody(items)
    }
}
