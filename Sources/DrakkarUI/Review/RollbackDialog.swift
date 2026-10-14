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

/// The changed files of the Rollback dialog: a ``CheckTree`` with CHANGES at the root, in a framed box
/// that scrolls past its highest.
final class RollbackTree: Surface, DialogBody {
    /// Runs after the checked files or the shown rows changed.
    var onChange: (() -> Void)?
    private(set) var checked: Set<String>
    private let files: [ReviewFile]
    private let scrollView = ChromeScrollView()
    private let list = CheckTree()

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
        list.onToggle = { [weak self] paths in
            guard let self else { return }
            self.checked = FileChecks.toggled(paths, in: self.checked)
            show()
            onChange?()
        }
        list.onResize = { [weak self] in
            self?.needsLayout = true
            self?.onChange?()
        }
        show()
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func show() {
        list.show([CheckTree.Section(title: "CHANGES", files: files)], checked: checked)
    }

    package func height(forWidth width: CGFloat) -> CGFloat {
        min(list.fittingHeight, ReviewMetrics.rollbackTreeMaxHeight) + ReviewMetrics.rollbackTreePadding * 2
    }

    override package func layout() {
        super.layout()
        let padding = ReviewMetrics.rollbackTreePadding
        scrollView.frame = bounds.insetBy(dx: padding, dy: padding)
        list.frame = NSRect(x: 0, y: 0, width: scrollView.frame.width, height: list.fittingHeight)
    }

    // The dialog focuses the box; the keys go to the tree inside.
    override package var acceptsFirstResponder: Bool { true }

    override package func keyDown(with event: NSEvent) {
        list.keyDown(with: event)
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
