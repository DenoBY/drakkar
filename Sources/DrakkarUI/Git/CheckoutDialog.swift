import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of Checkout tag or revision, from `BranchActions.dc.html`.
private enum CheckoutMetrics {
    static let width: CGFloat = 600
    /// The field: `padding: 12px 16px 6px`, 34 tall, search icon 13.
    static let fieldTop: CGFloat = 12
    static let fieldBottom: CGFloat = 6
    static let searchIcon: CGFloat = 13
    /// The matches: 336 tall, `padding: 0 10px 6px`; group labels 26, 4 above a later group.
    static let listHeight: CGFloat = 336
    static let listSide: CGFloat = 10
    static let listBottom: CGFloat = 6
    static let groupRow: CGFloat = 26
    static let groupGap: CGFloat = 4
    static let icon: CGFloat = 13
    /// The note bar: at least 36 tall, `padding: 9px 16px`, 18-point lines.
    static let noteMinimum: CGFloat = 36
    static let notePadding: CGFloat = 9
}

private enum CheckoutKey {
    static let down: UInt16 = 125
    static let up: UInt16 = 126
}

/// Checkout tag or revision…: one field, matches grouped by kind, a note on what checkout does.
@MainActor
enum CheckoutDialog {
    /// - Returns: The window and its search field, which takes focus.
    static func make(
        store: CheckoutStore,
        onCheckout: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> (dialog: DialogView, focus: NSView) {
        let body = CheckoutBody(store: store)
        let cancel = ChromeButton("Cancel", style: .plain, onPress: onCancel)
        let checkout = DimmablePrimaryButton("Checkout")
        checkout.onPress = onCheckout
        let dialog = DialogView(
            title: "Checkout tag or revision",
            width: CheckoutMetrics.width,
            body: body,
            hint: "↑↓ select · ↵ checkout · Esc close",
            buttons: [cancel, checkout]
        )
        dialog.onCancel = onCancel
        dialog.onDefault = onCheckout
        body.onSubmit = onCheckout
        body.onCancel = onCancel
        body.onRender = { [weak dialog] in
            checkout.isEnabled = store.selected != nil && !store.isCheckingOut
            checkout.toolTip = store.selected.map(command)
            dialog?.bodyDidResize()
        }
        return (dialog, body.searchField)
    }

    private static func command(for target: CheckoutTarget) -> String {
        target.kind == .remote ? "git checkout --track \(target.name)" : "git checkout \(target.name)"
    }
}

private final class CheckoutBody: FlippedView, DialogBody, NSTextFieldDelegate {
    var onRender: (() -> Void)?
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    private let store: CheckoutStore
    private let field = SearchBox(
        placeholder: "Tag, branch, hash or commit message",
        font: Typography.monoRow,
        iconSize: CheckoutMetrics.searchIcon,
        padding: DesignTokens.Space.s10
    )
    private let scroll = ChromeScrollView()
    private let content = FlippedView()
    private var rows: [NSView] = []
    private let noteBar = Surface(background: Theme.Color.surfaceSidebar)
    private let note = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody).wraps()
    private var loop: ObservationLoop?
    private var shownSelection: String?

    init(store: CheckoutStore) {
        self.store = store
        super.init(frame: .zero)
        field.field.delegate = self
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = content
        noteBar.dividers = [.top, .bottom]
        noteBar.addSubview(note)
        [field, scroll, noteBar].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var searchField: NSView { field.field }

    private func render() {
        if field.field.stringValue != store.query { field.field.stringValue = store.query }
        field.note.stringValue =
            store.query.isEmpty ? "" : (store.matchCount == 1 ? "1 match" : "\(store.matchCount) matches")
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        let needle = store.query.trimmingCharacters(in: .whitespaces)
        for group in store.groups {
            let label = TextLabel("", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
            label.attributedStringValue = GitFormat.caps(group.title)
            rows.append(label)
            for target in group.targets {
                let row = TargetRow(
                    target: target,
                    isSelected: target.id == store.selectedID,
                    needle: needle,
                    project: store.project
                )
                row.onClick = { [weak self] in
                    self?.store.select(target)
                }
                rows.append(row)
            }
        }
        if store.groups.isEmpty, !store.isLoading {
            let empty = TextLabel(
                store.error ?? "Nothing matches “\(store.query)”",
                style: DesignTokens.Text.small,
                color: store.error == nil ? Theme.Color.textMuted : Theme.Color.statusError
            )
            rows.append(empty)
        }
        rows.forEach(content.addSubview)
        note.stringValue = noteText()
        if let error = store.error, !store.groups.isEmpty {
            note.stringValue = error
            note.color = Theme.Color.statusError
        } else {
            note.color = Theme.Color.textBody
        }
        onRender?()
        needsLayout = true
        if shownSelection != store.selectedID {
            shownSelection = store.selectedID
            DispatchQueue.main.async { [weak self] in self?.scrollToSelection() }
        }
    }

    private func noteText() -> String {
        guard let target = store.selected else { return "Pick a tag, a branch or a commit." }
        switch target.kind {
        case .tag, .commit:
            return "Detached HEAD at \(target.name). To keep commits made there, use New branch…."
        case .local:
            return "Switches your main checkout to \(target.name)."
        case .remote:
            let remote = store.remoteBranch(of: target)
            return "Checks out a new local \(remote.branch) that tracks \(remote.remote)."
        case .inWorkspace(let workspace):
            return "\(target.name) is checked out \(store.project.checkedOutNote(holder: workspace))."
        }
    }

    private func scrollToSelection() {
        guard let row = rows.first(where: { ($0 as? TargetRow)?.targetID == store.selectedID }) else { return }
        content.scrollToVisible(row.frame)
    }

    func controlTextDidChange(_ notification: Notification) {
        store.query = field.field.stringValue
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            store.moveSelection(by: 1)
        case #selector(NSResponder.moveUp(_:)):
            store.moveSelection(by: -1)
        case #selector(NSResponder.insertNewline(_:)):
            onSubmit?()
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
        default:
            return false
        }
        return true
    }

    // MARK: - Layout

    private func noteHeight(_ width: CGFloat) -> CGFloat {
        let text = note.fittingHeight(width: width - DesignTokens.Space.s16 * 2)
        return max(CheckoutMetrics.noteMinimum, text + CheckoutMetrics.notePadding * 2)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        CheckoutMetrics.fieldTop + DesignTokens.Size.field + CheckoutMetrics.fieldBottom + CheckoutMetrics.listHeight
            + noteHeight(width)
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let inner = width - DesignTokens.Space.s16 * 2
        field.frame = NSRect(
            x: DesignTokens.Space.s16,
            y: CheckoutMetrics.fieldTop,
            width: inner,
            height: DesignTokens.Size.field
        )
        field.needsLayout = true
        let listTop = CheckoutMetrics.fieldTop + DesignTokens.Size.field + CheckoutMetrics.fieldBottom
        let listHeight = CheckoutMetrics.listHeight - CheckoutMetrics.listBottom
        scroll.frame = NSRect(
            x: CheckoutMetrics.listSide,
            y: listTop,
            width: width - CheckoutMetrics.listSide * 2,
            height: listHeight
        )
        let rowWidth = scroll.frame.width
        var y: CGFloat = 0
        for (index, row) in rows.enumerated() {
            if row is TargetRow {
                row.frame = NSRect(x: 0, y: y, width: rowWidth, height: GitMetrics.fileRow)
                y += GitMetrics.fileRow
            } else {
                if index > 0 { y += CheckoutMetrics.groupGap }
                content.place(row, x: DesignTokens.Space.s8, top: y, height: CheckoutMetrics.groupRow, width: rowWidth)
                y += CheckoutMetrics.groupRow
            }
        }
        content.frame = NSRect(x: 0, y: 0, width: rowWidth, height: max(y, listHeight))
        let noteTop = listTop + CheckoutMetrics.listHeight
        let barHeight = noteHeight(width)
        noteBar.frame = NSRect(x: 0, y: noteTop, width: width, height: barHeight)
        note.frame = NSRect(
            x: DesignTokens.Space.s16,
            y: CheckoutMetrics.notePadding,
            width: inner,
            height: barHeight - CheckoutMetrics.notePadding * 2
        )
    }
}

/// A match: icon, name with the typed text marked, subject, and the hash, kind or date.
private final class TargetRow: ClickableSurface {
    let targetID: String
    private let icon: GitIconView
    private let name = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    private let subject = TextLabel("", font: Typography.row, color: Theme.Color.textMuted)
    private let meta: TextLabel

    init(target: CheckoutTarget, isSelected: Bool, needle: String, project: ProjectStore) {
        targetID = target.id
        let busy = !target.isAvailable
        let isRef = target.kind != .tag && target.kind != .commit
        icon = GitIconView(
            target.kind == .tag ? .tag : (target.kind == .commit ? .commit : .branch),
            color: isRef ? Theme.Color.statusRemote : (isSelected ? Theme.Color.textBody : Theme.Color.textMuted)
        )
        let metaText: String =
            switch target.kind {
            case .tag: target.hash.map(GitText.short) ?? ""
            case .local: "local"
            case .remote: "remote"
            case .inWorkspace(let holder): project.checkedOutNote(holder: holder)
            case .commit: target.date.map { GitFormat.date($0) } ?? ""
            }
        meta = TextLabel(
            metaText,
            style: DesignTokens.Text.monoSmall,
            color: busy ? Theme.Color.statusWaiting : (isSelected ? Theme.Color.textBody : Theme.Color.textMuted)
        )
        super.init(background: isSelected ? Theme.Color.surfaceSelected : nil, cornerRadius: DesignTokens.Radius.sm)
        let nameColor =
            busy
            ? Theme.Color.textMuted : (target.kind == .commit ? Theme.Color.statusWaiting : Theme.Color.textPrimary)
        name.attributedStringValue = Self.marked(
            target.name,
            needle: needle,
            font: Typography.monoRow,
            color: nameColor
        )
        subject.attributedStringValue = Self.marked(
            target.subject,
            needle: needle,
            font: Typography.row,
            color: isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        )
        if busy { toolTip = "Checked out in a workspace; open its tab instead" }
        [icon, name, subject, meta].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// `text` with the first hit of `needle` on the search-match fill.
    private static func marked(_ text: String, needle: String, font: NSFont, color: RGBA) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: GitFormat.text(text, font, color))
        guard !needle.isEmpty, let range = text.range(of: needle, options: .caseInsensitive) else { return result }
        result.addAttributes(
            [
                .backgroundColor: Theme.Color.searchMatch.nsColor,
                .foregroundColor: Theme.Color.textPrimary.nsColor,
            ],
            range: NSRange(range, in: text)
        )
        return result
    }

    override func layout() {
        super.layout()
        let size = CheckoutMetrics.icon
        let gap = DesignTokens.Space.s10
        var x = DesignTokens.Space.s8
        icon.frame = NSRect(x: x, y: (bounds.height - size) / 2, width: size, height: size)
        x += size + gap
        let metaWidth = meta.fittingWidth
        let right = bounds.width - DesignTokens.Space.s8
        place(meta, x: right - metaWidth, height: bounds.height, width: metaWidth)
        let nameWidth = min(name.fittingWidth, right - metaWidth - x)
        place(name, x: x, height: bounds.height, width: nameWidth)
        x += nameWidth + gap
        place(subject, x: x, height: bounds.height, width: max(0, right - metaWidth - gap - x))
    }
}

extension ProjectStore {
    /// The note of a branch another worktree holds: `in workspace ring-buffer`, or `in agent-31c0` for a
    /// worktree that is not a workspace.
    func checkedOutNote(holder: String) -> String {
        workspaces.contains { $0.name == holder } ? "in workspace \(holder)" : "in \(holder)"
    }
}
