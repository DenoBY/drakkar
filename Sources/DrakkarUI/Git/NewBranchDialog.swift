import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of New branch; Rename branch has the same form.
enum NewBranchMetrics {
    static let width = Scale.length(460)
    /// A two-column form: labels 44 wide, 12 to the fields, 10 between rows; `padding: 16px 16px 4px`.
    static let top: CGFloat = DesignTokens.Space.s16
    static let bottom: CGFloat = DesignTokens.Space.s4
    static let labelWidth: CGFloat = DesignTokens.Size.s44
    static let columnGap: CGFloat = DesignTokens.Space.s12
    static let rowGap: CGFloat = DesignTokens.Space.s10
    static let messageGap: CGFloat = DesignTokens.Space.s6
    static let listGap: CGFloat = DesignTokens.Space.s4
    /// The From list: `padding: 4px`, rows 28, at most this many before it scrolls.
    static let listPadding: CGFloat = DesignTokens.Space.s4
    static let listRows = 6
    static let checkoutRow: CGFloat = DesignTokens.Size.s28
    static let icon: CGFloat = 13
    static let chevron: CGFloat = 10
}

/// New branch… ⌥⌘N: name with its check, the revision to start from, Checkout branch.
@MainActor
enum NewBranchDialog {
    /// - Returns: The form and its name field, which takes focus.
    static func make(
        store: NewBranchStore,
        onCreate: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> (dialog: DialogView, focus: NSView) {
        let body = NewBranchBody(store: store)
        let cancel = ChromeButton("Cancel", style: .plain, onPress: onCancel)
        let create = ChromeButton("Create", style: .primary)
        create.onPress = onCreate
        let dialog = DialogView(
            title: store.isForAllProjects
                ? "New branch in all projects" : store.project?.gitTitle("New branch") ?? "New branch",
            width: NewBranchMetrics.width,
            body: body,
            hint: [.confirm("create"), .cancel],
            buttons: [cancel, create],
            sizeKey: .newBranch
        )
        dialog.onCancel = onCancel
        dialog.onDefault = onCreate
        body.onSubmit = onCreate
        body.onCancel = onCancel
        body.onRender = { [weak dialog] in
            create.isEnabled = store.canCreate
            dialog?.bodyDidResize()
        }
        return (dialog, body.nameField)
    }
}

private final class NewBranchBody: FlippedView, DialogBody, NSTextFieldDelegate {
    var onRender: (() -> Void)?
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    private let store: NewBranchStore
    private let nameLabel = TextLabel("Name", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private let fromLabel = TextLabel("From", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private let field = FieldBox(text: "", placeholder: "branch-name")
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let picker = BaseButton()
    private let list = Surface(
        background: Theme.Color.surfaceChrome,
        border: Theme.Color.borderControl,
        cornerRadius: DesignTokens.Radius.md
    )
    private let listScroll = ChromeScrollView()
    private let listContent = FlippedView()
    private var listRows: [BaseRow] = []
    /// What the rows of the From list show; nil until the list first opens.
    private var builtRows: BaseRows?
    private let checkout = Checkbox("Checkout branch", isOn: true, font: DesignTokens.Text.small.nsFont)
    private let error = GitErrorView()
    private var shownError: String?
    private var isListOpen = false {
        didSet {
            render()
            onRender?()
        }
    }
    private var loop: ObservationLoop?

    init(store: NewBranchStore) {
        self.store = store
        super.init(frame: .zero)
        field.field.delegate = self
        field.field.stringValue = store.name
        picker.onClick = { [weak self] in self?.isListOpen.toggle() }
        checkout.isOn = store.checkout
        checkout.onChange = { [weak store] on in store?.checkout = on }
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.documentView = listContent
        let side = NewBranchMetrics.listPadding
        listScroll.clipInsets = NSEdgeInsets(top: 0, left: side, bottom: 0, right: side)
        list.addSubview(listScroll)
        [nameLabel, field, message, fromLabel, picker, list, checkout, error].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var nameField: NSView { field.field }

    private func render() {
        if field.field.stringValue.trimmingCharacters(in: .whitespaces) != store.name {
            field.field.stringValue = store.name
        }
        message.stringValue = store.check.message
        switch store.check.tone {
        case .fine: message.color = Theme.Color.textMuted
        case .error: message.color = Theme.Color.statusError
        }
        field.isInvalid = store.check.tone == .error
        if let base = store.base { picker.show(base, isOpen: isListOpen) }
        list.isHidden = !isListOpen
        // A typed letter changes neither: hundreds of rows are built only for the list on screen.
        let rows = BaseRows(bases: store.bases, selected: store.base)
        if isListOpen, rows != builtRows { build(rows) }
        error.show(store.error ?? "", output: store.errorOutput)
        error.isHidden = store.error == nil
        onRender?()
        if store.error != shownError {
            shownError = store.error
            if store.error != nil { enclosingDialog?.reveal(error) }
        }
        needsLayout = true
    }

    private func build(_ rows: BaseRows) {
        builtRows = rows
        listRows.forEach { $0.removeFromSuperview() }
        listRows = rows.bases.map { base in
            let row = BaseRow(base: base, isSelected: base == rows.selected)
            row.onClick = { [weak self] in
                self?.store.base = base
                self?.isListOpen = false
            }
            listContent.addSubview(row)
            return row
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        store.name = field.field.stringValue.trimmingCharacters(in: .whitespaces)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            onSubmit?()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        default:
            return false
        }
    }

    // MARK: - Layout

    private var listHeight: CGFloat {
        let rows = min(store.bases.count, NewBranchMetrics.listRows)
        return NewBranchMetrics.listPadding * 2 + CGFloat(rows) * GitMetrics.fileRow
    }

    private func fieldWidth(_ width: CGFloat) -> CGFloat {
        width - DesignTokens.Space.s16 * 2 - NewBranchMetrics.labelWidth - NewBranchMetrics.columnGap
    }

    // A closed list leaves nothing to stretch: the form keeps its height.
    var stretchesHeight: Bool { isListOpen }

    func height(forWidth width: CGFloat) -> CGFloat {
        let inner = fieldWidth(width)
        var height = NewBranchMetrics.top + DesignTokens.Size.field + NewBranchMetrics.messageGap
        height += message.fittingHeight(width: inner) + NewBranchMetrics.rowGap + DesignTokens.Size.field
        if isListOpen { height += NewBranchMetrics.listGap + listHeight }
        height += NewBranchMetrics.rowGap + NewBranchMetrics.checkoutRow
        if store.error != nil { height += NewBranchMetrics.rowGap + error.height(forWidth: inner) }
        return height + NewBranchMetrics.bottom
    }

    override func layout() {
        super.layout()
        let left = DesignTokens.Space.s16
        let x = left + NewBranchMetrics.labelWidth + NewBranchMetrics.columnGap
        let width = fieldWidth(bounds.width)
        let fieldHeight = DesignTokens.Size.field
        var y = NewBranchMetrics.top
        place(nameLabel, x: left, top: y, height: fieldHeight, width: NewBranchMetrics.labelWidth)
        field.frame = NSRect(x: x, y: y, width: width, height: fieldHeight)
        y += fieldHeight + NewBranchMetrics.messageGap
        let messageHeight = message.fittingHeight(width: width)
        message.frame = NSRect(x: x, y: y, width: width, height: messageHeight)
        y += messageHeight + NewBranchMetrics.rowGap
        place(fromLabel, x: left, top: y, height: fieldHeight, width: NewBranchMetrics.labelWidth)
        picker.frame = NSRect(x: x, y: y, width: width, height: fieldHeight)
        y += fieldHeight
        if isListOpen {
            y += NewBranchMetrics.listGap
            // The list takes the room of a taller window.
            let listHeight = listHeight + spareHeight
            list.frame = NSRect(x: x, y: y, width: width, height: listHeight)
            listScroll.frame = list.bounds.insetBy(dx: 0, dy: NewBranchMetrics.listPadding)
            listContent.frame = NSRect(
                x: 0,
                y: 0,
                width: listScroll.contentSize.width,
                height: CGFloat(listRows.count) * GitMetrics.fileRow
            )
            for (index, row) in listRows.enumerated() {
                row.frame = NSRect(
                    x: 0,
                    y: CGFloat(index) * GitMetrics.fileRow,
                    width: listContent.frame.width,
                    height: GitMetrics.fileRow
                )
            }
            y += listHeight
        }
        y += NewBranchMetrics.rowGap
        checkout.frame = NSRect(
            x: x,
            y: y + (NewBranchMetrics.checkoutRow - checkout.fittingSize.height) / 2,
            width: checkout.fittingSize.width,
            height: checkout.fittingSize.height
        )
        y += NewBranchMetrics.checkoutRow
        if store.error != nil {
            y += NewBranchMetrics.rowGap
            error.frame = NSRect(x: x, y: y, width: width, height: error.height(forWidth: width))
        }
    }
}

/// The bases of the From list and the one it lights.
private struct BaseRows: Equatable {
    var bases: [BranchBase]
    var selected: BranchBase?
}

private enum BaseLook {
    static func icon(_ kind: BranchBase.Kind) -> GitIcon { kind == .tag ? .tag : .branch }

    static func iconColor(_ kind: BranchBase.Kind) -> RGBA {
        kind == .tag ? Theme.Color.textBody : Theme.Color.statusRemote
    }

    static func note(_ kind: BranchBase.Kind) -> String {
        switch kind {
        case .current: "current"
        case .local: "local"
        case .remote: "remote"
        case .tag: "tag"
        }
    }
}

/// The From button: `⎇ main current ▾`.
private final class BaseButton: ClickableSurface {
    private let icon = GitIconView(.branch)
    private let name = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    private let note = TextLabel("", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let chevron = IconView(.chevronDown, size: NewBranchMetrics.chevron, color: Theme.Color.textMuted)

    init() {
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.sm
        )
        [icon, name, note, chevron].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ base: BranchBase, isOpen: Bool) {
        icon.icon = BaseLook.icon(base.kind)
        icon.color = BaseLook.iconColor(base.kind)
        name.stringValue = base.name
        note.stringValue = BaseLook.note(base.kind)
        background = isOpen ? Theme.Color.surfaceSelected : Theme.Color.surfaceTerminal
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let size = NewBranchMetrics.icon
        var x = DesignTokens.Space.s10
        icon.frame = NSRect(x: x, y: (bounds.height - size) / 2, width: size, height: size)
        x += size + DesignTokens.Space.s8
        let chevronX = bounds.width - DesignTokens.Space.s10 - NewBranchMetrics.chevron
        let nameWidth = min(name.fittingWidth, chevronX - x)
        place(name, x: x, height: bounds.height, width: nameWidth)
        x += nameWidth + DesignTokens.Space.s8 - DesignTokens.Space.s4
        place(note, x: x, height: bounds.height, width: max(0, min(note.fittingWidth, chevronX - x)))
        chevron.frame = NSRect(
            x: chevronX,
            y: (bounds.height - NewBranchMetrics.chevron) / 2,
            width: NewBranchMetrics.chevron,
            height: NewBranchMetrics.chevron
        )
    }
}

/// A row of the From list: `⎇ origin/main  remote`.
private final class BaseRow: ClickableSurface {
    private let icon: GitIconView
    private let name: TextLabel
    private let note: TextLabel

    init(base: BranchBase, isSelected: Bool) {
        icon = GitIconView(BaseLook.icon(base.kind), color: BaseLook.iconColor(base.kind))
        name = TextLabel(base.name, font: Typography.monoRow, color: Theme.Color.textPrimary)
        note = TextLabel(
            BaseLook.note(base.kind),
            style: DesignTokens.Text.caption,
            color: isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        )
        super.init(background: isSelected ? Theme.Color.surfaceSelected : nil, cornerRadius: DesignTokens.Radius.sm)
        [icon, name, note].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let size = NewBranchMetrics.icon
        let x = DesignTokens.Space.s8
        icon.frame = NSRect(x: x, y: (bounds.height - size) / 2, width: size, height: size)
        let noteWidth = note.fittingWidth
        place(note, x: bounds.width - DesignTokens.Space.s8 - noteWidth, height: bounds.height, width: noteWidth)
        let nameX = x + size + DesignTokens.Space.s8
        place(
            name,
            x: nameX,
            height: bounds.height,
            width: max(0, bounds.width - DesignTokens.Space.s8 * 2 - noteWidth - nameX)
        )
    }
}
