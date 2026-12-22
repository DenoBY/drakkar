import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of Checkout tag or revision.
private enum CheckoutMetrics {
    static let width = Scale.length(600)
    /// The field: `padding: 12px 16px 6px`, 34 tall, search icon 13.
    static let fieldTop: CGFloat = DesignTokens.Space.s12
    static let fieldBottom: CGFloat = DesignTokens.Space.s6
    static let searchIcon: CGFloat = 13
    /// The matches: 336 tall, `padding: 0 10px 6px`; group labels 26, 4 above a later group.
    static let listHeight = Scale.length(336)
    static let listSide: CGFloat = DesignTokens.Space.s10
    static let listBottom: CGFloat = DesignTokens.Space.s6
    static let groupRow: CGFloat = DesignTokens.Size.s26
    static let groupGap: CGFloat = DesignTokens.Space.s4
    static let icon: CGFloat = 13
    /// The note bar: at least 36 tall, `padding: 9px 16px`, 18-point lines.
    static let noteMinimum: CGFloat = DesignTokens.Size.s36
    static let notePadding = Scale.length(9)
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
        let checkout = ChromeButton("Checkout", style: .primary)
        checkout.onPress = onCheckout
        let dialog = DialogView(
            title: store.project?.gitTitle("Checkout tag or revision") ?? "Checkout tag or revision",
            width: CheckoutMetrics.width,
            body: body,
            hint: [.keys("↑↓", "select"), .confirm("checkout"), .cancel],
            buttons: [cancel, checkout],
            sizeKey: .checkout
        )
        dialog.onCancel = onCancel
        dialog.onDefault = onCheckout
        body.onSubmit = onCheckout
        body.onCancel = onCancel
        body.onRender = { [weak dialog] in
            checkout.isEnabled = store.selected != nil && !store.isCheckingOut
            dialog?.bodyDidResize()
        }
        return (dialog, body.searchField)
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
    /// The matches, drawn: the first letter typed matches well over a thousand.
    private let list = DrawnList(label: "Matches")
    private let empty = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let noteBar = Surface(background: Theme.Color.surfaceSidebar)
    private let note = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody).wraps()
    private let painter = CheckoutRowPainter()
    private var loop: ObservationLoop?
    private var shownSelection: String?
    /// The groups and the search text the list shows: the same again only moves the selection.
    private var shownGroups: [CheckoutGroup]?
    private var shownNeedle = ""
    /// The copies holding the shown branches, whose notes are read again on every render.
    private var holders: Set<String> = []

    init(store: CheckoutStore) {
        self.store = store
        super.init(frame: .zero)
        field.field.delegate = self
        list.drawItem = { [weak self] index, rect, isSelected, view in
            self?.painter.draw(index, in: rect, isSelected: isSelected, view: view)
        }
        list.sideInset = CheckoutMetrics.listSide
        list.onPick = { [weak self] id, _ in self?.pick(id) }
        list.itemValue = { [weak self] index in self?.painter.spokenValue(index) }
        empty.isHidden = true
        noteBar.dividers = [.top, .bottom]
        noteBar.addSubview(note)
        [field, list, empty, noteBar].forEach(addSubview)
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
            store.query.isEmpty ? "" : plural(store.matchCount, "match", "matches")
        let needle = store.query.trimmingCharacters(in: .whitespaces)
        let groups = store.groups
        var redraw = false
        if groups != shownGroups || needle != shownNeedle {
            shownGroups = groups
            shownNeedle = needle
            holders = Self.holders(in: groups)
            painter.lines = groups.flatMap { group in
                [CheckoutLine.group(group.title)] + group.targets.map(CheckoutLine.target)
            }
            painter.needle = needle
            redraw = true
        }
        let notes = Dictionary(
            uniqueKeysWithValues: holders.map { ($0, store.project?.checkedOutNote(holder: $0) ?? "in \($0)") }
        )
        if notes != painter.notes {
            painter.notes = notes
            redraw = true
        }
        list.show(painter.items, selectedID: store.selectedID, redraw: redraw)
        empty.isHidden = !(groups.isEmpty && !store.isLoading)
        if !empty.isHidden {
            empty.stringValue = store.error ?? "Nothing matches “\(store.query)”"
            empty.color = store.error == nil ? Theme.Color.textMuted : Theme.Color.statusError
        }
        note.stringValue = noteText()
        if let error = store.error, !groups.isEmpty {
            note.stringValue = error
            note.color = Theme.Color.statusError
        } else {
            note.color = Theme.Color.textBody
        }
        onRender?()
        needsLayout = true
        if shownSelection != store.selectedID {
            shownSelection = store.selectedID
            DispatchQueue.main.async { [weak self] in self?.list.revealSelection() }
        }
    }

    private static func holders(in groups: [CheckoutGroup]) -> Set<String> {
        var holders: Set<String> = []
        for group in groups {
            for target in group.targets {
                if case .inWorkspace(let holder) = target.kind { holders.insert(holder) }
            }
        }
        return holders
    }

    private func pick(_ id: String) {
        guard let target = painter.target(id) else { return }
        store.select(target)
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
            return
                "\(target.name) is checked out \(store.project?.checkedOutNote(holder: workspace) ?? "in \(workspace)")."
        }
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
        // The matches take the room of a taller window.
        let listArea = CheckoutMetrics.listHeight + spareHeight
        let listHeight = listArea - CheckoutMetrics.listBottom
        list.frame = NSRect(x: 0, y: listTop, width: width, height: listHeight)
        // Where the list would put a line of its own: the empty list shows the reason instead.
        place(
            empty,
            x: CheckoutMetrics.listSide + DesignTokens.Space.s8,
            top: listTop,
            height: CheckoutMetrics.groupRow,
            width: width - CheckoutMetrics.listSide * 2
        )
        let noteTop = listTop + listArea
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

/// A line of the matches: a group label or a match.
private enum CheckoutLine {
    case group(String)
    case target(CheckoutTarget)
}

/// Draws the lines of the matches: a group label, or a match with its icon, its name with the typed text
/// marked, its subject, and the hash, kind or date.
private final class CheckoutRowPainter {
    var lines: [CheckoutLine] = [] {
        didSet { makeItems() }
    }
    /// The trimmed search text, marked where it first appears in a name and a subject.
    var needle = ""
    /// The note of each copy holding a shown branch: `in workspace ring-buffer`.
    var notes: [String: String] = [:]
    private(set) var items: [DrawnListItem] = []
    private var targets: [String: CheckoutTarget] = [:]
    private let label = TextStamp(style: DesignTokens.Text.labelCaps)
    private let name = TextStamp(font: Typography.monoRow)
    private let subject = TextStamp(font: Typography.row)
    private let meta = TextStamp(style: DesignTokens.Text.monoSmall)

    func target(_ id: String) -> CheckoutTarget? {
        targets[id]
    }

    private func makeItems() {
        var items: [DrawnListItem] = []
        var targets: [String: CheckoutTarget] = [:]
        items.reserveCapacity(lines.count)
        for (index, line) in lines.enumerated() {
            switch line {
            case .group(let title):
                let gap = index > 0 ? CheckoutMetrics.groupGap : 0
                items.append(.heading(title, height: CheckoutMetrics.groupRow, gap: gap))
            case .target(let target):
                let busy = "Checked out in a workspace; open its tab instead"
                items.append(
                    .row(
                        target.id,
                        height: GitMetrics.fileRow,
                        label: target.name,
                        toolTip: target.isAvailable ? nil : busy,
                        isEnabled: target.isAvailable
                    )
                )
                targets[target.id] = target
            }
        }
        self.items = items
        self.targets = targets
    }

    /// The subject and the hash, kind or date of the match at `index`, as VoiceOver reads them after its
    /// name: `Fix the order total · local`.
    func spokenValue(_ index: Int) -> String? {
        guard case .target(let target) = lines[index] else { return nil }
        return [target.subject, metaText(target)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func draw(_ index: Int, in rect: NSRect, isSelected: Bool, view: NSView) {
        switch lines[index] {
        case .group(let title):
            label.set(title, color: Theme.Color.textMuted)
            label.draw(
                x: rect.minX + DesignTokens.Space.s8,
                top: rect.minY,
                height: rect.height,
                width: rect.width,
                in: view
            )
        case .target(let target):
            drawTarget(target, in: rect, isSelected: isSelected, view: view)
        }
    }

    private func drawTarget(_ target: CheckoutTarget, in rect: NSRect, isSelected: Bool, view: NSView) {
        let busy = !target.isAvailable
        let isRef = target.kind != .tag && target.kind != .commit
        let size = CheckoutMetrics.icon
        let gap = DesignTokens.Space.s10
        let muted = isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        var x = rect.minX + DesignTokens.Space.s8
        GitIconView.draw(
            target.kind == .tag ? .gitTag : (target.kind == .commit ? .commit : .branch),
            color: isRef ? Theme.Color.statusRemote : muted,
            in: NSRect(x: x, y: rect.minY + (rect.height - size) / 2, width: size, height: size)
        )
        x += size + gap
        meta.set(metaText(target), color: busy ? Theme.Color.statusWaiting : muted)
        let metaWidth = meta.fittingWidth
        let right = rect.maxX - DesignTokens.Space.s8
        meta.draw(x: right - metaWidth, top: rect.minY, height: rect.height, width: metaWidth, in: view)
        let nameColor =
            busy
            ? Theme.Color.textMuted : (target.kind == .commit ? Theme.Color.statusWaiting : Theme.Color.textPrimary)
        name.set(CheckoutText.marked(target.name, needle: needle, font: Typography.monoRow, color: nameColor))
        let nameWidth = min(name.fittingWidth, right - metaWidth - x)
        name.draw(x: x, top: rect.minY, height: rect.height, width: nameWidth, in: view)
        x += nameWidth + gap
        subject.set(CheckoutText.marked(target.subject, needle: needle, font: Typography.row, color: muted))
        subject.draw(x: x, top: rect.minY, height: rect.height, width: max(0, right - metaWidth - gap - x), in: view)
    }

    private func metaText(_ target: CheckoutTarget) -> String {
        switch target.kind {
        case .tag: target.hash.map(GitText.short) ?? ""
        case .local: "local"
        case .remote: "remote"
        case .inWorkspace(let holder): notes[holder] ?? ""
        case .commit: target.date.map { GitFormat.date($0) } ?? ""
        }
    }
}

/// The text of a match in Checkout tag or revision.
enum CheckoutText {
    /// `text` with the first hit of `needle` on the search-match fill.
    static func marked(_ text: String, needle: String, font: NSFont, color: RGBA) -> NSAttributedString {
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
}

extension CheckoutProject {
    /// The note of a branch another worktree holds: `in workspace ring-buffer`, or `in agent-31c0` for a
    /// worktree that is not a workspace.
    func checkedOutNote(holder: String) -> String {
        workspaces.contains { $0.name == holder } ? "in workspace \(holder)" : "in \(holder)"
    }
}
